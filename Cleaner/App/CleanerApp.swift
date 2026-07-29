import SwiftUI

@main
struct CleanerApp: App {
    @State private var photoScanner = PhotoScanner()
    @State private var fileScanner = FileScanner()
    @State private var storageCategory = StorageCategoryScanner()
    @State private var selfCheck = SelfCheck()
    @State private var schedule = ScheduleService()
    @State private var videoCompressor = VideoCompressor()
#if os(macOS)
    @State private var cacheScanner = CacheScanner()
    @State private var launchItems = LaunchItemsScanner()
    @State private var diskMap = DiskMapScanner()
    @State private var systemData = SystemDataScanner()
    @State private var uninstaller = AppUninstaller()
    @State private var maintenance = MaintenanceService()
    @State private var menuBarStats = MenuBarStats()
    // Not @AppStorage — see AppSettings for why that spins the scene graph.
    @State private var settings = AppSettings.shared
#endif

#if os(macOS)
    @SceneBuilder
    var body: some Scene {
        WindowGroup(id: "main") {
            rootView.frame(minWidth: 900, minHeight: 620)
        }
        .windowResizability(.contentMinSize)

        MenuBarExtra(isInserted: Binding(
            get: { settings.menuBarEnabled },
            set: { settings.menuBarEnabled = $0 }
        )) {
            MenuBarContent(stats: menuBarStats)
        } label: {
            // No .task here: MenuBarStats drives its own refresh. Mutating
            // the stats from a task owned by this label restarts the task on
            // every update and spins the scene graph forever.
            MenuBarLabel(stats: menuBarStats)
        }
        .menuBarExtraStyle(.window)
    }
#else
    var body: some Scene {
        WindowGroup(id: "main") {
            rootView
        }
    }
#endif

    private var rootView: some View {
        ContentView()
            .environment(photoScanner)
            .environment(fileScanner)
            .environment(storageCategory)
            .environment(selfCheck)
            .environment(schedule)
            .environment(videoCompressor)
#if os(macOS)
            .environment(cacheScanner)
            .environment(launchItems)
            .environment(diskMap)
            .environment(systemData)
            .environment(uninstaller)
            .environment(maintenance)
#endif
            .tint(Theme.accent)
            .task {
                // Ask for notification permission without blocking: the
                // system dialog stays up until the user answers it, and
                // awaiting here would stall storage sampling and scheduled
                // scans indefinitely.
                Task { await schedule.requestNotificationAuthorization() }
                // Sample storage and check for trouble on launch, then keep
                // both current while the app stays open.
                while !Task.isCancelled {
                    StorageTrend.shared.recordIfDue()
                    await schedule.checkLowStorage()
                    await runScheduledScanIfDue()
                    try? await Task.sleep(for: .seconds(1800))
                }
            }
    }

    /// Runs the scheduled maintenance pass when due. Always scans; only
    /// cleans when the user explicitly opted in.
    private func runScheduledScanIfDue() async {
#if os(macOS)
        guard schedule.isDue else { return }
        await cacheScanner.scan()
        await systemData.scan()

        // Strictly regenerable content only. Nothing irreplaceable (device
        // backups, Xcode archives) may be removed with no one watching.
        let safeCaches = cacheScanner.entries.filter { $0.autoCleanSafe }
        let safeSystem = systemData.entries.filter {
            $0.cleanable && ($0.category == "App container caches" || $0.category == "App Support caches")
        }
        let reclaimable = safeCaches.map(\.bytes).reduce(0, +) + safeSystem.map(\.bytes).reduce(0, +)

        if schedule.autoClean, reclaimable > 0 {
            var freed: Int64 = 0
            if let f = await cacheScanner.clean(safeCaches) { freed += f }
            if let f = await systemData.clean(safeSystem) { freed += f }
            CleanupLedger.shared.record(freed: freed)
            schedule.recordRun(summary: "Cleaned \(Format.bytes(freed)) automatically.")
            if freed > 0 {
                await schedule.notify(
                    title: "Cleaner freed \(Format.bytes(freed))",
                    body: "Automatic cleanup removed rebuildable caches and system junk."
                )
            }
        } else {
            schedule.recordRun(summary: reclaimable > 0
                ? "Found \(Format.bytes(reclaimable)) of safe junk."
                : "Nothing to clean.")
            if reclaimable > 500_000_000 {
                await schedule.notify(
                    title: "\(Format.bytes(reclaimable)) can be reclaimed",
                    body: "Open Cleaner and run Smart Scan to free it."
                )
            }
        }
#endif
    }
}
