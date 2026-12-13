import CoreGraphics
import FilmicEngine
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class EditViewModel: ObservableObject {
    @Published private(set) var recipes: [FilmRecipe] = []
    @Published var selectedCategory: String = "All"
    @Published var selectedRecipe: FilmRecipe? {
        didSet {
            if oldValue?.id != selectedRecipe?.id {
                schedulePreviewRender()
            }
        }
    }
    @Published var opticalGlow: OpticalGlowMode = .subtle {
        didSet {
            if oldValue != opticalGlow {
                schedulePreviewRender()
            }
        }
    }
    @Published var meteringMode: MeteringMode = .multi {
        didSet {
            if oldValue != meteringMode {
                schedulePreviewRender()
            }
        }
    }
    @Published var aspectRatio: AspectRatioOption = .ratio4x3 {
        didSet {
            if oldValue != aspectRatio {
                schedulePreviewRender()
            }
        }
    }
    @Published var manualExposureEV: Float = 0.0 {
        didSet {
            if abs(oldValue - manualExposureEV) > 0.005 {
                schedulePreviewRender()
            }
        }
    }

    @Published var selectedPhotosItem: PhotosPickerItem? {
        didSet {
            if let item = selectedPhotosItem {
                loadFromPhotosPicker(item)
            }
        }
    }

    @Published private(set) var baselineImage: CGImage?
    @Published private(set) var gradedImage: CGImage?
    @Published private(set) var metering: MeteringStats?
    @Published private(set) var renderTimeMs: Double = 0
    @Published private(set) var photoDisplayName: String = ""
    @Published private(set) var photoResolutionLabel: String = ""
    @Published private(set) var isRAWPhoto: Bool = false

    @Published private(set) var isLoadingPhoto: Bool = false
    @Published private(set) var isRendering: Bool = false
    @Published private(set) var isExporting: Bool = false
    @Published private(set) var exportProgress: Double = 0.0
    @Published var toastMessage: String?
    @Published var errorMessage: String?

    private var pipeline: FilmicPipeline?
    private var currentSession: PhotoSession?
    private var preserveCameraExposureForCurrentPhoto: Bool = false

    var categories: [String] {
        var seen = Set<String>()
        var result = ["All"]
        for r in recipes {
            if seen.insert(r.category).inserted {
                result.append(r.category)
            }
        }
        return result
    }

    var filteredRecipes: [FilmRecipe] {
        if selectedCategory == "All" {
            return recipes
        }
        return recipes.filter { $0.category == selectedCategory }
    }

    /// Called once the shared engine finishes building (off the main thread) at launch.
    func attach(pipeline: FilmicPipeline) {
        guard self.pipeline == nil else { return }
        self.pipeline = pipeline
        self.recipes = pipeline.recipes

        let savedRecipeID = UserDefaults.standard.string(forKey: "FilmicDefaultRecipeID") ?? "portra_400"
        if selectedRecipe == nil {
            self.selectedRecipe = pipeline.recipes.first(where: { $0.id == savedRecipeID })
                ?? pipeline.recipes.first(where: { $0.id == "portra_400" })
                ?? pipeline.recipes.first
        }
        if let savedGlowRaw = UserDefaults.standard.string(forKey: "FilmicDefaultOpticalGlow"),
           let savedGlow = OpticalGlowMode(rawValue: savedGlowRaw) {
            self.opticalGlow = savedGlow
        }
        if let savedMeterRaw = UserDefaults.standard.string(forKey: "FilmicDefaultMeteringMode"),
           let savedMeter = MeteringMode(rawValue: savedMeterRaw) {
            self.meteringMode = savedMeter
        }
        if let savedAspectRaw = UserDefaults.standard.string(forKey: "FilmicDefaultAspectRatio"),
           let savedAspect = AspectRatioOption(rawValue: savedAspectRaw) {
            self.aspectRatio = savedAspect
        }

        // Auto-load the user's most recent captured shot if available; never show the synthetic cartoon test image on real iPhone.
        if currentSession == nil, !isLoadingPhoto {
            if let latestCapture = Self.findMostRecentCapturedPhoto() {
                loadFromFileURL(latestCapture, securityScoped: false)
            } else {
                #if targetEnvironment(simulator)
                if let resources = FilmicEngineHost.locateResourcesDirectory() {
                    let sampleURL = resources.appendingPathComponent("SamplePhoto/sample_scene.jpg")
                    if FileManager.default.fileExists(atPath: sampleURL.path) {
                        loadFromFileURL(sampleURL, securityScoped: false)
                    }
                }
                #endif
            }
        }
    }

    private static func findMostRecentCapturedPhoto() -> URL? {
        let capturesDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FilmicCaptures", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: capturesDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        let photoExts: Set<String> = ["dng", "heic", "jpg", "jpeg"]
        return items
            .filter { photoExts.contains($0.pathExtension.lowercased()) }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }
            .first
    }

    // MARK: - Importing Photos (Apple Photos & Files)

    func loadFromPhotosPicker(_ item: PhotosPickerItem) {
        guard let pipeline else { return }
        isLoadingPhoto = true
        errorMessage = nil

        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    await MainActor.run {
                        self.isLoadingPhoto = false
                        self.errorMessage = "Could not load selected photo data."
                    }
                    return
                }
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let hint = "photo.\(ext)"
                let session = try await Task.detached(priority: .userInitiated) {
                    try pipeline.prepareSession(from: data, filenameHint: hint, proxyMaxEdge: 1800)
                }.value

                await MainActor.run {
                    self.preserveCameraExposureForCurrentPhoto = false
                    self.applyLoadedSession(session)
                }
            } catch {
                await MainActor.run {
                    self.isLoadingPhoto = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func loadFromFileURL(_ url: URL, securityScoped: Bool = true) {
        guard let pipeline else { return }
        isLoadingPhoto = true
        errorMessage = nil

        Task {
            do {
                let session: PhotoSession = try await Task.detached(priority: .userInitiated) {
                    let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                    }
                    return try pipeline.prepareSession(from: url, proxyMaxEdge: 1800)
                }.value

                let isFilmicCapture = url.path.contains("/FilmicCaptures/")
                await MainActor.run {
                    self.preserveCameraExposureForCurrentPhoto = isFilmicCapture
                    self.applyLoadedSession(session)
                }
            } catch {
                await MainActor.run {
                    self.isLoadingPhoto = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func applyLoadedSession(_ session: PhotoSession) {
        self.currentSession = session
        self.photoDisplayName = session.source.displayName
        self.isRAWPhoto = session.source.isRAW
        let mp = (session.source.fullSize.width * session.source.fullSize.height) / 1_000_000.0
        self.photoResolutionLabel = String(format: "%.1fMP %@", mp, session.source.isRAW ? "RAW" : "IMG")
        self.manualExposureEV = 0.0
        self.isLoadingPhoto = false
        schedulePreviewRender()
    }

    // MARK: - Real-Time Metal Proxy Rendering

    private var renderInFlight = false
    private var renderPending = false

    /// Coalesces render requests: while one GPU render is running, further requests (e.g. from a slider drag)
    /// collapse into a single follow-up render with the latest settings instead of queueing up.
    func schedulePreviewRender() {
        guard pipeline != nil, currentSession != nil, selectedRecipe != nil else { return }
        if renderInFlight {
            renderPending = true
            return
        }
        startPreviewRender()
    }

    private func startPreviewRender() {
        guard let pipeline, let session = currentSession, let recipe = selectedRecipe else { return }
        renderInFlight = true
        renderPending = false
        isRendering = true

        let options = RenderOptions(
            opticalGlow: opticalGlow,
            meteringMode: meteringMode,
            aspectRatio: aspectRatio,
            manualExposureEV: manualExposureEV,
            lookIntensity: 1.0,
            grainSeed: Self.stableSeed(session.source.displayName),
            preserveCameraExposure: preserveCameraExposureForCurrentPhoto
        )

        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try pipeline.renderPreview(session: session, recipe: recipe, options: options)
                }.value
                // Drop stale results if a different photo was loaded meanwhile.
                if self.currentSession === session {
                    self.baselineImage = result.baselineImage
                    self.gradedImage = result.gradedImage
                    self.metering = result.metering
                    self.renderTimeMs = result.renderTimeMs
                }
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.renderInFlight = false
            if self.renderPending {
                self.startPreviewRender()
            } else {
                self.isRendering = false
            }
        }
    }

    /// Deterministic per-photo grain seed (Swift's `hashValue` is randomized per launch).
    static func stableSeed(_ name: String) -> UInt32 {
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return h
    }

    // MARK: - Non-Destructive Full-Resolution Tiled Export to Apple Photos

    func exportToPhotos() {
        guard let pipeline, let session = currentSession, let recipe = selectedRecipe, !isExporting else { return }
        isExporting = true
        exportProgress = 0.0
        errorMessage = nil

        let options = RenderOptions(
            opticalGlow: opticalGlow,
            meteringMode: meteringMode,
            aspectRatio: aspectRatio,
            manualExposureEV: manualExposureEV,
            lookIntensity: 1.0,
            grainSeed: Self.stableSeed(session.source.displayName),
            preserveCameraExposure: preserveCameraExposureForCurrentPhoto
        )

        Task {
            do {
                let jpegData = try await Task.detached(priority: .userInitiated) {
                    try pipeline.exportFullResolution(
                        session: session,
                        recipe: recipe,
                        options: options,
                        utType: .jpeg,
                        quality: 0.94,
                        progress: { frac in
                            Task { @MainActor in
                                self.exportProgress = frac
                            }
                        }
                    )
                }.value

                let stem = (session.source.displayName as NSString).deletingPathExtension
                let outName = "\(stem)_\(recipe.id)_\(opticalGlow.rawValue).jpg"
                try await PhotoLibrarySaver.saveImageData(jpegData, filename: outName)

                await MainActor.run {
                    self.isExporting = false
                    self.exportProgress = 1.0
                    self.showToast("Saved \(recipe.short) to Apple Photos")
                }
            } catch {
                await MainActor.run {
                    self.isExporting = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task {
            try? await Task.sleep(for: .seconds(2.6))
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }
}
