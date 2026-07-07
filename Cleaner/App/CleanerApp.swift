import SwiftUI

@main
struct CleanerApp: App {
    @State private var photoScanner = PhotoScanner()
    @State private var fileScanner = FileScanner()
#if os(macOS)
    @State private var cacheScanner = CacheScanner()
    @State private var launchItems = LaunchItemsScanner()
#endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(photoScanner)
                .environment(fileScanner)
#if os(macOS)
                .environment(cacheScanner)
                .environment(launchItems)
                .frame(minWidth: 900, minHeight: 620)
#endif
                .tint(Theme.accent)
        }
#if os(macOS)
        .windowResizability(.contentMinSize)
#endif
    }
}
