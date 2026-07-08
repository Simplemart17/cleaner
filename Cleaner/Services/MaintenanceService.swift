#if os(macOS)
import Foundation

struct MaintenanceTask: Identifiable {
    let id: String
    let title: String
    let detail: String
    let icon: String
    let needsAdmin: Bool
    /// Shell command; admin tasks run through AdminShell (one password prompt).
    let command: String
    /// True once run this session, with the outcome message.
    var lastResult: String?
    var running = false
}

/// One-click macOS maintenance chores that fix the sluggishness storage
/// cleaning can't: stale DNS, wrong "Open With" entries, a confused Spotlight
/// index, and skipped periodic upkeep scripts.
@MainActor
@Observable
final class MaintenanceService {
    var tasks: [MaintenanceTask] = [
        MaintenanceTask(
            id: "dns",
            title: "Flush DNS cache",
            detail: "Clears cached name lookups — fixes sites that won't load or resolve to the wrong address.",
            icon: "network",
            needsAdmin: true,
            command: "dscacheutil -flushcache; killall -HUP mDNSResponder"
        ),
        MaintenanceTask(
            id: "launchservices",
            title: "Rebuild Launch Services",
            detail: "Removes duplicate and wrong entries from the \"Open With\" menu.",
            icon: "app.badge.checkmark",
            needsAdmin: false,
            command: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain system -domain user"
        ),
        MaintenanceTask(
            id: "spotlight",
            title: "Reindex Spotlight",
            detail: "Rebuilds the search index — fixes missing search results and a runaway mdworker pegging the CPU.",
            icon: "magnifyingglass",
            needsAdmin: true,
            command: "mdutil -E / >/dev/null"
        ),
        MaintenanceTask(
            id: "periodic",
            title: "Run maintenance scripts",
            detail: "Runs the daily/weekly/monthly upkeep macOS skips when the Mac sleeps overnight (log rotation, cleanup).",
            icon: "calendar.badge.clock",
            needsAdmin: true,
            command: "periodic daily weekly monthly"
        ),
        MaintenanceTask(
            id: "relaunch",
            title: "Restart Finder & Dock",
            detail: "Relaunches the Finder and Dock — clears UI glitches and reclaims their leaked memory.",
            icon: "menubar.dock.rectangle",
            needsAdmin: false,
            command: "killall Finder; killall Dock"
        ),
    ]

    func run(_ task: MaintenanceTask) async {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }), !tasks[index].running
        else { return }
        tasks[index].running = true
        tasks[index].lastResult = nil
        let needsAdmin = task.needsAdmin
        let command = task.command

        let ok = await Task.detached(priority: .userInitiated) {
            needsAdmin ? AdminShell.run(command) : Self.runUser(command)
        }.value

        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index].running = false
        tasks[index].lastResult = ok
            ? "Done."
            : (needsAdmin ? "Cancelled or failed (needs your password)." : "Failed.")
    }

    nonisolated private static func runUser(_ command: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
#endif
