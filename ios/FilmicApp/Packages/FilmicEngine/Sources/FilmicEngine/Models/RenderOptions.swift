import CoreGraphics
import Foundation

/// Leica-inspired exposure metering modes controlling both live camera AE and linear ProRAW development.
public enum MeteringMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case multi
    case highlightWeighted
    case spot
    case face

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .multi: return "MULTI"
        case .highlightWeighted: return "HI-WT"
        case .spot: return "SPOT"
        case .face: return "FACE"
        }
    }

    public var displayName: String {
        switch self {
        case .multi: return "Multi (Global)"
        case .highlightWeighted: return "Highlight-Weighted"
        case .spot: return "Spot (Focused)"
        case .face: return "Face Priority"
        }
    }

    public var symbolName: String {
        switch self {
        case .multi: return "viewfinder"
        case .highlightWeighted: return "sun.max.fill"
        case .spot: return "scope"
        case .face: return "face.smiling.inverse"
        }
    }

    /// Hardware AE bias offset applied in live Auto/Av/Tv mode (Leica Highlight-Weighted protects bright skies & neon).
    public var hardwareAEBiasOffsetEV: Float {
        switch self {
        case .highlightWeighted: return -0.70
        default: return 0.0
        }
    }
}

/// Optical frame aspect ratios (from native 4:3 to Rolleiflex 1:1 Square and Hasselblad 65:24 XPan).
public enum AspectRatioOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case ratio4x3
    case ratio3x2
    case square1x1
    case xpan65x24

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .ratio4x3: return "4:3"
        case .ratio3x2: return "3:2"
        case .square1x1: return "1:1"
        case .xpan65x24: return "XPAN"
        }
    }

    public var displayName: String {
        switch self {
        case .ratio4x3: return "4:3 Native"
        case .ratio3x2: return "3:2 Classic 35mm"
        case .square1x1: return "1:1 Square (6×6)"
        case .xpan65x24: return "65:24 XPan Panoramic"
        }
    }

    /// Target width/height ratio for a frame of the given orientation.
    /// XPan (65:24) is always panoramic wide; 3:2 and 4:3 follow device/image orientation; 1:1 is always square.
    public func targetWidthOverHeight(isLandscape: Bool) -> CGFloat {
        switch self {
        case .ratio4x3:  return isLandscape ? (4.0 / 3.0) : (3.0 / 4.0)
        case .ratio3x2:  return isLandscape ? (3.0 / 2.0) : (2.0 / 3.0)
        case .square1x1: return 1.0
        case .xpan65x24: return 65.0 / 24.0
        }
    }

    /// Computes a centered crop rect (in pixel coordinates) inside an image of size `(width, height)`.
    public func cropRect(forWidth width: Int, height: Int) -> CGRect {
        let w = CGFloat(width)
        let h = CGFloat(height)
        guard w > 1 && h > 1 else { return CGRect(x: 0, y: 0, width: w, height: h) }
        if self == .ratio4x3 {
            return CGRect(x: 0, y: 0, width: w, height: h)
        }
        let isLandscape = w >= h
        let targetAspect = targetWidthOverHeight(isLandscape: isLandscape)
        let currentAspect = w / h

        let cropW: CGFloat
        let cropH: CGFloat
        if currentAspect > targetAspect {
            // Source is wider than target -> crop left & right
            cropH = h
            cropW = (h * targetAspect).rounded()
        } else {
            // Source is taller than target -> crop top & bottom
            cropW = w
            cropH = (w / targetAspect).rounded()
        }
        let clampedW = min(w, max(2, cropW))
        let clampedH = min(h, max(2, cropH))
        let originX = ((w - clampedW) * 0.5).rounded()
        let originY = ((h - clampedH) * 0.5).rounded()
        return CGRect(x: originX, y: originY, width: clampedW, height: clampedH)
    }

    /// Crops a `CGImage` cleanly to this aspect ratio (returns original untouched if `.ratio4x3`).
    public func crop(_ image: CGImage) -> CGImage {
        guard self != .ratio4x3 else { return image }
        let rect = cropRect(forWidth: image.width, height: image.height)
        return image.cropping(to: rect) ?? image
    }
}

/// 3-step optical halation & Black Pro-Mist bloom toggle matching `filmic/presets.py`.
public enum OpticalGlowMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case crisp
    case subtle
    case dreamy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .crisp: return "Crisp"
        case .subtle: return "Subtle"
        case .dreamy: return "Dreamy"
        }
    }

    /// Multiplier on stock halation channel weights.
    public var halationScale: Float {
        switch self {
        case .crisp: return 0.22
        case .subtle: return 1.0
        case .dreamy: return 1.75
        }
    }

    /// Additional Black Pro-Mist bloom strength combined with the stock default.
    public func proMistStrength(for recipe: FilmRecipe) -> Float {
        switch self {
        case .crisp:
            return 0.0
        case .subtle:
            return recipe.diffusionStrength
        case .dreamy:
            return max(0.32, recipe.diffusionStrength + 0.24)
        }
    }

    /// Luminance threshold above which linear highlight halation activates.
    public var halationThreshold: Float {
        switch self {
        case .crisp: return 0.90
        case .subtle: return 0.65
        case .dreamy: return 0.42
        }
    }

    /// Grain amplitude multiplier (matching presets.py crisp 0.75x / dreamy 1.15x).
    public var grainScale: Float {
        switch self {
        case .crisp: return 0.75
        case .subtle: return 1.0
        case .dreamy: return 1.15
        }
    }
}

/// Complete user-adjustable render state for a single photo.
public struct RenderOptions: Equatable, Sendable {
    public var opticalGlow: OpticalGlowMode
    public var meteringMode: MeteringMode
    public var aspectRatio: AspectRatioOption
    /// Backward-compatible convenience mirror (`meteringMode == .face`).
    public var facePriorityMetering: Bool {
        get { meteringMode == .face }
        set { meteringMode = newValue ? .face : .multi }
    }
    /// Optional user exposure trim on top of automatic scene/face metering (-2.0 ... +2.0 EV).
    public var manualExposureEV: Float
    /// Blend intensity between clean baseline and active film recipe (0.0 ... 1.0).
    public var lookIntensity: Float
    /// Deterministic grain seed per photo.
    public var grainSeed: UInt32
    /// When true (photos shot directly by Filmic's live camera), preserves the camera's metered/manual
    /// exposure so saved photos match the live viewfinder instead of auto-boosting daylight by +1–2 EV.
    public var preserveCameraExposure: Bool

    public init(
        opticalGlow: OpticalGlowMode = .subtle,
        meteringMode: MeteringMode? = nil,
        facePriorityMetering: Bool = true,
        aspectRatio: AspectRatioOption = .ratio4x3,
        manualExposureEV: Float = 0.0,
        lookIntensity: Float = 1.0,
        grainSeed: UInt32 = 42,
        preserveCameraExposure: Bool = false
    ) {
        self.opticalGlow = opticalGlow
        self.meteringMode = meteringMode ?? (facePriorityMetering ? .face : .multi)
        self.aspectRatio = aspectRatio
        self.manualExposureEV = manualExposureEV
        self.lookIntensity = lookIntensity
        self.grainSeed = grainSeed
        self.preserveCameraExposure = preserveCameraExposure
    }
}
