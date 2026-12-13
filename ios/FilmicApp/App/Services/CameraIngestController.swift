import CoreGraphics
import FilmicEngine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#endif

struct IngestedPhotoItem: Identifiable {
    let id = UUID()
    let filename: String
    let localRawURL: URL
    let recipeShort: String
    let thumbnail: CGImage?
    let receivedAt: Date
    let renderMs: Double
    let savedToPhotos: Bool
    let errorText: String?
}

/// Coordinates real-time wireless RAW/JPEG streaming from Sony Alpha (and Lumix/Canon/Nikon) cameras
/// over the embedded `LocalFTPServer`, plus USB-C / SD card batch imports, feeding every incoming shot
/// serially through `FilmicPipeline` on Metal and saving straight to Apple Photos.
@MainActor
final class CameraIngestController: ObservableObject {
    private static let supportedExtensions: Set<String> = [
        "arw", "dng", "rw2", "raf", "cr2", "cr3", "nef", "orf", "pef", "srw",
        "jpg", "jpeg", "heic", "heif", "hif", "png", "tif", "tiff"
    ]

    private let ftpServer = LocalFTPServer(port: 2121)
    private var pipeline: FilmicPipeline?

    // Server & status
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var addresses: [LocalFTPServer.InterfaceAddress] = []
    @Published private(set) var statusLine: String = "Stopped"
    @Published private(set) var queueCount: Int = 0
    @Published private(set) var isProcessing: Bool = false
    @Published private(set) var totalDevelopedCount: Int = 0
    @Published private(set) var recentItems: [IngestedPhotoItem] = []
    @Published var isPocketDimmed: Bool = false
    @Published var errorMessage: String?

    // Active develop settings (synced from camera defaults on attach, freely adjustable per shoot)
    @Published private(set) var recipes: [FilmRecipe] = []
    @Published var selectedRecipe: FilmRecipe?
    @Published var opticalGlow: OpticalGlowMode = .subtle
    @Published var meteringMode: MeteringMode = .highlightWeighted
    @Published var aspectRatio: AspectRatioOption = .ratio3x2
    @Published var outputResolution: CaptureOutputResolution = .mp24
    @Published var autoSaveToPhotos: Bool = true
    @Published var saveOriginalRAW: Bool = false

    private var pendingQueue: [(url: URL, filename: String, securityScoped: Bool)] = []
    private var isDrainingQueue = false

    var port: UInt16 { ftpServer.port }

    init() {
        wireFTPServer()
        refreshAddresses()
    }

    func attach(
        pipeline: FilmicPipeline,
        initialRecipe: FilmRecipe?,
        initialGlow: OpticalGlowMode,
        initialMetering: MeteringMode,
        initialAspect: AspectRatioOption,
        initialResolution: CaptureOutputResolution
    ) {
        self.pipeline = pipeline
        self.recipes = pipeline.recipes
        if self.selectedRecipe == nil {
            self.selectedRecipe = initialRecipe ?? pipeline.recipes.first(where: { $0.id == "portra_400" }) ?? pipeline.recipes.first
            self.opticalGlow = initialGlow
            self.meteringMode = initialMetering
            self.aspectRatio = initialAspect
            self.outputResolution = initialResolution
        }
    }

    private func wireFTPServer() {
        ftpServer.onStateChanged = { [weak self] running, err in
            Task { @MainActor in
                guard let self else { return }
                self.isRunning = running
                #if os(iOS)
                UIApplication.shared.isIdleTimerDisabled = running
                #endif
                if let err {
                    self.errorMessage = err
                    self.statusLine = "Error"
                } else if running {
                    self.refreshAddresses()
                    self.statusLine = "Listening on port \(self.port) — ready for Sony FTP"
                } else {
                    self.isPocketDimmed = false
                    self.statusLine = "Stopped"
                }
            }
        }

        ftpServer.onClientActivity = { [weak self] msg in
            Task { @MainActor in
                self?.statusLine = msg
            }
        }

        ftpServer.onFileReceived = { [weak self] tempURL, filename in
            Task { @MainActor in
                self?.enqueueIncomingFile(url: tempURL, filename: filename, securityScoped: false)
            }
        }
    }

    func refreshAddresses() {
        addresses = LocalFTPServer.localIPv4Addresses()
    }

    func toggleServer() {
        if isRunning {
            stopServer()
        } else {
            startServer()
        }
    }

    func startServer() {
        refreshAddresses()
        statusLine = "Starting FTP server…"
        ftpServer.start()
    }

    func stopServer() {
        isPocketDimmed = false
        ftpServer.stop()
    }

    /// Queues one or more files selected from USB-C camera, SD card reader, or iOS Files.
    func enqueueBatchFiles(_ urls: [URL]) {
        for url in urls {
            enqueueIncomingFile(url: url, filename: url.lastPathComponent, securityScoped: true)
        }
    }

