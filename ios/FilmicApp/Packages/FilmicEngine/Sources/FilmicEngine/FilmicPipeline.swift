import CoreGraphics
import Foundation
import Metal
import UniformTypeIdentifiers

/// Prepared interactive editing session for one photo (holds full-res CIImage backing,
/// fast GPU linear AP0 proxy texture, detected faces, and cached luminance array).
public final class PhotoSession: @unchecked Sendable {
    public let source: LoadedPhotoSource
    public let proxyAP0: MTLTexture
    public let faces: [DetectedFace]
    public let downsampledLuma: [Float]
    public let lumaWidth: Int
    public let lumaHeight: Int

    public init(
        source: LoadedPhotoSource,
        proxyAP0: MTLTexture,
        faces: [DetectedFace],
        downsampledLuma: [Float],
        lumaWidth: Int,
        lumaHeight: Int
    ) {
        self.source = source
        self.proxyAP0 = proxyAP0
        self.faces = faces
        self.downsampledLuma = downsampledLuma
        self.lumaWidth = lumaWidth
        self.lumaHeight = lumaHeight
    }

    public func computeMetering(
        facePriority: Bool,
        meteringMode: MeteringMode? = nil,
        preserveCameraExposure: Bool = false
    ) -> MeteringStats {
        MeteringEngine.computeMetering(
            luminanceY: downsampledLuma,
            width: lumaWidth,
            height: lumaHeight,
            exifEV100: source.exif.ev100,
            faces: faces,
            facePriority: facePriority,
            meteringMode: meteringMode,
            preserveCameraExposure: preserveCameraExposure
        )
    }
}

/// Preview render result pairing Clean Baseline (Before) and Active Film Recipe (After).
public struct PreviewRenderResult: @unchecked Sendable {
    public let baselineImage: CGImage?
    public let gradedImage: CGImage
    public let metering: MeteringStats
    public let renderTimeMs: Double
}

/// High-level facade coordinating photo loading, Vision face detection, EXIF EV100 metering,
/// real-time Metal proxy rendering, and memory-safe tiled full-resolution export.
public final class FilmicPipeline: @unchecked Sendable {
    public let engine: FilmicMetalEngine
    public let loader: LinearImageLoader
    public let tiledExporter: TiledExporter
    public let recipes: [FilmRecipe]
    private let lutURLsByRecipeID: [String: URL]

    public init(
        recipes: [FilmRecipe],
        lutsDirectory: URL,
        device: MTLDevice? = nil,
        exportTileSize: Int = 1024
    ) throws {
        self.engine = try FilmicMetalEngine(device: device)
        self.loader = LinearImageLoader(device: engine.device, commandQueue: engine.commandQueue)
        self.tiledExporter = TiledExporter(engine: engine, loader: loader, tileSize: exportTileSize)
        self.recipes = recipes

        var map: [String: URL] = [:]
        for r in recipes {
            map[r.id] = lutsDirectory.appendingPathComponent(r.lutFile)
        }
        self.lutURLsByRecipeID = map
    }

    /// Convenience initializer loading `recipes.json` and `LUTs/` from a resources directory or bundle.
    public convenience init(resourcesDirectory: URL, device: MTLDevice? = nil) throws {
        let manifestURL = resourcesDirectory.appendingPathComponent("recipes.json")
        let manifest = try RecipeManifest.load(from: manifestURL)
        let lutsDir = resourcesDirectory.appendingPathComponent("LUTs", isDirectory: true)
        try self.init(recipes: manifest.recipes, lutsDirectory: lutsDir, device: device)
    }

    /// Loads a photo (RAW/DNG/ARW/ProRAW or JPEG/HEIC), builds the linear AP0 GPU proxy,
    /// extracts downsampled luminance for metering, and runs Apple Vision face detection.
    public func prepareSession(from url: URL, proxyMaxEdge: Int = 1800) throws -> PhotoSession {
        let source = try loader.loadPhoto(from: url)
        return try prepareSession(from: source, proxyMaxEdge: proxyMaxEdge)
    }

    public func prepareSession(
        from data: Data,
        filenameHint: String = "photo.jpg",
        proxyMaxEdge: Int = 1800
    ) throws -> PhotoSession {
        let source = try loader.loadPhoto(from: data, filenameHint: filenameHint)
        return try prepareSession(from: source, proxyMaxEdge: proxyMaxEdge)
    }

    public func prepareSession(from source: LoadedPhotoSource, proxyMaxEdge: Int = 1800) throws -> PhotoSession {
        guard let cb = engine.commandQueue.makeCommandBuffer() else {
            throw FilmicMetalError.commandBufferFailed
        }
        let p3Tex = try loader.renderLinearP3Texture(
            from: source,
            maxLongEdge: proxyMaxEdge,
            device: engine.device,
            commandBuffer: cb
        )
        let ap0Tex = try engine.makeTexture(width: p3Tex.width, height: p3Tex.height, pixelFormat: .rgba16Float)
        engine.encodeP3ToAP0(commandBuffer: cb, inputP3: p3Tex, outputAP0: ap0Tex)
        cb.commit()
        cb.waitUntilCompleted()

        let (luma, lw, lh) = try engine.readDownsampledLuminance(from: ap0Tex, maxLongEdge: 256)

        // Vision face detection on a fast upright sRGB thumbnail
        let faces: [DetectedFace]
        if let visionCG = loader.makeVisionCGImage(from: source, maxLongEdge: 1024) {
            faces = MeteringEngine.detectFaces(in: visionCG)
        } else {
            faces = []
        }

        return PhotoSession(
            source: source,
            proxyAP0: ap0Tex,
            faces: faces,
            downsampledLuma: luma,
            lumaWidth: lw,
            lumaHeight: lh
        )
    }

