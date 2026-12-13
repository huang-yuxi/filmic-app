import AppIntents
import SwiftUI
import WidgetKit

@main
struct FilmicControlWidgetBundle: WidgetBundle {
    var body: some Widget {
        FilmicCameraControlWidget()
    }
}

struct FilmicCameraControlWidget: ControlWidget {
    static let kind = "com.huangyuxi.filmic.darkroom.camera-control"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: FilmicCameraCaptureIntent()) {
                Label("Filmic", systemImage: "camera.aperture")
            }
        }
        .displayName("Filmic Camera")
        .description("Launch Filmic directly from Camera Control, Lock Screen, or Control Center.")
    }
}