    private func enqueueIncomingFile(url: URL, filename: String, securityScoped: Bool) {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            if !securityScoped { try? FileManager.default.removeItem(at: url) }
            statusLine = "Skipped unsupported file \(filename)"
            return
        }
        pendingQueue.append((url, filename, securityScoped))
        queueCount = pendingQueue.count
        drainQueueIfNeeded()
    }

    private func drainQueueIfNeeded() {
        guard !isDrainingQueue else { return }
        isDrainingQueue = true
        isProcessing = true

        Task {
            while !self.pendingQueue.isEmpty {
                let job = self.pendingQueue.removeFirst()
                self.queueCount = self.pendingQueue.count
                await self.processSingleJob(url: job.url, filename: job.filename, securityScoped: job.securityScoped)
            }
            self.isDrainingQueue = false
            self.isProcessing = false
            if self.isRunning {
                self.statusLine = "Ready — \(self.totalDevelopedCount) shot\(self.totalDevelopedCount == 1 ? "" : "s") synced"
            }
        }
    }

    private func processSingleJob(url: URL, filename: String, securityScoped: Bool) async {
        guard let pipeline, let recipe = selectedRecipe else { return }
        let glow = opticalGlow
        let meter = meteringMode
        let aspect = aspectRatio
        let res = outputResolution
        let shouldSavePhotos = autoSaveToPhotos
        let shouldSaveOriginal = saveOriginalRAW

        statusLine = "Developing \(filename) (\(recipe.short))…"
        let t0 = CFAbsoluteTimeGetCurrent()

        do {
            // Persist incoming file into FilmicCaptures so tapping any shot opens the full RAW in Lab!
            let capturesDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("FilmicCaptures", isDirectory: true)
            try FileManager.default.createDirectory(at: capturesDir, withIntermediateDirectories: true)

            let stem = (filename as NSString).deletingPathExtension
            let ext = (filename as NSString).pathExtension.lowercased()
            let stamp = Int(Date().timeIntervalSince1970)
            let destRawURL = capturesDir.appendingPathComponent("SYNC_\(stamp)_\(filename)")

            let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }

            if securityScoped {
                let data = try Data(contentsOf: url)
                try data.write(to: destRawURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: destRawURL)
                try FileManager.default.moveItem(at: url, to: destRawURL)
            }

            if shouldSavePhotos && shouldSaveOriginal {
                let origData = try Data(contentsOf: destRawURL)
                try await PhotoLibrarySaver.saveImageData(origData, filename: filename)
            }

            // External camera RAWs (Sony .ARW, Leica .DNG, etc.) use full Leica MeteringMode normalization.
            let grainSeed = EditViewModel.stableSeed(filename)
            let (gradedJPEG, thumb) = try await Task.detached(priority: .userInitiated) {
                let session = try pipeline.prepareSession(from: destRawURL, proxyMaxEdge: 1200)
                let opts = RenderOptions(
                    opticalGlow: glow,
                    meteringMode: meter,
                    aspectRatio: aspect,
                    manualExposureEV: 0.0,
                    lookIntensity: 1.0,
                    grainSeed: grainSeed,
                    preserveCameraExposure: false
                )
                let preview = try pipeline.renderPreview(session: session, recipe: recipe, options: opts, includeBaseline: false)
                let jpeg = try pipeline.exportFullResolution(
                    session: session,
                    recipe: recipe,
                    options: opts,
                    utType: .jpeg,
                    quality: 0.94,
                    maxLongEdge: res.maxLongEdge
                )
                return (jpeg, preview.gradedImage)
            }.value

            if shouldSavePhotos {
                let outName = "\(stem)_\(recipe.id)_\(glow.rawValue).jpg"
                try await PhotoLibrarySaver.saveImageData(gradedJPEG, filename: outName)
            }

            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let item = IngestedPhotoItem(
                filename: filename,
                localRawURL: destRawURL,
                recipeShort: recipe.short,
                thumbnail: thumb,
                receivedAt: Date(),
                renderMs: ms,
                savedToPhotos: shouldSavePhotos,
                errorText: nil
            )
            recentItems.insert(item, at: 0)
            if recentItems.count > 24 { recentItems.removeLast() }
            totalDevelopedCount += 1
            statusLine = "Saved \(filename) → \(recipe.short) (\(Int(ms)) ms)"
        } catch {
            let item = IngestedPhotoItem(
                filename: filename,
                localRawURL: url,
                recipeShort: recipe.short,
                thumbnail: nil,
                receivedAt: Date(),
                renderMs: 0,
                savedToPhotos: false,
                errorText: error.localizedDescription
            )
            recentItems.insert(item, at: 0)
            statusLine = "Failed \(filename): \(error.localizedDescription)"
        }
    }
}
