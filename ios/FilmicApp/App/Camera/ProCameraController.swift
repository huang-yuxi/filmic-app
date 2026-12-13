import AVFoundation
import CoreGraphics
import CoreVideo
import FilmicEngine
import Foundation
import Metal
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Pro Camera Types

enum ExposureControlMode: String, CaseIterable, Identifiable, Sendable {
    case auto = "P"
    case aperturePriority = "A"
    case shutterPriority = "S"
    case manual = "M"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "AUTO"
        case .aperturePriority: return "Av"
        case .shutterPriority: return "Tv"
        case .manual: return "M"
        }
    }
}

enum WhiteBalancePreset: String, CaseIterable, Identifiable {
    case auto = "AWB"
    case tungsten3200K = "3200K"
    case warm4200K = "4200K"
    case daylight5500K = "5500K"
    case shade6500K = "6500K"

    var id: String { rawValue }

    var kelvin: Float? {
        switch self {
        case .auto: return nil
        case .tungsten3200K: return 3200
        case .warm4200K: return 4200
        case .daylight5500K: return 5500
        case .shade6500K: return 6500
        }
    }
}

/// 35mm-equivalent focal length switcher.
/// 24mm / 28mm / 35mm / 48mm all stay on the Main 48MP Wide camera so variable aperture remains active!
enum CameraLensOption: String, CaseIterable, Identifiable, Sendable {
    case mm13 = "13"
    case mm24 = "24"
    case mm28 = "28"
    case mm35 = "35"
    case mm48 = "48"
    case mm120 = "120"

    var id: String { rawValue }
    var activeLabel: String { "\(rawValue)mm" }

    var zoomFactor: CGFloat {
        switch self {
        case .mm13:  return 1.0
        case .mm24:  return 1.0
        case .mm28:  return 28.0 / 24.0
        case .mm35:  return 35.0 / 24.0
        case .mm48:  return 2.0
        case .mm120: return 1.0
        }
    }

    static var defaultLensChoices: [CameraLensOption] {
        [.mm24, .mm28, .mm35, .mm48]
    }
}

/// User-selectable photo output resolution (persisted in UserDefaults).
enum CaptureOutputResolution: Int, CaseIterable, Identifiable, Sendable {
    case mp12 = 12
    case mp24 = 24
    case mp48 = 48

    var id: Int { rawValue }

    var label: String { "\(rawValue) MP" }

    var subtitle: String {
        switch self {
        case .mp12: return "4032×3024 · Fastest, smallest (~3 MB)"
        case .mp24: return "5712×4284 · Crisp daily balance (~6 MB)"
        case .mp48: return "8064×6048 · Maximum sensor detail (~12 MB)"
        }
    }

    var maxLongEdge: Int {
        switch self {
        case .mp12: return 4032
        case .mp24: return 5712
        case .mp48: return 0
        }
    }
}

/// Clean usage-based organizer for the 19 film stocks & CCD looks in Capture.
enum FilmStripGroup: String, CaseIterable, Identifiable, Sendable {
    case favorites = "Favs"
    case portrait = "Portrait"
    case everyday = "Everyday"
    case vividSlide = "Slide"
    case cinema = "Cinema"
    case ccd = "CCD"
    case bw = "B&W"
    case all = "All"

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .favorites: return "Favorites"
        case .portrait: return "Portrait"
        case .everyday: return "Everyday"
        case .vividSlide: return "Vivid & Slide"
        case .cinema: return "Cinema"
        case .ccd: return "Digital CCD"
        case .bw: return "Monochrome B&W"
        case .all: return "All Stocks"
        }
    }

    var pillLabel: String {
        switch self {
        case .favorites: return "Favs"
        case .portrait: return "Portrait"
        case .everyday: return "Everyday"
        case .vividSlide: return "Slide"
        case .cinema: return "Cinema"
        case .ccd: return "CCD"
        case .bw: return "B&W"
        case .all: return "All"
        }
    }

    var symbolName: String {
        switch self {
        case .favorites: return "star.fill"
        case .portrait: return "person.crop.rectangle"
        case .everyday: return "sun.max"
        case .vividSlide: return "photo.on.rectangle.angled"
        case .cinema: return "film"
        case .ccd: return "camera.metering.matrix"
        case .bw: return "circle.lefthalf.filled"
        case .all: return "square.grid.2x2"
        }
    }

    func matches(_ recipe: FilmRecipe, favorites: Set<String>) -> Bool {
        switch self {
        case .favorites:
            return favorites.contains(recipe.id)
        case .portrait:
            return recipe.category == "Subtle / Portrait"
        case .everyday:
            return recipe.category == "Warm / Everyday"
        case .vividSlide:
            return recipe.category == "Vivid / Travel" || recipe.category == "Vivid / Slide"
        case .cinema:
            return recipe.category == "Cinema / Optical"
        case .ccd:
            return recipe.category == "Digital / CCD"
        case .bw:
            return recipe.isBW || recipe.category == "Monochrome"
        case .all:
            return true
        }
    }
}

