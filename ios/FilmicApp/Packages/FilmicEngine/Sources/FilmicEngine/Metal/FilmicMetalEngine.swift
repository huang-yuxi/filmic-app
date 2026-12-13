import CoreGraphics
import Foundation
import Metal
import simd

public enum FilmicMetalError: Error, LocalizedError {
    case noMetalDevice
    case commandQueueFailed
    case shaderLibraryNotFound
    case kernelNotFound(String)
    case textureAllocationFailed
    case commandBufferFailed
    case cgImageCreationFailed

    public var errorDescription: String? {
        switch self {
        case .noMetalDevice: return "No Metal-capable GPU device available."
        case .commandQueueFailed: return "Failed to create Metal command queue."
        case .shaderLibraryNotFound: return "Could not load or compile FilmicShaders.metal."
        case .kernelNotFound(let name): return "Metal kernel '\(name)' not found."
        case .textureAllocationFailed: return "Failed to allocate GPU texture."
        case .commandBufferFailed: return "Failed to create Metal command buffer."
        case .cgImageCreationFailed: return "Failed to materialize CGImage from Metal output."
        }
    }
}

// MARK: - Metal Uniform Mirrors (exact 16-byte-safe layout matching FilmicShaders.metal)

struct GuidedLiftUniforms {
    var exposureGain: Float
    var maxLiftEV: Float
    var tileOriginUV: SIMD2<Float>
    var tileScaleUV: SIMD2<Float>
    var pad: SIMD2<Float> = .zero
}

struct BoxBlurUniforms {
    var radius: Int32
    var pad: Int32 = 0
}

struct GuidedABUniforms {
    var eps: Float
    var pad: Float = 0
}

struct HighlightExtractUniforms {
    var halationThreshold: Float
    var proMistThreshold: Float
    var pad: SIMD2<Float> = .zero
}

struct GaussianBlurUniforms {
    var radius: Int32
    var sigma: Float
    var pad: SIMD2<Float> = .zero
}

struct ComposeUniforms {
    var halationRGBAndMist: SIMD4<Float>
    var lookIntensity: Float
    var grainStrength: Float
    var grainPitchPx: Float
    var lutSize: Float
    var grainSeed: UInt32
    var isBW: UInt32
    var baselineOnly: UInt32
    var pad0: UInt32 = 0
    var tileOriginUV: SIMD2<Float>
    var tileScaleUV: SIMD2<Float>
    var fullImageSize: SIMD2<Float>
    var tileOriginPx: SIMD2<Float>
}

struct LiveCameraUniforms {
    var halationRGBAndMist: SIMD4<Float>
    var exposureGain: Float
    var shadowLiftStrength: Float
    var grainStrength: Float
    var grainPitchPx: Float
    var lutSize: Float
    var grainSeed: UInt32
    var isBW: UInt32
    var isP3Input: UInt32
    var uvOrigin: SIMD2<Float>
    var uvScale: SIMD2<Float>
}

/// Reusable quarter-res scratch textures for the live viewfinder (no per-frame allocation, no full-res AP0 copy).
public final class LiveViewfinderScratch: @unchecked Sendable {
    var halSrc: MTLTexture?
    var mistSrc: MTLTexture?
    var optTmp: MTLTexture?
    var halTight: MTLTexture?
    var halWide: MTLTexture?
    var mistBloom: MTLTexture?
    var cachedWidth: Int = 0
    var cachedHeight: Int = 0

    public init() {}

    func ensureAllocated(engine: FilmicMetalEngine, width: Int, height: Int) throws {
        // Cap optical halation/Pro-Mist scratch to <= 240px long edge: optical glow is band-limited low-frequency
        // light, so 240x135 looks identical to 960x540 on 4K video while cutting GPU blur cost by ~60x!
        let maxOptEdge = 240.0
        let scale = min(0.25, maxOptEdge / Double(max(1, max(width, height))))
        let optW = max(64, Int((Double(width) * scale).rounded()))
        let optH = max(64, Int((Double(height) * scale).rounded()))
        if cachedWidth == optW && cachedHeight == optH && halSrc != nil {
            return
        }
        self.halSrc = try engine.makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        self.mistSrc = try engine.makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        self.optTmp = try engine.makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        self.halTight = try engine.makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        self.halWide = try engine.makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        self.mistBloom = try engine.makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        self.cachedWidth = optW
        self.cachedHeight = optH
    }
}

/// Global scene fields computed once on the proxy and reused across both interactive preview
/// and seamless tiled full-resolution export (zero tile seams, minimal memory).
public struct SceneOpticalFields {
    public let meanAB: MTLTexture
    public let halationTight: MTLTexture
    public let halationWide: MTLTexture
    public let proMistBloom: MTLTexture
}

