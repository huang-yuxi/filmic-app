import SwiftUI

@main
struct FilmicApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
                #if os(macOS)
                .frame(minWidth: 920, minHeight: 680)
                #endif
        }
    }
}
