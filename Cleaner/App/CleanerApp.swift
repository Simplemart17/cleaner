import SwiftUI

@main
struct CleanerApp: App {
    @State private var photoScanner = PhotoScanner()
    @State private var fileScanner = FileScanner()
#if os(macOS)
    @State private var cacheScanner = CacheScanner()
    @State private var launchItems = LaunchItemsScanner()
    @State private var diskMap = DiskMapScanner()
    @State private var systemData = SystemDataScanner()
    @State private var uninstaller = AppUninstaller()
#endif

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(photoScanner)
                .environment(fileScanner)
#if os(macOS)
                .environment(cacheScanner)
                .environment(launchItems)
                .environment(diskMap)
                .environment(systemData)
                .environment(uninstaller)
                .frame(minWidth: 900, minHeight: 620)
#endif
                .tint(Theme.accent)
        }
#if os(macOS)
        .windowResizability(.contentMinSize)
#endif
    }
}
