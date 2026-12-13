import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

public enum TiledExportError: Error, LocalizedError {
    case imageDestinationFailed
    case finalizeFailed

    public var errorDescription: String? {
        switch self {
        case .imageDestinationFailed:
            return "Could not create JPEG/HEIF image destination."
        case .finalizeFailed:
            return "Failed to finalize encoded export image."
        }
    }
}

/// Memory-safe tiled full-resolution `rgba16Float` Metal exporter.
///
/// Reuses the globally computed Guided Filter `(mean_a, mean_b)` and linear Halation / Pro-Mist
/// optical fields from the proxy pass, so each `1024x1024` tile renders independently in `rgba16Float`
/// with **zero tile seams** and stays well within iOS RAM limits even on 48–60 MP RAWs.
public final class TiledExporter: @unchecked Sendable {
    private let engine: FilmicMetalEngine
    private let loader: LinearImageLoader
    public let tileSize: Int

    public init(engine: FilmicMetalEngine, loader: LinearImageLoader, tileSize: Int = 1024) {
        self.engine = engine
        self.loader = loader
        self.tileSize = max(256, tileSize)
    }

    /// Exports the graded photo as a `CGImage` by streaming `tileSize x tileSize` `rgba16Float` GPU tiles.
    /// Pass `maxLongEdge > 0` (e.g. 4032 for 12 MP or 5712 for 24 MP) to supersample cleanly from full-res RAW.
    public func renderFullResolutionCGImage(
        source: LoadedPhotoSource,
        proxyAP0: MTLTexture,
        metering: MeteringStats,
        recipe: FilmRecipe,
        lutTexture: MTLTexture,
        options: RenderOptions,
        maxLongEdge: Int = 0,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> CGImage {
        let rawW = max(1.0, source.fullSize.width)
        let rawH = max(1.0, source.fullSize.height)
        let longRaw = max(rawW, rawH)
        let exportScale: CGFloat = (maxLongEdge > 0 && longRaw > CGFloat(maxLongEdge))
            ? CGFloat(maxLongEdge) / longRaw
            : 1.0
        let effectiveSource: LoadedPhotoSource
        if exportScale < 0.999 {
            let scaledW = max(1, Int((rawW * exportScale).rounded()))
            let scaledH = max(1, Int((rawH * exportScale).rounded()))
            let scaledCI = source.fullResLinearP3.transformed(by: CGAffineTransform(scaleX: exportScale, y: exportScale))
            effectiveSource = LoadedPhotoSource(
                fullResLinearP3: scaledCI,
                fullSize: CGSize(width: scaledW, height: scaledH),
                isRAW: source.isRAW,
                exif: source.exif,
                metadataProperties: source.metadataProperties,
                displayName: source.displayName
            )
        } else {
            effectiveSource = source
        }

        let fullW = max(1, Int(effectiveSource.fullSize.width.rounded()))
        let fullH = max(1, Int(effectiveSource.fullSize.height.rounded()))
        let totalExposureEV = metering.appliedEV + options.manualExposureEV
        let rawLiftEV = metering.maxShadowLiftEV(
            recipeStrength: recipe.shadowLift,
            facePriority: options.meteringMode == .face || options.meteringMode == .highlightWeighted
        )
        let maxLiftEV = options.preserveCameraExposure ? (rawLiftEV * 0.32) : rawLiftEV

        // 1. Compute global Guided Filter & Linear Halation/Pro-Mist fields once on the proxy
        guard let setupCB = engine.commandQueue.makeCommandBuffer() else {
            throw FilmicMetalError.commandBufferFailed
        }
        let (fields, _) = try engine.buildSceneOpticalFields(
            proxyAP0: proxyAP0,
            exposureEV: totalExposureEV,
            maxLiftEV: maxLiftEV,
            glowMode: options.opticalGlow,
            commandBuffer: setupCB
        )
        setupCB.commit()
        setupCB.waitUntilCompleted()

        // 2. Allocate reusable tile-sized rgba16Float textures (total GPU scratch ~32 MB max!)
        let maxTileW = min(tileSize, fullW)
        let maxTileH = min(tileSize, fullH)
        let storage: MTLStorageMode
        #if os(macOS)
        storage = .managed
        #else
        storage = .shared
        #endif

        let tileP3 = try engine.makeTexture(width: maxTileW, height: maxTileH, pixelFormat: .rgba16Float)
        let tileAP0 = try engine.makeTexture(width: maxTileW, height: maxTileH, pixelFormat: .rgba16Float)
        let tileLifted = try engine.makeTexture(width: maxTileW, height: maxTileH, pixelFormat: .rgba16Float)
        let tileOut = try engine.makeTexture(
            width: maxTileW,
            height: maxTileH,
            pixelFormat: .rgba8Unorm,
            usage: [.shaderWrite, .shaderRead],
            storageMode: storage
        )

        // Final 8-bit RGBA canvas (48 MP = ~192 MB). Allocated once and handed to CGImage without copying,
        // so peak CPU memory is one canvas instead of two.
        let canvasBytes = fullW * fullH * 4
        let canvas = UnsafeMutableRawPointer.allocate(byteCount: canvasBytes, alignment: 64)
        var canvasOwnedByImage = false
        defer { if !canvasOwnedByImage { canvas.deallocate() } }
        var tileRowBuf = [UInt8](repeating: 255, count: maxTileW * maxTileH * 4)

        let tilesX = (fullW + tileSize - 1) / tileSize
        let tilesY = (fullH + tileSize - 1) / tileSize
        let totalTiles = max(1, tilesX * tilesY)
        var completedTiles = 0

        for ty in 0..<tilesY {
            let y0 = ty * tileSize
            let th = min(tileSize, fullH - y0)
            for tx in 0..<tilesX {
                let x0 = tx * tileSize
                let tw = min(tileSize, fullW - x0)

                try autoreleasepool {
                    let curP3 = (tw == maxTileW && th == maxTileH)
                        ? tileP3
                        : try engine.makeTexture(width: tw, height: th, pixelFormat: .rgba16Float)
                    let curAP0 = (tw == maxTileW && th == maxTileH)
                        ? tileAP0
                        : try engine.makeTexture(width: tw, height: th, pixelFormat: .rgba16Float)
                    let curLifted = (tw == maxTileW && th == maxTileH)
                        ? tileLifted
                        : try engine.makeTexture(width: tw, height: th, pixelFormat: .rgba16Float)
                    let curOut = (tw == maxTileW && th == maxTileH)
                        ? tileOut
                        : try engine.makeTexture(
                            width: tw,
                            height: th,
                            pixelFormat: .rgba8Unorm,
                            usage: [.shaderWrite, .shaderRead],
                            storageMode: storage
                        )

                    guard let cb = engine.commandQueue.makeCommandBuffer() else {
                        throw FilmicMetalError.commandBufferFailed
                    }

                    let tileRect = CGRect(x: x0, y: y0, width: tw, height: th)
                    loader.renderLinearP3Tile(
                        from: effectiveSource,
                        tileRectTopLeft: tileRect,
                        destination: curP3,
                        commandBuffer: cb
                    )
                    engine.encodeP3ToAP0(commandBuffer: cb, inputP3: curP3, outputAP0: curAP0)

                    let originUV = SIMD2<Float>(Float(x0) / Float(fullW), Float(y0) / Float(fullH))
                    let scaleUV = SIMD2<Float>(Float(tw) / Float(fullW), Float(th) / Float(fullH))

                    engine.encodeExposureAndGuidedLift(
                        cb: cb,
                        inAP0: curAP0,
                        meanAB: fields.meanAB,
                        outAP0: curLifted,
                        exposureEV: totalExposureEV,
                        maxLiftEV: maxLiftEV,
                        tileOriginUV: originUV,
                        tileScaleUV: scaleUV
                    )

                    engine.encodeComposeFilmLook(
                        cb: cb,
                        liftedAP0: curLifted,
                        fields: fields,
                        lutTexture: lutTexture,
                        outputSRGB: curOut,
                        recipe: recipe,
                        options: options,
                        baselineOnly: false,
                        tileOriginUV: originUV,
                        tileScaleUV: scaleUV,
                        fullImageSize: SIMD2<Float>(Float(fullW), Float(fullH)),
                        tileOriginPx: SIMD2<Float>(Float(x0), Float(y0))
                    )

                    #if os(macOS)
                    if let blit = cb.makeBlitCommandEncoder() {
                        blit.synchronize(resource: curOut)
                        blit.endEncoding()
                    }
                    #endif

                    cb.commit()
                    cb.waitUntilCompleted()

                    // Direct GPU-rounded RGBA8 tile readback -> memcpy rows into final canvas
                    let tileBytesPerRow = tw * 4
                    tileRowBuf.withUnsafeMutableBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        curOut.getBytes(
                            base,
                            bytesPerRow: tileBytesPerRow,
                            from: MTLRegionMake2D(0, 0, tw, th),
                            mipmapLevel: 0
                        )
                    }

                    tileRowBuf.withUnsafeBytes { srcRaw in
                        guard let srcBase = srcRaw.baseAddress else { return }
                        for row in 0..<th {
                            let dstOff = ((y0 + row) * fullW + x0) * 4
                            memcpy(canvas.advanced(by: dstOff), srcBase.advanced(by: row * tileBytesPerRow), tileBytesPerRow)
                        }
                    }
                }

                completedTiles += 1
                progress?(Double(completedTiles) / Double(totalTiles))
            }
        }

        canvasOwnedByImage = true
        return try FilmicMetalEngine.makeOwnedRGBA8CGImage(buffer: canvas, width: fullW, height: fullH)
    }

