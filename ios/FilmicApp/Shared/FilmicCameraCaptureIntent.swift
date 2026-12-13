import AppIntents
import Foundation

#if os(iOS)
@available(iOS 18.0, *)
struct FilmicCaptureAppContext: Codable, Sendable {
    var defaultRecipeID: String = "portra_400"
}

/// System camera capture intent shared across `FilmicApp`, `FilmicControlWidget`, and
/// `FilmicCaptureExtension` so iOS registers Filmic under Settings -> Camera -> Camera Control,
/// Lock Screen quick-launch controls, and Control Center.
@available(iOS 18.0, *)
struct FilmicCameraCaptureIntent: CameraCaptureIntent {
    typealias AppContext = FilmicCaptureAppContext

    static let title: LocalizedStringResource = "Open Filmic Camera"
    static let description = IntentDescription("Launch Filmic directly into its live physical film camera.")

    @MainActor
    func perform() async throws -> some IntentResult {
        return .result()
    }
}
#endif