    /// Renders both the Clean Baseline (Before) and Active Film Recipe (After) on the GPU proxy.
    public func renderPreview(
        session: PhotoSession,
        recipe: FilmRecipe,
        options: RenderOptions,
        includeBaseline: Bool = true
    ) throws -> PreviewRenderResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let metering = session.computeMetering(
            facePriority: options.facePriorityMetering,
            meteringMode: options.meteringMode,
            preserveCameraExposure: options.preserveCameraExposure
        )
        let totalExposureEV = metering.appliedEV + options.manualExposureEV
        let rawLiftEV = metering.maxShadowLiftEV(
            recipeStrength: recipe.shadowLift,
            facePriority: options.meteringMode == .face || options.meteringMode == .highlightWeighted
        )
        // Direct iPhone ProRAW/HEIC shots already carry Deep Fusion shadow recovery; keep Guided Filter gentle to match viewfinder.
        let maxLiftEV = options.preserveCameraExposure ? (rawLiftEV * 0.32) : rawLiftEV

        let lutTex = try lutTexture(for: recipe)
        let w = session.proxyAP0.width
        let h = session.proxyAP0.height

        guard let cb = engine.commandQueue.makeCommandBuffer() else {
            throw FilmicMetalError.commandBufferFailed
        }

        let (fields, liftedProxy) = try engine.buildSceneOpticalFields(
            proxyAP0: session.proxyAP0,
            exposureEV: totalExposureEV,
            maxLiftEV: maxLiftEV,
            glowMode: options.opticalGlow,
            commandBuffer: cb
        )

        // Compose straight into CPU-visible textures: one command buffer, no extra blit/readback passes.
        let outGraded = try engine.makeCPUReadableTexture(width: w, height: h)
        let outBaseline = includeBaseline ? try engine.makeCPUReadableTexture(width: w, height: h) : nil

        let fullSize = SIMD2<Float>(Float(w), Float(h))
        engine.encodeComposeFilmLook(
            cb: cb,
            liftedAP0: liftedProxy,
            fields: fields,
            lutTexture: lutTex,
            outputSRGB: outGraded,
            recipe: recipe,
            options: options,
            baselineOnly: false,
            tileOriginUV: .zero,
            tileScaleUV: SIMD2<Float>(1, 1),
            fullImageSize: fullSize,
            tileOriginPx: .zero
        )
        if let outBaseline {
            engine.encodeComposeFilmLook(
                cb: cb,
                liftedAP0: liftedProxy,
                fields: fields,
                lutTexture: lutTex,
                outputSRGB: outBaseline,
                recipe: recipe,
                options: options,
                baselineOnly: true,
                tileOriginUV: .zero,
                tileScaleUV: SIMD2<Float>(1, 1),
                fullImageSize: fullSize,
                tileOriginPx: .zero
            )
        }
        engine.encodeCPUSynchronize(cb: cb, textures: [outGraded, outBaseline].compactMap { $0 })

        cb.commit()
        cb.waitUntilCompleted()

        let rawGradedCG = try FilmicMetalEngine.convertRGBA8TextureToCGImage(outGraded)
        let rawBaselineCG = try outBaseline.map { try FilmicMetalEngine.convertRGBA8TextureToCGImage($0) }
        let gradedCG = options.aspectRatio.crop(rawGradedCG)
        let baselineCG = rawBaselineCG.map { options.aspectRatio.crop($0) }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0

        return PreviewRenderResult(
            baselineImage: baselineCG,
            gradedImage: gradedCG,
            metering: metering,
            renderTimeMs: ms
        )
    }

    /// Exports JPEG/HEIF `Data` using memory-safe tiled `rgba16Float` rendering.
    /// Pass `maxLongEdge > 0` (e.g. 4032 for 12 MP, 5712 for 24 MP) or `0` for native full resolution.
    public func exportFullResolution(
        session: PhotoSession,
        recipe: FilmRecipe,
        options: RenderOptions,
        utType: UTType = .jpeg,
        quality: CGFloat = 0.94,
        maxLongEdge: Int = 0,
        livePhotoAssetIdentifier: String? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Data {
        let metering = session.computeMetering(
            facePriority: options.facePriorityMetering,
            meteringMode: options.meteringMode,
            preserveCameraExposure: options.preserveCameraExposure
        )
        let lutTex = try lutTexture(for: recipe)
        let fullCG = try tiledExporter.renderFullResolutionCGImage(
            source: session.source,
            proxyAP0: session.proxyAP0,
            metering: metering,
            recipe: recipe,
            lutTexture: lutTex,
            options: options,
            maxLongEdge: maxLongEdge,
            progress: progress
        )
        let croppedCG = options.aspectRatio.crop(fullCG)
        return try TiledExporter.encodeImageData(
            cgImage: croppedCG,
            metadata: session.source.metadataProperties,
            utType: utType,
            quality: quality,
            livePhotoAssetIdentifier: livePhotoAssetIdentifier
        )
    }

    public func lutTexture(for recipe: FilmRecipe) throws -> MTLTexture {
        if let url = lutURLsByRecipeID[recipe.id], FileManager.default.fileExists(atPath: url.path) {
            return try engine.lutLoader.loadTexture(from: url)
        }
        return try engine.lutLoader.makeIdentityTexture()
    }
}
