import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

public enum LinearImageError: Error, LocalizedError {
    case unsupportedInput
    case decodeFailed(String)
    case textureCreationFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedInput:
            return "Unsupported image input."
        case .decodeFailed(let reason):
            return "Failed to decode image: \(reason)"
        case .textureCreationFailed:
            return "Failed to allocate Metal texture for decoded image."
        }
    }
}

/// Source photo representation preserving full-resolution linear Core Image backing + EXIF metadata.
public struct LoadedPhotoSource: @unchecked Sendable {
    public let fullResLinearP3: CIImage
    public let fullSize: CGSize
    public let isRAW: Bool
    public let exif: ExifExposureInfo
    public let metadataProperties: [CFString: Any]?
    public let displayName: String

    public init(
        fullResLinearP3: CIImage,
        fullSize: CGSize,
        isRAW: Bool,
        exif: ExifExposureInfo,
        metadataProperties: [CFString: Any]?,
        displayName: String
    ) {
        self.fullResLinearP3 = fullResLinearP3
        self.fullSize = fullSize
        self.isRAW = isRAW
        self.exif = exif
        self.metadataProperties = metadataProperties
        self.displayName = displayName
    }
}

/// Decodes Camera RAW (DNG / ARW / ProRAW / etc.) via `CIRAWFilter` in linear light,
/// as well as JPEG/HEIC/PNG, into extended linear Display P3 `CIImage` and Metal `rgba16Float` textures.
public final class LinearImageLoader: @unchecked Sendable {
    private static let rawExtensions: Set<String> = [
        "dng", "arw", "cr2", "cr3", "nef", "raf", "orf", "rw2", "pef", "srw", "raw"
    ]

    public let ciContext: CIContext
    public let extendedLinearP3: CGColorSpace

    public init(device: MTLDevice, commandQueue: MTLCommandQueue) {
        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpace(name: CGColorSpace.linearDisplayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.extendedLinearP3 = linearP3
        self.ciContext = CIContext(
            mtlCommandQueue: commandQueue,
            options: [
                .workingColorSpace: linearP3,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: false,
                .allowLowPower: false
            ]
        )
    }

    public func loadPhoto(from url: URL) throws -> LoadedPhotoSource {
        let ext = url.pathExtension.lowercased()
        let (exif, props) = ExifReader.read(from: url)
        let isRAW = Self.rawExtensions.contains(ext)

        if isRAW, let rawFilter = CIRAWFilter(imageURL: url) {
            configureLinearRAWFilter(rawFilter)
            if let out = rawFilter.outputImage {
                let normalized = normalizeOrigin(out)
                return LoadedPhotoSource(
                    fullResLinearP3: normalized,
                    fullSize: normalized.extent.size,
                    isRAW: true,
                    exif: exif,
                    metadataProperties: props,
                    displayName: url.lastPathComponent
                )
            }
        }

        guard let ciImg = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            throw LinearImageError.decodeFailed("Unable to open \(url.lastPathComponent)")
        }
        let normalized = normalizeOrigin(ciImg)
        return LoadedPhotoSource(
            fullResLinearP3: normalized,
            fullSize: normalized.extent.size,
            isRAW: false,
            exif: exif,
            metadataProperties: props,
            displayName: url.lastPathComponent
        )
    }