/// Core Metal compute engine running the linear-light Filmic pipeline in `rgba16Float`.
public final class FilmicMetalEngine: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let lutLoader: CubeLUTLoader

    private let p3ToAP0Pipeline: MTLComputePipelineState
    private let lumaDownsamplePipeline: MTLComputePipelineState
    private let logLumaGuidePipeline: MTLComputePipelineState
    private let boxH: MTLComputePipelineState
    private let boxV: MTLComputePipelineState
    private let guidedABPipeline: MTLComputePipelineState
    private let liftPipeline: MTLComputePipelineState
    private let highlightExtractPipeline: MTLComputePipelineState
    private let gaussH: MTLComputePipelineState
    private let gaussV: MTLComputePipelineState
    private let composePipeline: MTLComputePipelineState
    private let liveHighlightsPipeline: MTLComputePipelineState
    private let liveCompositePipeline: MTLComputePipelineState
    private let liveAppleLogHighlightsPipeline: MTLComputePipelineState
    private let liveAppleLogCompositePipeline: MTLComputePipelineState

    public init(device: MTLDevice? = nil) throws {
        guard let dev = device ?? MTLCreateSystemDefaultDevice() else {
            throw FilmicMetalError.noMetalDevice
        }
        guard let queue = dev.makeCommandQueue() else {
            throw FilmicMetalError.commandQueueFailed
        }
        self.device = dev
        self.commandQueue = queue
        self.lutLoader = CubeLUTLoader(device: dev)

        let library = try Self.loadShaderLibrary(device: dev)
        self.p3ToAP0Pipeline = try Self.makePipeline(device: dev, library: library, name: "p3LinearToAP0")
        self.lumaDownsamplePipeline = try Self.makePipeline(device: dev, library: library, name: "ap0LuminanceDownsample")
        self.logLumaGuidePipeline = try Self.makePipeline(device: dev, library: library, name: "ap0ToLogLumaGuide")
        self.boxH = try Self.makePipeline(device: dev, library: library, name: "boxFilterHorizontalRG32")
        self.boxV = try Self.makePipeline(device: dev, library: library, name: "boxFilterVerticalRG32")
        self.guidedABPipeline = try Self.makePipeline(device: dev, library: library, name: "guidedFilterComputeAB")
        self.liftPipeline = try Self.makePipeline(device: dev, library: library, name: "applyExposureAndGuidedLift")
        self.highlightExtractPipeline = try Self.makePipeline(device: dev, library: library, name: "extractLinearHighlights")
        self.gaussH = try Self.makePipeline(device: dev, library: library, name: "gaussianBlurHorizontalRGBA16")
        self.gaussV = try Self.makePipeline(device: dev, library: library, name: "gaussianBlurVerticalRGBA16")
        self.composePipeline = try Self.makePipeline(device: dev, library: library, name: "composeFilmLook")
        self.liveHighlightsPipeline = try Self.makePipeline(device: dev, library: library, name: "liveExtractHighlights")
        self.liveCompositePipeline = try Self.makePipeline(device: dev, library: library, name: "liveCameraComposite")
        self.liveAppleLogHighlightsPipeline = try Self.makePipeline(device: dev, library: library, name: "liveAppleLogExtractHighlights")
        self.liveAppleLogCompositePipeline = try Self.makePipeline(device: dev, library: library, name: "liveAppleLogComposite")
    }

    private static func loadShaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        // 1. Prefer precompiled default metallib bundled by Xcode in the app target.
        if let mainLib = try? device.makeDefaultLibrary(bundle: .main),
           mainLib.makeFunction(name: "composeFilmLook") != nil {
            return mainLib
        }
        if let modLib = try? device.makeDefaultLibrary(bundle: .module),
           modLib.makeFunction(name: "composeFilmLook") != nil {
            return modLib
        }
        // 2. Fallback: compile FilmicShaders.metal at runtime from SwiftPM resource bundle.
        if let url = Bundle.module.url(forResource: "FilmicShaders", withExtension: "metal")
            ?? Bundle.module.url(forResource: "FilmicShaders", withExtension: "metal", subdirectory: "Metal"),
           let source = try? String(contentsOf: url, encoding: .utf8) {
            let opts = MTLCompileOptions()
            opts.fastMathEnabled = true
            return try device.makeLibrary(source: source, options: opts)
        }
        throw FilmicMetalError.shaderLibraryNotFound
    }

    private static func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        name: String
    ) throws -> MTLComputePipelineState {
        guard let fn = library.makeFunction(name: name) else {
            throw FilmicMetalError.kernelNotFound(name)
        }
        return try device.makeComputePipelineState(function: fn)
    }

    // MARK: - Texture Allocation Helpers

    public func makeTexture(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat,
        usage: MTLTextureUsage = [.shaderRead, .shaderWrite],
        storageMode: MTLStorageMode = .private
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: max(1, width),
            height: max(1, height),
            mipmapped: false
        )
        desc.usage = usage
        desc.storageMode = storageMode
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw FilmicMetalError.textureAllocationFailed
        }
        return tex
    }

    public func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        encoder.setComputePipelineState(pipeline)
        let w = min(pipeline.threadExecutionWidth, max(1, width))
        let h = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / w, height))
        let tpg = MTLSize(width: w, height: h, depth: 1)
        let grid = MTLSize(width: width, height: height, depth: 1)
        if device.supportsFamily(.apple4) || device.supportsFamily(.mac2) {
            encoder.dispatchThreads(grid, threadsPerThreadgroup: tpg)
        } else {
            let groups = MTLSize(
                width: (width + w - 1) / w,
                height: (height + h - 1) / h,
                depth: 1
            )
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: tpg)
        }
    }

    // MARK: - Stage 1: Linear P3 -> Canonical Linear ACES2065-1 (AP0)

    public func encodeP3ToAP0(
        commandBuffer: MTLCommandBuffer,
        inputP3: MTLTexture,
        outputAP0: MTLTexture
    ) {
        guard let enc = commandBuffer.makeComputeCommandEncoder() else { return }
        enc.setTexture(inputP3, index: 0)
        enc.setTexture(outputAP0, index: 1)
        dispatch2D(encoder: enc, pipeline: p3ToAP0Pipeline, width: outputAP0.width, height: outputAP0.height)
        enc.endEncoding()
    }

    // MARK: - Stage 2: Extract Compact AP0 Luminance Array for MeteringEngine

    public func readDownsampledLuminance(
        from ap0Texture: MTLTexture,
        maxLongEdge: Int = 256
    ) throws -> (luma: [Float], width: Int, height: Int) {
        let srcW = ap0Texture.width
        let srcH = ap0Texture.height
        let scale = min(1.0, Double(maxLongEdge) / Double(max(srcW, srcH)))
        let dstW = max(16, Int((Double(srcW) * scale).rounded()))
        let dstH = max(16, Int((Double(srcH) * scale).rounded()))

        let storage: MTLStorageMode
        #if os(macOS)
        storage = .managed
        #else
        storage = .shared
        #endif
        let lumaTex = try makeTexture(
            width: dstW,
            height: dstH,
            pixelFormat: .r32Float,
            usage: [.shaderWrite, .shaderRead],
            storageMode: storage
        )

        guard let cb = commandQueue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            throw FilmicMetalError.commandBufferFailed
        }
        enc.setTexture(ap0Texture, index: 0)
        enc.setTexture(lumaTex, index: 1)
        dispatch2D(encoder: enc, pipeline: lumaDownsamplePipeline, width: dstW, height: dstH)
        enc.endEncoding()

        #if os(macOS)
        if let blit = cb.makeBlitCommandEncoder() {
            blit.synchronize(resource: lumaTex)
            blit.endEncoding()
        }
        #endif

        cb.commit()
        cb.waitUntilCompleted()

        var buffer = [Float](repeating: 0, count: dstW * dstH)
        buffer.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            lumaTex.getBytes(
                ptr,
                bytesPerRow: dstW * MemoryLayout<Float>.size,
                from: MTLRegionMake2D(0, 0, dstW, dstH),
                mipmapLevel: 0
            )
        }
        return (buffer, dstW, dstH)
    }

    // MARK: - Stage 3: Build Global Guided Filter (mean_a, mean_b) & Linear Halation/Pro-Mist Fields

    /// Builds the edge-preserving Guided Filter `(mean_a, mean_b)` map and multi-scale linear
    /// Halation + Black Pro-Mist bloom textures from the proxy AP0 texture.
    public func buildSceneOpticalFields(
        proxyAP0: MTLTexture,
        exposureEV: Float,
        maxLiftEV: Float,
        glowMode: OpticalGlowMode,
        commandBuffer: MTLCommandBuffer
    ) throws -> (fields: SceneOpticalFields, liftedProxyAP0: MTLTexture) {
        let proxyW = proxyAP0.width
        let proxyH = proxyAP0.height

        // 1. Fast Guided Filter on a <= 512px guide (radius = 5% of long edge, matching filmic/tone.py)
        let guideScale = min(1.0, 512.0 / Double(max(proxyW, proxyH)))
        let gw = max(32, Int((Double(proxyW) * guideScale).rounded()))
        let gh = max(32, Int((Double(proxyH) * guideScale).rounded()))
        let boxRadius = max(6, Int((Double(max(gw, gh)) * 0.05).rounded()))

        let guideRaw = try makeTexture(width: gw, height: gh, pixelFormat: .rg32Float)
        let guideTmp = try makeTexture(width: gw, height: gh, pixelFormat: .rg32Float)
        let guideMean = try makeTexture(width: gw, height: gh, pixelFormat: .rg32Float)
        let abRaw = try makeTexture(width: gw, height: gh, pixelFormat: .rg32Float)
        let meanAB = try makeTexture(width: gw, height: gh, pixelFormat: .rg32Float)

        var expGain = pow(2.0, exposureEV)
        if let enc = commandBuffer.makeComputeCommandEncoder() {
            enc.setTexture(proxyAP0, index: 0)
            enc.setTexture(guideRaw, index: 1)
            enc.setBytes(&expGain, length: MemoryLayout<Float>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: logLumaGuidePipeline, width: gw, height: gh)
            enc.endEncoding()
        }

        encodeSeparableBoxRG32(cb: commandBuffer, src: guideRaw, tmp: guideTmp, dst: guideMean, radius: boxRadius)

        var abUniforms = GuidedABUniforms(eps: 0.45)
        if let enc = commandBuffer.makeComputeCommandEncoder() {
            enc.setTexture(guideMean, index: 0)
            enc.setTexture(abRaw, index: 1)
            enc.setBytes(&abUniforms, length: MemoryLayout<GuidedABUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: guidedABPipeline, width: gw, height: gh)
            enc.endEncoding()
        }

        encodeSeparableBoxRG32(cb: commandBuffer, src: abRaw, tmp: guideTmp, dst: meanAB, radius: boxRadius)

        // 2. Apply exposure + guided shadow lift to proxy AP0
        let liftedProxyAP0 = try makeTexture(width: proxyW, height: proxyH, pixelFormat: .rgba16Float)
        encodeExposureAndGuidedLift(
            cb: commandBuffer,
            inAP0: proxyAP0,
            meanAB: meanAB,
            outAP0: liftedProxyAP0,
            exposureEV: exposureEV,
            maxLiftEV: maxLiftEV,
            tileOriginUV: .zero,
            tileScaleUV: SIMD2<Float>(1, 1)
        )

        // 3. Multi-scale Linear Halation & Black Pro-Mist Bloom at <= 512px (band-limited smooth glow)
        let optW = max(64, Int((Double(proxyW) * min(1.0, 512.0 / Double(max(proxyW, proxyH)))).rounded()))
        let optH = max(64, Int((Double(proxyH) * min(1.0, 512.0 / Double(max(proxyW, proxyH)))).rounded()))

        let halSrc = try makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        let mistSrc = try makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        let optTmp = try makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        let halTight = try makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        let halWide = try makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)
        let mistBloom = try makeTexture(width: optW, height: optH, pixelFormat: .rgba16Float)

        var hiU = HighlightExtractUniforms(
            halationThreshold: glowMode.halationThreshold,
            proMistThreshold: glowMode == .dreamy ? 0.40 : 0.58
        )
        if let enc = commandBuffer.makeComputeCommandEncoder() {
            enc.setTexture(liftedProxyAP0, index: 0)
            enc.setTexture(halSrc, index: 1)
            enc.setTexture(mistSrc, index: 2)
            enc.setBytes(&hiU, length: MemoryLayout<HighlightExtractUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: highlightExtractPipeline, width: optW, height: optH)
            enc.endEncoding()
        }

        let longOpt = Float(max(optW, optH))
        let tightSigma = max(1.5, longOpt * 0.008)
        let wideSigma = max(4.0, longOpt * 0.026)
        let mistSigma = max(6.0, longOpt * 0.042)

        encodeSeparableGaussianRGBA16(cb: commandBuffer, src: halSrc, tmp: optTmp, dst: halTight, sigma: tightSigma)
        encodeSeparableGaussianRGBA16(cb: commandBuffer, src: halSrc, tmp: optTmp, dst: halWide, sigma: wideSigma)
        encodeSeparableGaussianRGBA16(cb: commandBuffer, src: mistSrc, tmp: optTmp, dst: mistBloom, sigma: mistSigma)

        let fields = SceneOpticalFields(
            meanAB: meanAB,
            halationTight: halTight,
            halationWide: halWide,
            proMistBloom: mistBloom
        )
        return (fields, liftedProxyAP0)
    }

    public func encodeExposureAndGuidedLift(
        cb: MTLCommandBuffer,
        inAP0: MTLTexture,
        meanAB: MTLTexture,
        outAP0: MTLTexture,
        exposureEV: Float,
        maxLiftEV: Float,
        tileOriginUV: SIMD2<Float>,
        tileScaleUV: SIMD2<Float>
    ) {
        var u = GuidedLiftUniforms(
            exposureGain: pow(2.0, exposureEV),
            maxLiftEV: maxLiftEV,
            tileOriginUV: tileOriginUV,
            tileScaleUV: tileScaleUV
        )
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setTexture(inAP0, index: 0)
        enc.setTexture(meanAB, index: 1)
        enc.setTexture(outAP0, index: 2)
        enc.setBytes(&u, length: MemoryLayout<GuidedLiftUniforms>.size, index: 0)
        dispatch2D(encoder: enc, pipeline: liftPipeline, width: outAP0.width, height: outAP0.height)
        enc.endEncoding()
    }

    public func encodeComposeFilmLook(
        cb: MTLCommandBuffer,
        liftedAP0: MTLTexture,
        fields: SceneOpticalFields,
        lutTexture: MTLTexture,
        outputSRGB: MTLTexture,
        recipe: FilmRecipe,
        options: RenderOptions,
        baselineOnly: Bool,
        tileOriginUV: SIMD2<Float>,
        tileScaleUV: SIMD2<Float>,
        fullImageSize: SIMD2<Float>,
        tileOriginPx: SIMD2<Float>
    ) {
        let halVec = recipe.halationRGBVector * options.opticalGlow.halationScale
        let proMist = options.opticalGlow.proMistStrength(for: recipe)

        // Scale film grain amplitude and clump pitch to virtual 35mm / 56mm medium format
        let baseGrain: Float
        if !recipe.grainActive {
            baseGrain = 0.0
        } else {
            let areaFactor = sqrt(max(recipe.grainParticleAreaUm2, 0.04) / 0.18)
            let formatFactor = 35.0 / max(recipe.filmFormatMM, 16.0)
            baseGrain = (recipe.isBW ? 0.044 : 0.022) * areaFactor * formatFactor * options.opticalGlow.grainScale
        }
        // Grain clump pitch scales with output resolution so 48MP and 2K proxy have matching physical grain size
        let longFull = max(fullImageSize.x, fullImageSize.y)
        let formatPitchScale = 35.0 / max(recipe.filmFormatMM, 16.0)
        let grainPitchPx = max(1.15, (longFull / 1600.0) * 1.45 * formatPitchScale)

        var u = ComposeUniforms(
            halationRGBAndMist: SIMD4<Float>(halVec.x, halVec.y, halVec.z, proMist),
            lookIntensity: options.lookIntensity,
            grainStrength: baseGrain,
            grainPitchPx: grainPitchPx,
            lutSize: Float(lutTexture.width),
            grainSeed: options.grainSeed,
            isBW: recipe.isBW ? 1 : 0,
            baselineOnly: baselineOnly ? 1 : 0,
            tileOriginUV: tileOriginUV,
            tileScaleUV: tileScaleUV,
            fullImageSize: fullImageSize,
            tileOriginPx: tileOriginPx
        )

        guard let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setTexture(liftedAP0, index: 0)
        enc.setTexture(fields.halationTight, index: 1)
        enc.setTexture(fields.halationWide, index: 2)
        enc.setTexture(fields.proMistBloom, index: 3)
        enc.setTexture(lutTexture, index: 4)
        enc.setTexture(outputSRGB, index: 5)
        enc.setBytes(&u, length: MemoryLayout<ComposeUniforms>.size, index: 0)
        dispatch2D(encoder: enc, pipeline: composePipeline, width: outputSRGB.width, height: outputSRGB.height)
        enc.endEncoding()
    }

    // MARK: - Texture Readback to sRGB CGImage

    public func readbackSRGBCGImage(from texture: MTLTexture) throws -> CGImage {
        let w = texture.width
        let h = texture.height
        let storage: MTLStorageMode
        #if os(macOS)
        storage = .managed
        #else
        storage = .shared
        #endif

        let staging = try makeTexture(
            width: w,
            height: h,
            pixelFormat: .rgba8Unorm,
            usage: [.shaderRead, .shaderWrite],
            storageMode: storage
        )
        guard let cb = commandQueue.makeCommandBuffer(),
              let blit = cb.makeBlitCommandEncoder() else {
            throw FilmicMetalError.commandBufferFailed
        }
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: w, height: h, depth: 1),
            to: staging,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        #if os(macOS)
        blit.synchronize(resource: staging)
        #endif
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()

        return try Self.convertRGBA8TextureToCGImage(staging)
    }

    /// Creates an `rgba8Unorm` texture the CPU can read directly after GPU writes.
    public func makeCPUReadableTexture(width: Int, height: Int) throws -> MTLTexture {
        #if os(macOS)
        let storage: MTLStorageMode = .managed
        #else
        let storage: MTLStorageMode = .shared
        #endif
        return try makeTexture(width: width, height: height, pixelFormat: .rgba8Unorm, usage: [.shaderWrite, .shaderRead], storageMode: storage)
    }

    /// On macOS, managed textures need an explicit GPU->CPU synchronize; no-op on iOS (shared memory).
    public func encodeCPUSynchronize(cb: MTLCommandBuffer, textures: [MTLTexture]) {
        #if os(macOS)
        guard !textures.isEmpty, let blit = cb.makeBlitCommandEncoder() else { return }
        for t in textures { blit.synchronize(resource: t) }
        blit.endEncoding()
        #endif
    }

    /// Wraps an RGBA8 texture's pixels in a `CGImage` with a single copy (no intermediate Array -> Data copy).
    public static func convertRGBA8TextureToCGImage(_ texture: MTLTexture) throws -> CGImage {
        let w = texture.width
        let h = texture.height
        let bytesPerRow = w * 4
        let byteCount = bytesPerRow * h
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 64)
        texture.getBytes(buffer, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return try makeOwnedRGBA8CGImage(buffer: buffer, width: w, height: h)
    }

    /// Builds a `CGImage` that takes ownership of `buffer` and frees it when the image is released.
    public static func makeOwnedRGBA8CGImage(buffer: UnsafeMutableRawPointer, width: Int, height: Int) throws -> CGImage {
        let bytesPerRow = width * 4
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: buffer,
            size: bytesPerRow * height,
            releaseData: { _, data, _ in data.deallocate() }
        ) else {
            buffer.deallocate()
            throw FilmicMetalError.cgImageCreationFailed
        }
        guard let cg = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw FilmicMetalError.cgImageCreationFailed
        }
        return cg
    }

    // MARK: - Separable Filter Helpers

    private func encodeSeparableBoxRG32(
        cb: MTLCommandBuffer,
        src: MTLTexture,
        tmp: MTLTexture,
        dst: MTLTexture,
        radius: Int
    ) {
        var u = BoxBlurUniforms(radius: Int32(max(1, radius)))
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(src, index: 0)
            enc.setTexture(tmp, index: 1)
            enc.setBytes(&u, length: MemoryLayout<BoxBlurUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: boxH, width: tmp.width, height: tmp.height)
            enc.endEncoding()
        }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(tmp, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setBytes(&u, length: MemoryLayout<BoxBlurUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: boxV, width: dst.width, height: dst.height)
            enc.endEncoding()
        }
    }

    private func encodeSeparableGaussianRGBA16(
        cb: MTLCommandBuffer,
        src: MTLTexture,
        tmp: MTLTexture,
        dst: MTLTexture,
        sigma: Float
    ) {
        let radius = max(2, min(48, Int(ceil(sigma * 2.5))))
        var u = GaussianBlurUniforms(radius: Int32(radius), sigma: sigma)
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(src, index: 0)
            enc.setTexture(tmp, index: 1)
            enc.setBytes(&u, length: MemoryLayout<GaussianBlurUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: gaussH, width: tmp.width, height: tmp.height)
            enc.endEncoding()
        }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(tmp, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setBytes(&u, length: MemoryLayout<GaussianBlurUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: gaussV, width: dst.width, height: dst.height)
            enc.endEncoding()
        }
    }

    // MARK: - Live 60 FPS Camera Viewfinder Render

    /// Renders a live `AVCaptureVideoDataOutput` camera frame through linear optical physics,
    /// the active 3D film LUT, and real-time clumped grain directly into an `MTKView` drawable texture.
    public func encodeLiveViewfinderFrame(
        cb: MTLCommandBuffer,
        cameraTexture: MTLTexture,
        drawableTexture: MTLTexture,
        scratch: LiveViewfinderScratch,
        recipe: FilmRecipe,
        lutTexture: MTLTexture,
        glowMode: OpticalGlowMode,
        isP3Input: Bool = true,
        frameSeed: UInt32 = 42
    ) throws {
        let srcW = cameraTexture.width
        let srcH = cameraTexture.height
        try scratch.ensureAllocated(engine: self, width: srcW, height: srcH)

        guard let halSrc = scratch.halSrc,
              let mistSrc = scratch.mistSrc,
              let optTmp = scratch.optTmp,
              let halTight = scratch.halTight,
              let halWide = scratch.halWide,
              let mistBloom = scratch.mistBloom else { return }

        // Aspect-fill crop UVs so the camera frame fills the drawable without distortion
        let srcAspect = Float(srcW) / Float(max(1, srcH))
        let dstAspect = Float(drawableTexture.width) / Float(max(1, drawableTexture.height))
        let uvOrigin: SIMD2<Float>
        let uvScale: SIMD2<Float>
        if srcAspect > dstAspect {
            let sx = dstAspect / srcAspect
            uvScale = SIMD2<Float>(sx, 1.0)
            uvOrigin = SIMD2<Float>((1.0 - sx) * 0.5, 0.0)
        } else {
            let sy = srcAspect / dstAspect
            uvScale = SIMD2<Float>(1.0, sy)
            uvOrigin = SIMD2<Float>(0.0, (1.0 - sy) * 0.5)
        }

        let halVec = recipe.halationRGBVector * glowMode.halationScale
        let proMist = glowMode.proMistStrength(for: recipe)
        let baseGrain: Float
        if !recipe.grainActive {
            baseGrain = 0.0
        } else {
            let areaFactor = sqrt(max(recipe.grainParticleAreaUm2, 0.04) / 0.18)
            let formatFactor = 35.0 / max(recipe.filmFormatMM, 16.0)
            baseGrain = (recipe.isBW ? 0.036 : 0.018) * areaFactor * formatFactor * glowMode.grainScale
        }
        let grainPitch = max(1.1, (Float(max(drawableTexture.width, drawableTexture.height)) / 1400.0) * 1.4)

        var liveU = LiveCameraUniforms(
            halationRGBAndMist: SIMD4<Float>(halVec.x, halVec.y, halVec.z, proMist),
            exposureGain: 0.96,
            shadowLiftStrength: recipe.shadowLift,
            grainStrength: baseGrain,
            grainPitchPx: grainPitch,
            lutSize: Float(lutTexture.width),
            grainSeed: frameSeed,
            isBW: recipe.isBW ? 1 : 0,
            isP3Input: isP3Input ? 1 : 0,
            uvOrigin: uvOrigin,
            uvScale: uvScale
        )

        // 1. Quarter-res highlight extraction directly from the camera texture
        var hiU = HighlightExtractUniforms(
            halationThreshold: glowMode.halationThreshold,
            proMistThreshold: glowMode == .dreamy ? 0.40 : 0.58
        )
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(cameraTexture, index: 0)
            enc.setTexture(halSrc, index: 1)
            enc.setTexture(mistSrc, index: 2)
            enc.setBytes(&liveU, length: MemoryLayout<LiveCameraUniforms>.size, index: 0)
            enc.setBytes(&hiU, length: MemoryLayout<HighlightExtractUniforms>.size, index: 1)
            dispatch2D(encoder: enc, pipeline: liveHighlightsPipeline, width: halSrc.width, height: halSrc.height)
            enc.endEncoding()
        }

        let longOpt = Float(max(halSrc.width, halSrc.height))
        if glowMode.halationScale > 0.001 && simd_length(halVec) > 0.0005 {
            encodeSeparableGaussianRGBA16(cb: cb, src: halSrc, tmp: optTmp, dst: halTight, sigma: max(1.5, longOpt * 0.012))
            encodeSeparableGaussianRGBA16(cb: cb, src: halSrc, tmp: optTmp, dst: halWide, sigma: max(3.5, longOpt * 0.036))
        }
        if proMist > 0.001 {
            encodeSeparableGaussianRGBA16(cb: cb, src: mistSrc, tmp: optTmp, dst: mistBloom, sigma: max(5.0, longOpt * 0.052))
        }

        // 3. Composite Linear Optics + Hardware 3D LUT + Clumped Grain directly to MTKView Drawable / Output Texture
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(cameraTexture, index: 0)
            enc.setTexture(halTight, index: 1)
            enc.setTexture(halWide, index: 2)
            enc.setTexture(mistBloom, index: 3)
            enc.setTexture(lutTexture, index: 4)
            enc.setTexture(drawableTexture, index: 5)
            enc.setBytes(&liveU, length: MemoryLayout<LiveCameraUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: liveCompositePipeline, width: drawableTexture.width, height: drawableTexture.height)
            enc.endEncoding()
        }
    }

    /// Renders a live 10-bit **Apple Log** bi-planar YUV camera frame (`r16Unorm` Y + `rg16Unorm` CbCr)
    /// by decoding Apple Log -> linear BT.2020 -> linear AP0 -> linear Halation & Pro-Mist -> 3D film LUT -> grain
    /// directly into `outputTexture` (used for both live 60 FPS viewfinder AND real-time HEVC video encoding!).
    public func encodeLiveAppleLogFrame(
        cb: MTLCommandBuffer,
        yPlaneTexture: MTLTexture,
        cbcrPlaneTexture: MTLTexture,
        outputTexture: MTLTexture,
        scratch: LiveViewfinderScratch,
        recipe: FilmRecipe,
        lutTexture: MTLTexture,
        glowMode: OpticalGlowMode,
        isFullRange: Bool = false,
        frameSeed: UInt32 = 42
    ) throws {
        let srcW = yPlaneTexture.width
        let srcH = yPlaneTexture.height
        try scratch.ensureAllocated(engine: self, width: srcW, height: srcH)

        guard let halSrc = scratch.halSrc,
              let mistSrc = scratch.mistSrc,
              let optTmp = scratch.optTmp,
              let halTight = scratch.halTight,
              let halWide = scratch.halWide,
              let mistBloom = scratch.mistBloom else { return }

        let srcAspect = Float(srcW) / Float(max(1, srcH))
        let dstAspect = Float(outputTexture.width) / Float(max(1, outputTexture.height))
        let uvOrigin: SIMD2<Float>
        let uvScale: SIMD2<Float>
        if srcAspect > dstAspect {
            let sx = dstAspect / srcAspect
            uvScale = SIMD2<Float>(sx, 1.0)
            uvOrigin = SIMD2<Float>((1.0 - sx) * 0.5, 0.0)
        } else {
            let sy = srcAspect / dstAspect
            uvScale = SIMD2<Float>(1.0, sy)
            uvOrigin = SIMD2<Float>(0.0, (1.0 - sy) * 0.5)
        }

        let halVec = recipe.halationRGBVector * glowMode.halationScale
        let proMist = glowMode.proMistStrength(for: recipe)
        let baseGrain: Float
        if !recipe.grainActive {
            baseGrain = 0.0
        } else {
            let areaFactor = sqrt(max(recipe.grainParticleAreaUm2, 0.04) / 0.18)
            let formatFactor = 35.0 / max(recipe.filmFormatMM, 16.0)
            baseGrain = (recipe.isBW ? 0.034 : 0.017) * areaFactor * formatFactor * glowMode.grainScale
        }
        let grainPitch = max(1.1, (Float(max(outputTexture.width, outputTexture.height)) / 1400.0) * 1.4)

        var liveU = LiveCameraUniforms(
            halationRGBAndMist: SIMD4<Float>(halVec.x, halVec.y, halVec.z, proMist),
            exposureGain: 1.0,
            shadowLiftStrength: recipe.shadowLift,
            grainStrength: baseGrain,
            grainPitchPx: grainPitch,
            lutSize: Float(lutTexture.width),
            grainSeed: frameSeed,
            isBW: recipe.isBW ? 1 : 0,
            isP3Input: isFullRange ? 3 : 2,
            uvOrigin: uvOrigin,
            uvScale: uvScale
        )

        var hiU = HighlightExtractUniforms(
            halationThreshold: glowMode.halationThreshold,
            proMistThreshold: glowMode == .dreamy ? 0.40 : 0.58
        )
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(yPlaneTexture, index: 0)
            enc.setTexture(cbcrPlaneTexture, index: 1)
            enc.setTexture(halSrc, index: 2)
            enc.setTexture(mistSrc, index: 3)
            enc.setBytes(&liveU, length: MemoryLayout<LiveCameraUniforms>.size, index: 0)
            enc.setBytes(&hiU, length: MemoryLayout<HighlightExtractUniforms>.size, index: 1)
            dispatch2D(encoder: enc, pipeline: liveAppleLogHighlightsPipeline, width: halSrc.width, height: halSrc.height)
            enc.endEncoding()
        }

        let longOpt = Float(max(halSrc.width, halSrc.height))
        if glowMode.halationScale > 0.001 && simd_length(halVec) > 0.0005 {
            encodeSeparableGaussianRGBA16(cb: cb, src: halSrc, tmp: optTmp, dst: halTight, sigma: max(1.5, longOpt * 0.012))
            encodeSeparableGaussianRGBA16(cb: cb, src: halSrc, tmp: optTmp, dst: halWide, sigma: max(3.5, longOpt * 0.036))
        }
        if proMist > 0.001 {
            encodeSeparableGaussianRGBA16(cb: cb, src: mistSrc, tmp: optTmp, dst: mistBloom, sigma: max(5.0, longOpt * 0.052))
        }

        if let enc = cb.makeComputeCommandEncoder() {
            enc.setTexture(yPlaneTexture, index: 0)
            enc.setTexture(cbcrPlaneTexture, index: 1)
            enc.setTexture(halTight, index: 2)
            enc.setTexture(halWide, index: 3)
            enc.setTexture(mistBloom, index: 4)
            enc.setTexture(lutTexture, index: 5)
            enc.setTexture(outputTexture, index: 6)
            enc.setBytes(&liveU, length: MemoryLayout<LiveCameraUniforms>.size, index: 0)
            dispatch2D(encoder: enc, pipeline: liveAppleLogCompositePipeline, width: outputTexture.width, height: outputTexture.height)
            enc.endEncoding()
        }
    }
}