struct RecipeSidecar: Codable {
    let capturedAtISO8601: String
    let recipeID: String
    let opticalGlow: OpticalGlowMode
    let meteringMode: MeteringMode
    let aspectRatio: AspectRatioOption
    let exposureMode: String
    let aperture: Float
    let shutterSeconds: Double
    let iso: Float
    let whiteBalance: String
    let rawFilename: String
}

/// Thread-safe bridge carrying the latest camera frame & look parameters to the `MTKView` renderer.
final class LiveViewfinderFrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pixelBuffer: CVPixelBuffer?
    private var recipe: FilmRecipe?
    private var lutTexture: MTLTexture?
    private var glowMode: OpticalGlowMode = .subtle
    private var frameCounter: UInt32 = 0
    private var lookVersion: UInt32 = 0

    struct Snapshot {
        let pixelBuffer: CVPixelBuffer?
        let recipe: FilmRecipe?
        let lut: MTLTexture?
        let glow: OpticalGlowMode
        let frameCounter: UInt32
        let lookVersion: UInt32
    }

    func updateFrame(_ pb: CVPixelBuffer) {
        lock.lock()
        pixelBuffer = pb
        frameCounter &+= 1
        lock.unlock()
    }

    func updateLook(recipe: FilmRecipe, lut: MTLTexture, glow: OpticalGlowMode) {
        lock.lock()
        self.recipe = recipe
        self.lutTexture = lut
        self.glowMode = glow
        lookVersion &+= 1
        lock.unlock()
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            pixelBuffer: pixelBuffer,
            recipe: recipe,
            lut: lutTexture,
            glow: glowMode,
            frameCounter: frameCounter,
            lookVersion: lookVersion
        )
    }
}

// MARK: - ProCameraController (UI state only; AVFoundation lives in CameraSessionCore)

@MainActor
final class ProCameraController: ObservableObject {
    nonisolated static let standardShutterDenominators: [Double] = [
        8000, 4000, 2000, 1000, 500, 250, 125, 60, 30, 15, 8, 4, 2, 1
    ]

    private(set) var pipeline: FilmicPipeline?
    let frameBox = LiveViewfinderFrameBox()
    private let core = CameraSessionCore()