    public func loadPhoto(from data: Data, filenameHint: String = "photo.jpg") throws -> LoadedPhotoSource {
        let ext = (filenameHint as NSString).pathExtension.lowercased()
        let (exif, props) = ExifReader.read(from: data)
        let utiHint = UTType(filenameExtension: ext)?.identifier
        let isRAW = Self.rawExtensions.contains(ext) || Self.isRawData(data)

        if isRAW, let rawFilter = CIRAWFilter(imageData: data, identifierHint: utiHint) {
            configureLinearRAWFilter(rawFilter)
            if let out = rawFilter.outputImage {
                let normalized = normalizeOrigin(out)
                return LoadedPhotoSource(
                    fullResLinearP3: normalized,
                    fullSize: normalized.extent.size,
                    isRAW: true,
                    exif: exif,
                    metadataProperties: props,
                    displayName: filenameHint
                )
            }
        }

        guard let ciImg = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw LinearImageError.decodeFailed("Unable to decode image data (\(filenameHint))")
        }
        let normalized = normalizeOrigin(ciImg)
        return LoadedPhotoSource(
            fullResLinearP3: normalized,
            fullSize: normalized.extent.size,
            isRAW: false,
            exif: exif,
            metadataProperties: props,
            displayName: filenameHint
        )
    }

    /// Configures `CIRAWFilter` to deliver un-boosted, linear scene-referred RAW output
    /// so our guided-filter shadow lift and physical film LUT curves operate on clean linear light.
    private func configureLinearRAWFilter(_ filter: CIRAWFilter) {
        filter.isGamutMappingEnabled = false
        filter.boostShadowAmount = 0.0
        // Apple ProRAW stores its multi-frame Deep Fusion exposure alignment inside the Local Tone Map;
        // keeping localToneMapAmount = 1.0 with a gentle boostAmount = 0.40 preserves full HDR highlight headroom
        // and natural deep black point matching the live viewfinder (non-ProRAW Sony/Leica RAWs stay at boost=0, ltm=0).
        if filter.isLocalToneMapSupported {
            filter.boostAmount = 0.40
            filter.localToneMapAmount = 1.0
        } else {
            filter.boostAmount = 0.0
            filter.localToneMapAmount = 0.0
        }
        filter.luminanceNoiseReductionAmount = 0.0
        filter.sharpnessAmount = 0.0
        filter.contrastAmount = 0.0
        filter.isLensCorrectionEnabled = true
        filter.extendedDynamicRangeAmount = 1.0
    }

    private func normalizeOrigin(_ image: CIImage) -> CIImage {
        let extent = image.extent
        if extent.origin.x == 0 && extent.origin.y == 0 {
            return image
        }
        return image.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
    }

    private static func isRawData(_ data: Data) -> Bool {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let typeID = CGImageSourceGetType(src) as String?,
              let ut = UTType(typeID) else {
            return false
        }
        return ut.conforms(to: .rawImage)
    }

    /// Renders a scaled linear Display P3 `rgba16Float` Metal texture directly on GPU (zero CPU pixel copy).
    /// Note: Core Image uses bottom-left origin; we vertically flip during render so Metal texture `(0,0)` is top-left.
    public func renderLinearP3Texture(
        from source: LoadedPhotoSource,
        maxLongEdge: Int,
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer
    ) throws -> MTLTexture {
        let srcW = source.fullSize.width
        let srcH = source.fullSize.height
        let longEdge = max(srcW, srcH)
        let scale: CGFloat
        if maxLongEdge > 0 && longEdge > CGFloat(maxLongEdge) {
            scale = CGFloat(maxLongEdge) / longEdge
        } else {
            scale = 1.0
        }

        let targetW = max(1, Int((srcW * scale).rounded()))
        let targetH = max(1, Int((srcH * scale).rounded()))

        var ci = source.fullResLinearP3
        if scale < 1.0 {
            ci = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        // Flip Y so Metal texture row 0 corresponds to visual top of the image.
        ci = ci.transformed(by: CGAffineTransform(scaleX: 1.0, y: -1.0)
            .translatedBy(x: 0, y: -CGFloat(targetH)))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: targetW,
            height: targetH,
            mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .private

        guard let texture = device.makeTexture(descriptor: desc) else {
            throw LinearImageError.textureCreationFailed
        }

        ciContext.render(
            ci,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: CGRect(x: 0, y: 0, width: targetW, height: targetH),
            colorSpace: extendedLinearP3
        )
        return texture
    }

    /// Renders a single top-left-coordinate tile of the full-resolution source into an `rgba16Float` linear P3 texture.
    public func renderLinearP3Tile(
        from source: LoadedPhotoSource,
        tileRectTopLeft: CGRect,
        destination texture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) {
        let fullH = source.fullSize.height
        // Flip full image to top-left origin and shift tileRectTopLeft.origin to (0, 0).
        let flipped = source.fullResLinearP3.transformed(
            by: CGAffineTransform(scaleX: 1.0, y: -1.0)
                .translatedBy(x: -tileRectTopLeft.origin.x, y: -(fullH - tileRectTopLeft.origin.y))
        )
        let bounds = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        ciContext.render(
            flipped,
            to: texture,
            commandBuffer: commandBuffer,
            bounds: bounds,
            colorSpace: extendedLinearP3
        )
    }

    /// Creates a fast sRGB `CGImage` suitable for Vision face detection.
    public func makeVisionCGImage(from source: LoadedPhotoSource, maxLongEdge: Int = 1024) -> CGImage? {
        let longEdge = max(source.fullSize.width, source.fullSize.height)
        let scale = longEdge > CGFloat(maxLongEdge) ? CGFloat(maxLongEdge) / longEdge : 1.0
        let scaled = scale < 1.0
            ? source.fullResLinearP3.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            : source.fullResLinearP3
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return ciContext.createCGImage(scaled, from: scaled.extent, format: .RGBA8, colorSpace: srgb)
    }
}
