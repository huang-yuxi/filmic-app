import FilmicEngine
import Foundation

/// Builds the single shared `FilmicPipeline` off the main thread.
///
/// The Metal Toolchain isn't installed, so shaders compile from source at runtime. Previously Capture and
/// Edit each built their own pipeline synchronously on the main thread (two compiles, ~3 s of black screen
/// at launch). Now there's one compile, in the background, shared by both modes.
@MainActor
final class FilmicEngineHost: ObservableObject {
    @Published private(set) var pipeline: FilmicPipeline?
    @Published private(set) var loadError: String?
    private var loadTask: Task<Void, Never>?

    func loadIfNeeded() async {
        if pipeline != nil { return }
        if let loadTask {
            await loadTask.value
            return
        }
        let task = Task {
            guard let resources = Self.locateResourcesDirectory() else {
                loadError = "Could not locate bundled recipes.json and LUTs."
                return
            }
            do {
                let built = try await Task.detached(priority: .userInitiated) {
                    try FilmicPipeline(resourcesDirectory: resources)
                }.value
                pipeline = built
            } catch {
                loadError = "Metal engine failed to start: \(error.localizedDescription)"
            }
        }
        loadTask = task
        await task.value
    }

    nonisolated static func locateResourcesDirectory() -> URL? {
        if let resURL = Bundle.main.resourceURL {
            if FileManager.default.fileExists(atPath: resURL.appendingPathComponent("recipes.json").path) {
                return resURL
            }
            let nested = resURL.appendingPathComponent("Resources", isDirectory: true)
            if FileManager.default.fileExists(atPath: nested.appendingPathComponent("recipes.json").path) {
                return nested
            }
        }
        let devPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("ios/FilmicApp/Resources", isDirectory: true)
        if FileManager.default.fileExists(atPath: devPath.appendingPathComponent("recipes.json").path) {
            return devPath
        }
        return nil
    }
}