    // Film look, organized stock groups, Leica metering & optical frame aspect ratio
    @Published private(set) var recipes: [FilmRecipe] = []
    @Published var selectedRecipe: FilmRecipe? { didSet { pushLookToViewfinder() } }
    @Published var selectedFilmGroup: FilmStripGroup = FilmStripGroup(
        rawValue: UserDefaults.standard.string(forKey: "FilmicSelectedFilmGroup") ?? ""
    ) ?? .favorites {
        didSet { UserDefaults.standard.set(selectedFilmGroup.rawValue, forKey: "FilmicSelectedFilmGroup") }
    }
    @Published var favoriteRecipeIDs: Set<String> = {
        if let saved = UserDefaults.standard.stringArray(forKey: "FilmicFavoriteRecipeIDs"), !saved.isEmpty {
            return Set(saved)
        }
        return ["portra_400", "gold_200", "cinestill_800t", "ilford_hp5", "leica_m9_ccd"]
    }() {
        didSet {
            UserDefaults.standard.set(Array(favoriteRecipeIDs).sorted(), forKey: "FilmicFavoriteRecipeIDs")
        }
    }
    @Published var opticalGlow: OpticalGlowMode { didSet { pushLookToViewfinder() } }
    @Published var meteringMode: MeteringMode { didSet { applyMeteringModeChange() } }
    @Published var aspectRatio: AspectRatioOption
    @Published var showGrid: Bool
    @Published private(set) var spotMeterPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)

    // Persisted Startup Defaults (applied every time Filmic launches)
    @Published var defaultFocalLength: CameraLensOption = CameraLensOption(
        rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultFocalLength") ?? ""
    ) ?? .mm24 {
        didSet { UserDefaults.standard.set(defaultFocalLength.rawValue, forKey: "FilmicDefaultFocalLength") }
    }
    @Published var defaultRecipeID: String = UserDefaults.standard.string(forKey: "FilmicDefaultRecipeID") ?? "portra_400" {
        didSet { UserDefaults.standard.set(defaultRecipeID, forKey: "FilmicDefaultRecipeID") }
    }
    @Published var defaultExposureMode: ExposureControlMode = ExposureControlMode(
        rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultExposureMode") ?? ""
    ) ?? .auto {
        didSet { UserDefaults.standard.set(defaultExposureMode.rawValue, forKey: "FilmicDefaultExposureMode") }
    }
    @Published var defaultOpticalGlow: OpticalGlowMode = OpticalGlowMode(
        rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultOpticalGlow") ?? ""
    ) ?? .subtle {
        didSet { UserDefaults.standard.set(defaultOpticalGlow.rawValue, forKey: "FilmicDefaultOpticalGlow") }
    }
    @Published var defaultMeteringMode: MeteringMode = MeteringMode(
        rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultMeteringMode") ?? ""
    ) ?? .multi {
        didSet { UserDefaults.standard.set(defaultMeteringMode.rawValue, forKey: "FilmicDefaultMeteringMode") }
    }
    @Published var defaultAspectRatio: AspectRatioOption = AspectRatioOption(
        rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultAspectRatio") ?? ""
    ) ?? .ratio4x3 {
        didSet { UserDefaults.standard.set(defaultAspectRatio.rawValue, forKey: "FilmicDefaultAspectRatio") }
    }
    @Published var defaultShowGrid: Bool = UserDefaults.standard.object(forKey: "FilmicDefaultShowGrid") as? Bool ?? true {
        didSet { UserDefaults.standard.set(defaultShowGrid, forKey: "FilmicDefaultShowGrid") }
    }
    private var didApplyInitialMode = false

    // Hardware capabilities
    @Published private(set) var availableLenses: [CameraLensOption] = [.mm24, .mm28, .mm35, .mm48]
    @Published private(set) var selectedLens: CameraLensOption
    @Published private(set) var supportsVariableAperture: Bool = false
    @Published private(set) var availableApertureStops: [Float] = []
    @Published private(set) var availableShutterSeconds: [Double] = [1.0/1000, 1.0/500, 1.0/250, 1.0/125, 1.0/60, 1.0/30, 1.0/15, 1.0/4]
    @Published private(set) var minISO: Float = 50
    @Published private(set) var maxISO: Float = 3200
    @Published private(set) var proRAWAvailable: Bool = false
    @Published private(set) var maxPhotoMegapixels: Double = 12
    @Published private(set) var supportsFocusTracking: Bool = false
    @Published var focusTrackingEnabled: Bool = UserDefaults.standard.object(forKey: "FilmicFocusTrackingEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(focusTrackingEnabled, forKey: "FilmicFocusTrackingEnabled")
            if !focusTrackingEnabled {
                resetAutoFocus()
            }
        }
    }

    // User targets
    @Published private(set) var exposureMode: ExposureControlMode = .auto
    @Published private(set) var whiteBalance: WhiteBalancePreset = .auto
    @Published var captureProRAW: Bool = UserDefaults.standard.object(forKey: "FilmicCaptureProRAW") as? Bool ?? true {
        didSet { UserDefaults.standard.set(captureProRAW, forKey: "FilmicCaptureProRAW") }
    }
    @Published var outputResolution: CaptureOutputResolution = CaptureOutputResolution(
        rawValue: UserDefaults.standard.integer(forKey: "FilmicOutputResolution")
    ) ?? .mp24 {
        didSet {
            UserDefaults.standard.set(outputResolution.rawValue, forKey: "FilmicOutputResolution")
            #if !targetEnvironment(simulator)
            core.setPreferredPhotoMegapixels(outputResolution.rawValue)
            #endif
        }
    }
    @Published var saveOriginalToPhotos: Bool = UserDefaults.standard.object(forKey: "FilmicSaveOriginalToPhotos") as? Bool ?? false {
        didSet { UserDefaults.standard.set(saveOriginalToPhotos, forKey: "FilmicSaveOriginalToPhotos") }
    }
    @Published private(set) var targetAperture: Float = 1.8
    @Published private(set) var targetShutterSeconds: Double = 1.0 / 125.0
    @Published private(set) var targetISO: Float = 100
    @Published private(set) var exposureBiasEV: Float = 0.0
    @Published private(set) var isManualFocus: Bool = false
    @Published private(set) var manualFocusPosition: Float = 0.7

    // Live sensor readouts (throttled to ~8 Hz by the core)
    @Published private(set) var telemetry = CameraTelemetry(aperture: 1.8, shutterSeconds: 1.0 / 120.0, iso: 100, kelvin: 5500, ev100: 10.0)
    @Published private(set) var detectedFaceRects: [CGRect] = []
    @Published private(set) var trackedSubjectRect: CGRect?
    @Published private(set) var focusReticlePoint: CGPoint?

    // Capture state
    @Published private(set) var permissionDenied: Bool = false
    @Published private(set) var isCapturing: Bool = false
    @Published private(set) var isDevelopingLastShot: Bool = false
    @Published private(set) var shutterFlashActive: Bool = false
    @Published private(set) var isCameraControlFullscreen: Bool = false
    @Published private(set) var videoRotationAngle: CGFloat = 90
    @Published private(set) var lastCapturedThumbnail: CGImage?
    @Published private(set) var lastCapturedRawURL: URL?
    @Published var statusToast: String?
    @Published var errorMessage: String?

    init() {
        let savedLens = CameraLensOption(
            rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultFocalLength") ?? ""
        ) ?? .mm24
        let savedGlow = OpticalGlowMode(
            rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultOpticalGlow") ?? ""
        ) ?? .subtle
        let savedMeter = MeteringMode(
            rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultMeteringMode") ?? ""
        ) ?? .multi
        let savedAspect = AspectRatioOption(
            rawValue: UserDefaults.standard.string(forKey: "FilmicDefaultAspectRatio") ?? ""
        ) ?? .ratio4x3
        let savedGrid = UserDefaults.standard.object(forKey: "FilmicDefaultShowGrid") as? Bool ?? true

        self.selectedLens = savedLens
        self.opticalGlow = savedGlow
        self.meteringMode = savedMeter
        self.aspectRatio = savedAspect
        self.showGrid = savedGrid
        wireCoreCallbacks()
    }

    func attach(pipeline: FilmicPipeline) {
        guard self.pipeline == nil else { return }
        self.pipeline = pipeline
        self.recipes = pipeline.recipes
        let initial = pipeline.recipes.first(where: { $0.id == defaultRecipeID })
            ?? pipeline.recipes.first(where: { $0.id == "portra_400" })
            ?? pipeline.recipes.first
        self.selectedRecipe = initial
        let idx = initial.flatMap { r in pipeline.recipes.firstIndex(where: { $0.id == r.id }) } ?? 0
        core.configureRecipeList(pipeline.recipes.map(\.short), selectedIndex: idx)
    }

    /// Filtered stocks for the active Capture category/favorites organizer.
    var filteredCaptureRecipes: [FilmRecipe] {
        let matched = recipes.filter { selectedFilmGroup.matches($0, favorites: favoriteRecipeIDs) }
        return matched.isEmpty ? recipes : matched
    }

    func countForFilmGroup(_ group: FilmStripGroup) -> Int {
        recipes.filter { group.matches($0, favorites: favoriteRecipeIDs) }.count
    }

    func isFavoriteRecipe(_ id: String) -> Bool {
        favoriteRecipeIDs.contains(id)
    }

    func toggleFavoriteRecipe(_ recipe: FilmRecipe) {
        if favoriteRecipeIDs.contains(recipe.id) {
            if favoriteRecipeIDs.count <= 1 {
                showToast("Keep at least 1 favorite stock")
                return
            }
            favoriteRecipeIDs.remove(recipe.id)
            showToast("Removed \(recipe.short) from ★ Favs")
        } else {
            favoriteRecipeIDs.insert(recipe.id)
            showToast("Pinned \(recipe.short) to ★ Favs")
        }
    }

    /// Saves the currently active lens, film stock, exposure mode, optical glow, Leica metering mode,
    /// aspect ratio, and grid state as startup defaults in one tap.
    func saveCurrentSetupAsDefaults() {
        if CameraLensOption.defaultLensChoices.contains(selectedLens) {
            defaultFocalLength = selectedLens
        }
        if let rec = selectedRecipe {
            defaultRecipeID = rec.id
        }
        defaultExposureMode = exposureMode
        defaultOpticalGlow = opticalGlow
        defaultMeteringMode = meteringMode
        defaultAspectRatio = aspectRatio
        defaultShowGrid = showGrid
        showToast("Saved current setup as defaults")
    }

    private func wireCoreCallbacks() {
        let box = frameBox
        core.onFrame = { pb in box.updateFrame(pb) }
        core.onCapabilities = { [weak self] caps in
            Task { @MainActor in self?.applyCapabilities(caps) }
        }
        core.onTelemetry = { [weak self] t in
            Task { @MainActor in self?.telemetry = t }
        }
        core.onFaces = { [weak self] rects in
            Task { @MainActor in self?.handleFaces(rects) }
        }
        core.onTrackedSubject = { [weak self] rect in
            Task { @MainActor in self?.handleTrackedSubject(rect) }
        }
        core.onError = { [weak self] msg in
            Task { @MainActor in self?.errorMessage = msg }
        }
        core.onControlRecipeSelected = { [weak self] index in
            Task { @MainActor in
                guard let self, index >= 0 && index < self.recipes.count else { return }
                let next = self.recipes[index]
                if self.selectedRecipe?.id != next.id {
                    self.selectedRecipe = next
                }
            }
        }
        core.onControlApertureSelected = { [weak self] fStop in
            Task { @MainActor in
                guard let self else { return }
                if let fStop {
                    self.setAperture(fStop)
                } else {
                    self.setExposureMode(.auto)
                }
            }
        }
        core.onControlGlowSelected = { [weak self] index in
            Task { @MainActor in
                let modes = OpticalGlowMode.allCases
                guard let self, index >= 0 && index < modes.count else { return }
                if self.opticalGlow != modes[index] {
                    self.opticalGlow = modes[index]
                }
            }
        }
        core.onControlExposureBiasChanged = { [weak self] bias in
            Task { @MainActor in
                guard let self else { return }
                let snapped = (min(max(bias, -2.0), 2.0) * 10).rounded() / 10
                if abs(self.exposureBiasEV - snapped) > 0.02 {
                    self.exposureBiasEV = snapped
                }
            }
        }
        core.onControlFullscreenChanged = { [weak self] fullscreen in
            Task { @MainActor in
                self?.isCameraControlFullscreen = fullscreen
            }
        }
    }

    private func pushLookToViewfinder() {
        guard let pipeline, let recipe = selectedRecipe else { return }
        let glow = opticalGlow
        let box = frameBox
        if let idx = recipes.firstIndex(where: { $0.id == recipe.id }),
           let gIdx = OpticalGlowMode.allCases.firstIndex(of: glow) {
            core.syncHardwareControlSelection(recipeIndex: idx, glowIndex: gIdx)
        }
        Task.detached(priority: .userInitiated) {
            if let lut = try? pipeline.lutTexture(for: recipe) {
                box.updateLook(recipe: recipe, lut: lut, glow: glow)
            }
        }
    }

    private func applyCapabilities(_ caps: CameraCapabilities) {
        availableLenses = caps.lenses
        supportsVariableAperture = caps.supportsVariableAperture
        availableApertureStops = caps.apertureStops
        if !caps.apertureStops.contains(where: { abs($0 - targetAperture) < 0.05 }) {
            targetAperture = caps.defaultAperture
        }
        availableShutterSeconds = caps.shutterStops
        minISO = caps.minISO
        maxISO = caps.maxISO
        targetISO = min(max(targetISO, caps.minISO), caps.maxISO)
        proRAWAvailable = caps.proRAWAvailable
        maxPhotoMegapixels = caps.maxPhotoMegapixels
        supportsFocusTracking = caps.supportsFocusTracking
        if !didApplyInitialMode {
            didApplyInitialMode = true
            let desired = defaultExposureMode
            if desired != .auto && (desired != .aperturePriority || caps.supportsVariableAperture) {
                setExposureMode(desired)
            } else {
                applyExposure()
            }
        } else if !caps.supportsVariableAperture && exposureMode == .aperturePriority {
            setExposureMode(.auto)
        }
    }

    private var effectiveHardwareBiasEV: Float {
        // In Manual mode user controls shutter & ISO directly; in Auto/Av/Tv apply Leica Highlight-Weighted protection bias.
        let offset: Float = (exposureMode == .manual) ? 0.0 : meteringMode.hardwareAEBiasOffsetEV
        return exposureBiasEV + offset
    }

    private var currentExposureRequest: ExposureRequest {
        ExposureRequest(
            mode: exposureMode,
            aperture: targetAperture,
            shutterSeconds: targetShutterSeconds,
            iso: targetISO,
            biasEV: effectiveHardwareBiasEV
        )
    }

    private func applyMeteringModeChange() {
        #if !targetEnvironment(simulator)
        core.setExposureBias(effectiveHardwareBiasEV)
        switch meteringMode {
        case .multi, .highlightWeighted:
            core.meterExposure(at: CGPoint(x: 0.5, y: 0.5))
        case .spot:
            core.meterExposure(at: Self.sensorPoint(fromViewPoint: spotMeterPoint, rotationAngle: videoRotationAngle))
        case .face:
            if let primary = detectedFaceRects.first {
                core.meterExposure(at: Self.sensorPoint(fromViewPoint: CGPoint(x: primary.midX, y: primary.midY), rotationAngle: videoRotationAngle))
            }
        }
        #endif
    }

    // MARK: Session lifecycle

    func startCamera() {
        updateOrientationFromWindowScene()
        #if targetEnvironment(simulator)
        availableApertureStops = [1.4, 1.8, 2.0, 2.8, 4.0]
        supportsVariableAperture = true
        targetAperture = 1.8
        availableLenses = [.mm13, .mm24, .mm28, .mm35, .mm48, .mm120]
        proRAWAvailable = true
        maxPhotoMegapixels = 48
        supportsFocusTracking = true
        #else
        core.setPreferredPhotoMegapixels(outputResolution.rawValue)
        let angle = videoRotationAngle
        let initLens = selectedLens
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            core.start(initialLens: initLens, initialRotationAngle: angle)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor in
                    guard let self else { return }
                    if granted {
                        self.core.start(initialLens: self.selectedLens, initialRotationAngle: self.videoRotationAngle)
                    } else {
                        self.permissionDenied = true
                    }
                }
            }
        default:
            permissionDenied = true
        }
        #endif
    }

    func updateOrientationFromWindowScene() {
        #if os(iOS)
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        let orientation = scene?.effectiveGeometry.interfaceOrientation ?? .portrait
        let angle: CGFloat
        switch orientation {
        case .landscapeRight:
            angle = 0
        case .landscapeLeft:
            angle = 180
        case .portraitUpsideDown:
            angle = 270
        default:
            angle = 90
        }
        if angle != videoRotationAngle {
            videoRotationAngle = angle
            #if !targetEnvironment(simulator)
            core.updateVideoRotationAngle(angle)
            #endif
        }
        #endif
    }

    func stopCamera() {
        #if !targetEnvironment(simulator)
        core.stop()
        #endif
    }

    // MARK: Lens

    func selectLens(_ lens: CameraLensOption) {
        guard lens != selectedLens else { return }
        selectedLens = lens
        #if !targetEnvironment(simulator)
        core.selectLens(lens, exposure: currentExposureRequest, whiteBalanceKelvin: whiteBalance.kelvin)
        #endif
    }

    // MARK: Exposure

    func setExposureMode(_ mode: ExposureControlMode) {
        if mode == .aperturePriority && !supportsVariableAperture {
            showToast("Variable aperture is on 24 / 28 / 35 / 48mm")
            return
        }
        if mode == .shutterPriority || mode == .manual,
           let nearest = availableShutterSeconds.min(by: { abs($0 - telemetry.shutterSeconds) < abs($1 - telemetry.shutterSeconds) }) {
            targetShutterSeconds = nearest
        }
        if mode == .manual {
            targetISO = min(max(telemetry.iso, minISO), maxISO)
        }
        if mode == .aperturePriority || mode == .manual,
           let nearestF = availableApertureStops.min(by: { abs($0 - telemetry.aperture) < abs($1 - telemetry.aperture) }) {
            targetAperture = nearestF
        }
        exposureMode = mode
        applyExposure()
    }

    func setAperture(_ fStop: Float) {
        targetAperture = fStop
        if exposureMode == .auto || exposureMode == .shutterPriority {
            exposureMode = .aperturePriority
        }
        applyExposure()
    }

    func setShutterSeconds(_ seconds: Double) {
        targetShutterSeconds = seconds
        if exposureMode == .auto || exposureMode == .aperturePriority {
            exposureMode = .shutterPriority
        }
        applyExposure()
    }

    func setISO(_ iso: Float) {
        targetISO = min(max(iso, minISO), maxISO)
        if exposureMode != .manual {
            if let nearest = availableShutterSeconds.min(by: { abs($0 - telemetry.shutterSeconds) < abs($1 - telemetry.shutterSeconds) }) {
                targetShutterSeconds = nearest
            }
            exposureMode = .manual
        }
        applyExposure()
    }

    func setExposureBias(_ ev: Float) {
        exposureBiasEV = (min(max(ev, -2.0), 2.0) * 10).rounded() / 10
        #if !targetEnvironment(simulator)
        core.setExposureBias(effectiveHardwareBiasEV)
        #endif
    }

    private func applyExposure() {
        core.syncHardwareControlSelection(
            apertureStop: targetAperture,
            isAutoAperture: exposureMode == .auto || exposureMode == .shutterPriority
        )
        #if !targetEnvironment(simulator)
        core.applyExposure(currentExposureRequest)
        #endif
    }

    // MARK: White balance & focus

    func setWhiteBalance(_ preset: WhiteBalancePreset) {
        whiteBalance = preset
        #if !targetEnvironment(simulator)
        core.applyWhiteBalance(kelvin: preset.kelvin)
        #endif
    }

    func tapToFocusAndMeter(normalizedPoint: CGPoint) {
        isManualFocus = false
        focusReticlePoint = normalizedPoint
        if meteringMode == .spot {
            spotMeterPoint = normalizedPoint
        }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            if focusReticlePoint == normalizedPoint { focusReticlePoint = nil }
        }
        let willTrack = focusTrackingEnabled && supportsFocusTracking
        #if targetEnvironment(simulator)
        if willTrack {
            let boxSize: CGFloat = 0.20
            trackedSubjectRect = CGRect(
                x: min(max(normalizedPoint.x - boxSize * 0.5, 0.04), 0.96 - boxSize),
                y: min(max(normalizedPoint.y - boxSize * 0.5, 0.04), 0.96 - boxSize),
                width: boxSize,
                height: boxSize
            )
            showToast("Tracking AF Locked")
        }
        #else
        let shouldMeterAtTap = (exposureMode == .auto) && (meteringMode == .spot || meteringMode == .multi)
        core.focus(
            at: Self.sensorPoint(fromViewPoint: normalizedPoint, rotationAngle: videoRotationAngle),
            alsoMeterExposure: shouldMeterAtTap,
            enableTracking: willTrack
        )
        #endif
    }

    func resetSpotMeterToCenter() {
        spotMeterPoint = CGPoint(x: 0.5, y: 0.5)
        #if !targetEnvironment(simulator)
        core.meterExposure(at: CGPoint(x: 0.5, y: 0.5))
        #endif
    }

    func setManualFocus(_ lensPosition: Float) {
        isManualFocus = true
        trackedSubjectRect = nil
        manualFocusPosition = min(max(lensPosition, 0.0), 1.0)
        #if !targetEnvironment(simulator)
        core.setManualFocus(manualFocusPosition)
        #endif
    }

    func resetAutoFocus() {
        isManualFocus = false
        trackedSubjectRect = nil
        #if !targetEnvironment(simulator)
        core.resetAutoFocus()
        #endif
    }

    private var lastFaceMeterTime: CFAbsoluteTime = 0
    private var lastTrackMeterTime: CFAbsoluteTime = 0

    private func handleTrackedSubject(_ rect: CGRect?) {
        if let rect {
            // Smooth micro-jitter while keeping fast tracking response
            if let prev = trackedSubjectRect,
               abs(prev.midX - rect.midX) < 0.004 && abs(prev.midY - rect.midY) < 0.004 &&
               abs(prev.width - rect.width) < 0.006 && abs(prev.height - rect.height) < 0.006 {
                return
            }
            trackedSubjectRect = rect
            if meteringMode == .spot {
                spotMeterPoint = CGPoint(x: rect.midX, y: rect.midY)
                if exposureMode == .auto {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastTrackMeterTime > 0.45 {
                        lastTrackMeterTime = now
                        #if !targetEnvironment(simulator)
                        core.meterExposure(at: Self.sensorPoint(fromViewPoint: CGPoint(x: rect.midX, y: rect.midY), rotationAngle: videoRotationAngle))
                        #endif
                    }
                }
            }
        } else if trackedSubjectRect != nil {
            trackedSubjectRect = nil
        }
    }

    private func handleFaces(_ rects: [CGRect]) {
        if rects.count != detectedFaceRects.count || zip(rects, detectedFaceRects).contains(where: {
            abs($0.midX - $1.midX) > 0.01 || abs($0.midY - $1.midY) > 0.01
        }) {
            detectedFaceRects = rects
        }
        guard meteringMode == .face, exposureMode == .auto, let primary = rects.first else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFaceMeterTime > 0.8 else { return }
        lastFaceMeterTime = now
        core.meterExposure(at: Self.sensorPoint(fromViewPoint: CGPoint(x: primary.midX, y: primary.midY), rotationAngle: videoRotationAngle))
    }

    private static func sensorPoint(fromViewPoint p: CGPoint, rotationAngle: CGFloat) -> CGPoint {
        let deg = Int(rotationAngle.rounded()) % 360
        switch deg {
        case 0:   return p
        case 180: return CGPoint(x: 1.0 - p.x, y: 1.0 - p.y)
        case 270: return CGPoint(x: 1.0 - p.y, y: p.x)
        default:  return CGPoint(x: p.y, y: 1.0 - p.x)
        }
    }

    // MARK: Still capture (instant thumbnail review + non-destructive full-res develop)

    func capturePhoto() {
        guard !isCapturing, let recipe = selectedRecipe else { return }
        shutterFlashActive = true
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            shutterFlashActive = false
        }

        #if targetEnvironment(simulator)
        showToast("Simulated capture (\(recipe.short))")
        #else
        isCapturing = true
        let glow = opticalGlow
        let meterMode = meteringMode
        let aspect = aspectRatio
        let expTitle = exposureMode.title
        let snap = telemetry
        let wbName = whiteBalance.rawValue

        core.capture(
            wantRAW: captureProRAW && proRAWAvailable,
            honorManualExposure: exposureMode != .auto
        ) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.isCapturing = false
                switch result {
                case .success(let payload):
                    self.developAndSave(
                        payload: payload,
                        recipe: recipe,
                        glow: glow,
                        meteringMode: meterMode,
                        aspectRatio: aspect,
                        exposureMode: expTitle,
                        telemetry: snap,
                        wb: wbName
                    )
                case .failure(let err):
                    self.errorMessage = "Capture failed: \(err.localizedDescription)"
                }
            }
        }
        #endif
    }

    private func developAndSave(
        payload: CapturedPhotoPayload,
        recipe: FilmRecipe,
        glow: OpticalGlowMode,
        meteringMode: MeteringMode,
        aspectRatio: AspectRatioOption,
        exposureMode: String,
        telemetry snap: CameraTelemetry,
        wb: String
    ) {
        guard let pipeline else { return }
        isDevelopingLastShot = true

        Task {
            do {
                let timestamp = Int(Date().timeIntervalSince1970)
                let baseName = "FILMIC_\(timestamp)"
                let rawFilename = "\(baseName).\(payload.isRAW ? "dng" : "heic")"

                let capturesDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("FilmicCaptures", isDirectory: true)
                try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)
                let localRawURL = capturesDir.appendingPathComponent(rawFilename)
                try payload.data.write(to: localRawURL, options: .atomic)

                let sidecar = RecipeSidecar(
                    capturedAtISO8601: ISO8601DateFormatter().string(from: Date()),
                    recipeID: recipe.id,
                    opticalGlow: glow,
                    meteringMode: meteringMode,
                    aspectRatio: aspectRatio,
                    exposureMode: exposureMode,
                    aperture: snap.aperture,
                    shutterSeconds: snap.shutterSeconds,
                    iso: snap.iso,
                    whiteBalance: wb,
                    rawFilename: rawFilename
                )
                try JSONEncoder().encode(sidecar).write(to: capturesDir.appendingPathComponent("\(baseName).json"), options: .atomic)

                let saveOrig = self.saveOriginalToPhotos
                let targetRes = self.outputResolution

                // Unlock Lab review immediately once RAW is on disk
                self.lastCapturedRawURL = localRawURL

                if saveOrig {
                    try await PhotoLibrarySaver.saveImageData(payload.data, filename: rawFilename)
                }

                // 1. Fast thumbnail first so you can review immediately
                let (session, opts, thumb) = try await Task.detached(priority: .userInitiated) {
                    let session = try pipeline.prepareSession(from: localRawURL, proxyMaxEdge: 1200)
                    let opts = RenderOptions(
                        opticalGlow: glow,
                        meteringMode: meteringMode,
                        aspectRatio: aspectRatio,
                        manualExposureEV: 0.0,
                        lookIntensity: 1.0,
                        grainSeed: UInt32(timestamp & 0xFFFF),
                        preserveCameraExposure: true
                    )
                    let preview = try pipeline.renderPreview(session: session, recipe: recipe, options: opts, includeBaseline: false)
                    return (session, opts, preview.gradedImage)
                }.value

                self.lastCapturedThumbnail = thumb

                // 2. Full-resolution graded export (cropped cleanly to selected aspect ratio!)
                let gradedData = try await Task.detached(priority: .userInitiated) {
                    try pipeline.exportFullResolution(
                        session: session,
                        recipe: recipe,
                        options: opts,
                        utType: .jpeg,
                        quality: 0.94,
                        maxLongEdge: targetRes.maxLongEdge
                    )
                }.value

                try await PhotoLibrarySaver.saveImageData(gradedData, filename: "\(baseName)_\(recipe.id)_\(glow.rawValue).jpg")

                self.isDevelopingLastShot = false
                let aspectTag = (aspectRatio == .ratio4x3) ? "" : " \(aspectRatio.shortLabel)"
                self.showToast("Saved \(targetRes.label)\(aspectTag) \(recipe.short)\(saveOrig ? " + Orig" : "")")
            } catch {
                self.isDevelopingLastShot = false
                self.errorMessage = "Develop error: \(error.localizedDescription)"
            }
        }
    }

    func showToast(_ text: String) {
        statusToast = text
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            if statusToast == text { statusToast = nil }
        }
    }
}