    /// Encodes a rendered full-resolution `CGImage` to JPEG or HEIC `Data`, preserving EXIF metadata
    /// (with orientation normalized to 1 since pixels are already oriented upright) and optionally
    /// embedding the Apple Live Photo asset identifier (`MakerApple["17"]`) for paired video playback.
    public static func encodeImageData(
        cgImage: CGImage,
        metadata: [CFString: Any]?,
        utType: UTType = .jpeg,
        quality: CGFloat = 0.94,
        livePhotoAssetIdentifier: String? = nil
    ) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil) else {
            throw TiledExportError.imageDestinationFailed
        }

        var props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        if let meta = metadata {
            if let exif = meta[kCGImagePropertyExifDictionary] {
                props[kCGImagePropertyExifDictionary] = exif
            }
            if let tiff = meta[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                var cleanTiff = tiff
                cleanTiff[kCGImagePropertyTIFFOrientation] = 1
                props[kCGImagePropertyTIFFDictionary] = cleanTiff
            }
            if let gps = meta[kCGImagePropertyGPSDictionary] {
                props[kCGImagePropertyGPSDictionary] = gps
            }
        }
        if let assetID = livePhotoAssetIdentifier {
            var makerApple = (props[kCGImagePropertyMakerAppleDictionary] as? [String: Any]) ?? [:]
            makerApple["17"] = assetID
            props[kCGImagePropertyMakerAppleDictionary] = makerApple
        }
        props[kCGImagePropertyOrientation] = 1

        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw TiledExportError.finalizeFailed
        }
        return data as Data
    }
}
