import FilmicEngine
import SwiftUI
#if os(iOS)
import LockedCameraCapture
#endif

enum FilmicModeTab: String {
    case capture
    case edit
}

/// Root shell. No bottom tab bar: Capture opens the Lab from its shutter row, and the Lab has a camera
/// button to return, which gives the viewfinder and edit preview the full screen height.
struct RootTabView: View {
    @StateObject private var host = FilmicEngineHost()
    #if os(iOS)
    @StateObject private var camera = ProCameraController()
    @StateObject private var ingest = CameraIngestController()
    #endif
    @StateObject private var editVM = EditViewModel()
    @State private var showCameraSync = false

    #if os(iOS) && !targetEnvironment(simulator)
    @State private var selectedTab: FilmicModeTab = UserDefaults.standard.string(forKey: "FilmicInitialTab") == "edit" ? .edit : .capture
    #else
    @State private var selectedTab: FilmicModeTab = UserDefaults.standard.string(forKey: "FilmicInitialTab") == "capture" ? .capture : .edit
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            switch selectedTab {
            case .capture:
                CaptureView(
                    camera: camera,
                    isSyncRunning: ingest.isRunning,
                    onOpenLastShot: { rawURL in
                        if let rec = camera.selectedRecipe { editVM.selectedRecipe = rec }
                        editVM.opticalGlow = camera.opticalGlow
                        editVM.meteringMode = camera.meteringMode
                        editVM.aspectRatio = camera.aspectRatio
                        editVM.loadFromFileURL(rawURL, securityScoped: false)
                        selectedTab = .edit
                    },
                    onOpenLab: { selectedTab = .edit },
                    onOpenCameraSync: { showCameraSync = true }
                )
                .transition(.opacity)
            case .edit:
                EditDarkroomView(
                    vm: editVM,
                    isSyncRunning: ingest.isRunning,
                    onOpenCamera: { selectedTab = .capture },
                    onOpenCameraSync: { showCameraSync = true }
                )
                .transition(.opacity)
            }
            #else
            EditDarkroomView(vm: editVM, onOpenCamera: nil)
            #endif
        }
        .animation(.easeInOut(duration: 0.18), value: selectedTab)
        .preferredColorScheme(.dark)
        #if os(iOS)
        .onContinueUserActivity(NSUserActivityTypeLockedCameraCapture) { _ in
            showCameraSync = false
            selectedTab = .capture
        }
        .sheet(isPresented: $showCameraSync) {
            CameraIngestView(ingest: ingest) { rawURL, recipe, glow, meter, aspect in
                if let recipe { editVM.selectedRecipe = recipe }
                editVM.opticalGlow = glow
                editVM.meteringMode = meter
                editVM.aspectRatio = aspect
                editVM.loadFromFileURL(rawURL, securityScoped: false)
                selectedTab = .edit
            }
        }
        #endif
        .task {
            await host.loadIfNeeded()
            if let pipeline = host.pipeline {
                editVM.attach(pipeline: pipeline)
                #if os(iOS)
                camera.attach(pipeline: pipeline)
                ingest.attach(
                    pipeline: pipeline,
                    initialRecipe: camera.selectedRecipe,
                    initialGlow: camera.opticalGlow,
                    initialMetering: camera.meteringMode,
                    initialAspect: camera.aspectRatio,
                    initialResolution: camera.outputResolution
                )
                if #available(iOS 18.0, *) {
                    Task { await processLockedCameraCaptures(pipeline: pipeline) }
                }
                #endif
            } else if let err = host.loadError {
                editVM.errorMessage = err
            }
        }
    }

    #if os(iOS)
    @available(iOS 18.0, *)
    private func processLockedCameraCaptures(pipeline: FilmicPipeline) async {
        for await update in LockedCameraCaptureManager.shared.sessionContentUpdates {
            let dirs: [URL]
            switch update {
            case .initial(let urls): dirs = urls
            case .added(let url): dirs = [url]
            case .removed: dirs = []
            }
            for dir in dirs {
                await importLockedSessionDirectory(dir, pipeline: pipeline)
            }
        }
    }

    @available(iOS 18.0, *)
    private func importLockedSessionDirectory(_ dir: URL, pipeline: FilmicPipeline) async {
        struct LockedSidecar: Decodable {
            let recipeID: String
            let opticalGlow: OpticalGlowMode
        }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil), !items.isEmpty else {
            try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: dir)
            return
        }
        guard let fallbackRecipe = camera.selectedRecipe ?? pipeline.recipes.first else { return }
        let fallbackGlow = camera.opticalGlow
        let meter = camera.meteringMode
        let aspect = camera.aspectRatio
        let res = camera.outputResolution
        let capturesDir = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FilmicCaptures", isDirectory: true)
        try? fm.createDirectory(at: capturesDir, withIntermediateDirectories: true)

        var importedCount = 0
        for fileURL in items {
            let ext = fileURL.pathExtension.lowercased()
            guard ["dng", "heic", "jpg", "jpeg"].contains(ext) else { continue }

            // Honor the exact Film Stock & Optical Glow selected on the Lock Screen if sidecar exists
            let sidecarURL = fileURL.deletingPathExtension().appendingPathExtension("json")
            var chosenRecipe = fallbackRecipe
            var chosenGlow = fallbackGlow
            if let sData = try? Data(contentsOf: sidecarURL),
               let sidecar = try? JSONDecoder().decode(LockedSidecar.self, from: sData) {
                if let match = pipeline.recipes.first(where: { $0.id == sidecar.recipeID }) {
                    chosenRecipe = match
                }
                chosenGlow = sidecar.opticalGlow
            }

            let dest = capturesDir.appendingPathComponent(fileURL.lastPathComponent)
            try? fm.removeItem(at: dest)
            do {
                try fm.copyItem(at: fileURL, to: dest)
                let recipe = chosenRecipe
                let glow = chosenGlow
                let gradedData = try await Task.detached(priority: .userInitiated) {
                    let session = try pipeline.prepareSession(from: dest, proxyMaxEdge: 1200)
                    let opts = RenderOptions(
                        opticalGlow: glow,
                        meteringMode: meter,
                        aspectRatio: aspect,
                        preserveCameraExposure: true
                    )
                    return try pipeline.exportFullResolution(
                        session: session,
                        recipe: recipe,
                        options: opts,
                        utType: .jpeg,
                        quality: 0.94,
                        maxLongEdge: res.maxLongEdge
                    )
                }.value
                let outName = dest.deletingPathExtension().lastPathComponent + "_\(recipe.id).jpg"
                try await PhotoLibrarySaver.saveImageData(gradedData, filename: outName)
                importedCount += 1
            } catch {}
        }
        try? await LockedCameraCaptureManager.shared.invalidateSessionContent(at: dir)
        if importedCount > 0 {
            camera.showToast("Developed \(importedCount) Lock Screen shot\(importedCount == 1 ? "" : "s")")
        }
    }
    #endif
}
