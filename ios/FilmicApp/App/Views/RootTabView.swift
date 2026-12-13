import SwiftUI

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
                #endif
            } else if let err = host.loadError {
                editVM.errorMessage = err
            }
        }
    }
}
