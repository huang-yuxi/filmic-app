import CoreGraphics
import Foundation

/// Parsed EXIF exposure metadata from a RAW, JPEG, or HEIC image.
public struct ExifExposureInfo: Equatable, Sendable {
    public let iso: Double?
    public let exposureTime: Double?
    public let fNumber: Double?
    public let ev100: Double?
    public let cameraMake: String?
    public let cameraModel: String?
    public let lensModel: String?

    public init(
        iso: Double? = nil,
        exposureTime: Double? = nil,
        fNumber: Double? = nil,
        ev100: Double? = nil,
        cameraMake: String? = nil,
        cameraModel: String? = nil,
        lensModel: String? = nil
    ) {
        self.iso = iso
        self.exposureTime = exposureTime
        self.fNumber = fNumber
        self.ev100 = ev100
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
    }

    public static let empty = ExifExposureInfo()
}

/// Normalized face bounding box in top-left image coordinates (0...1), matching `filmic/tone.py`.
public struct DetectedFace: Equatable, Sendable {
    /// Bounding box in normalized top-left coordinates (x, y, width, height in 0...1).
    public let rect: CGRect
    public let confidence: Float

    public init(rect: CGRect, confidence: Float) {
        self.rect = rect
        self.confidence = confidence
    }
}

public enum SceneKey: String, Equatable, Sendable {
    case night
    case highKey = "high_key"
    case normal
}

/// Output of EXIF EV100 + histogram + Vision face metering, matching `compute_auto_exposure_ev` in `filmic/tone.py`.
public struct MeteringStats: Equatable, Sendable {
    public let sceneKey: SceneKey
    public let exifEV100: Double?
    public let appliedEV: Float
    public let sceneEV: Float
    public let faceDeltaEV: Float
    public let faceShadowExtraEV: Float
    public let faceLumaAnchored: Float?
    public let p50: Float
    public let p99: Float
    public let dynamicRangeStops: Float
    public let faceCount: Int

    public var isFaceRescued: Bool {
        faceCount > 0 && (abs(faceDeltaEV) >= 0.05 || faceShadowExtraEV >= 0.05)
    }

    /// Computes capped guided-filter max shadow lift (EV), calibrated for CoreImage linear ProRAW/HEIC
    /// so shadows open organically without washing out sunlit daylight midtones.
    public func maxShadowLiftEV(recipeStrength: Float, facePriority: Bool) -> Float {
        let extraEV = facePriority ? faceShadowExtraEV : 0.0
        if recipeStrength <= 0.0 && extraEV <= 0.0 {
            return 0.0
        }
        let baseLift: Float
        if sceneKey == .night {
            baseLift = 0.45
        } else {
            baseLift = min(max(0.32 + 0.14 * max(dynamicRangeStops - 3.5, 0.0), 0.32), 0.85)
        }
        return min(max(baseLift * recipeStrength + extraEV, 0.0), 1.20)
    }
}
