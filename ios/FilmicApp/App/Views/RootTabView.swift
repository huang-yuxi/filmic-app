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
    #endif
    @StateObject private var editVM = EditViewModel()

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
                    onOpenLastShot: { rawURL in
                        if let rec = camera.selectedRecipe { editVM.selectedRecipe = rec }
                        editVM.opticalGlow = camera.opticalGlow
                        editVM.meteringMode = camera.meteringMode
                        editVM.aspectRatio = camera.aspectRatio
                        editVM.loadFromFileURL(rawURL, securityScoped: false)
                        selectedTab = .edit
                    },
                    onOpenLab: { selectedTab = .edit }
                )
                .transition(.opacity)
            case .edit:
                EditDarkroomView(vm: editVM, onOpenCamera: { selectedTab = .capture })
                    .transition(.opacity)
            }
            #else
            EditDarkroomView(vm: editVM, onOpenCamera: nil)
            #endif
        }
        .animation(.easeInOut(duration: 0.18), value: selectedTab)
        .preferredColorScheme(.dark)
        .task {
            await host.loadIfNeeded()
            if let pipeline = host.pipeline {
                editVM.attach(pipeline: pipeline)
                #if os(iOS)
                camera.attach(pipeline: pipeline)
                #endif
            } else if let err = host.loadError {
                editVM.errorMessage = err
            }
        }
    }
}
