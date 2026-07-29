#if os(macOS)
import Foundation

struct MaintenanceTask: Identifiable {
    enum Outcome: Equatable {
        case success(String)
        case failure(String)
    }

    let id: String
    let title: String
    let detail: String
    let icon: String
    let needsAdmin: Bool
    /// Shell command; admin tasks run through AdminShell (one password prompt).
    let command: String
    /// Absolute paths that must exist for this task to work. Checked up
    /// front so a tool Apple removed shows as unavailable instead of
    /// failing with a confusing error.
    let requires: [String]
    /// Roughly how long it runs, shown so long jobs don't look stuck.
    let expectation: String?
    /// Seconds before the task is considered hung (nil = admin prompt, waits).
    let timeout: TimeInterval?

    var unavailableReason: String?
    var outcome: Outcome?
    var running = false

    var isAvailable: Bool { unavailableReason == nil }
}

/// One-click macOS maintenance chores that fix the sluggishness storage
/// cleaning can't: stale DNS, wrong "Open With" entries, a confused Spotlight
/// index, and corrupted font/icon caches.
@MainActor
@Observable
final class MaintenanceService {
    var tasks: [MaintenanceTask] = []

    private static let lsregister =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    init() {
        tasks = Self.allTasks().map { task in
            var task = task
            if let missing = task.requires.first(where: {
                !FileManager.default.isExecutableFile(atPath: $0)
                    && !FileManager.default.fileExists(atPath: $0)
            }) {
                task.unavailableReason =
                    "Not available on macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion) — \((missing as NSString).lastPathComponent) was removed by Apple."
            }
            return task
        }
    }

    private static func allTasks() -> [MaintenanceTask] {
        [
            MaintenanceTask(
                id: "dns",
                title: "Flush DNS cache",
                detail: "Clears cached name lookups — fixes sites that won't load or resolve to the wrong address.",
                icon: "network",
                needsAdmin: true,
                command: "dscacheutil -flushcache; killall -HUP mDNSResponder",
                requires: ["/usr/bin/dscacheutil", "/usr/bin/killall"],
                expectation: nil,
                timeout: nil
            ),
            MaintenanceTask(
                id: "launchservices",
                title: "Rebuild Launch Services",
                detail: "Removes duplicate and wrong entries from the \"Open With\" menu.",
                icon: "app.badge.checkmark",
                needsAdmin: false,
                // Output is discarded at the source as well as drained by
                // Shell — this tool is extremely verbose.
                command: "\(quotedLSRegister) -kill -r -domain local -domain system -domain user >/dev/null 2>&1",
                requires: [lsregister],
                expectation: "Takes up to a minute",
                timeout: 300
            ),
            MaintenanceTask(
                id: "spotlight",
                title: "Reindex Spotlight",
                detail: "Rebuilds the search index — fixes missing search results and a runaway mdworker pegging the CPU.",
                icon: "magnifyingglass",
                needsAdmin: true,
                command: "mdutil -E / >/dev/null",
                requires: ["/usr/bin/mdutil"],
                expectation: "Reindexing continues in the background for a while",
                timeout: nil
            ),
            MaintenanceTask(
                id: "fontcache",
                title: "Rebuild font caches",
                detail: "Clears corrupted font caches behind garbled text and apps that hang on launch.",
                icon: "textformat",
                needsAdmin: true,
                command: "atsutil databases -remove; atsutil server -shutdown; atsutil server -ping",
                requires: ["/usr/bin/atsutil"],
                expectation: nil,
                timeout: nil
            ),
            MaintenanceTask(
                id: "iconcache",
                title: "Rebuild icon cache",
                detail: "Fixes generic or wrong app icons in Finder and the Dock.",
                icon: "photo.on.rectangle",
                needsAdmin: true,
                command: "rm -rf /Library/Caches/com.apple.iconservices.store; killall Dock",
                requires: ["/usr/bin/killall"],
                expectation: nil,
                timeout: nil
            ),
            MaintenanceTask(
                id: "verifydisk",
                title: "Verify startup disk",
                detail: "Read-only First Aid check of the boot volume — reports problems, changes nothing.",
                icon: "stethoscope",
                needsAdmin: false,
                command: "diskutil verifyVolume /",
                requires: ["/usr/sbin/diskutil"],
                expectation: "Can take several minutes",
                timeout: 900
            ),
            MaintenanceTask(
                id: "relaunch",
                title: "Restart Finder & Dock",
                detail: "Relaunches the Finder and Dock — clears UI glitches and reclaims their leaked memory.",
                icon: "menubar.dock.rectangle",
                needsAdmin: false,
                command: "killall Finder; killall Dock",
                requires: ["/usr/bin/killall"],
                expectation: nil,
                timeout: 30
            ),
        ]
    }

    private static var quotedLSRegister: String { "'\(lsregister)'" }

    func run(_ task: MaintenanceTask) async {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }),
              tasks[index].isAvailable, !tasks[index].running else { return }
        tasks[index].running = true
        tasks[index].outcome = nil

        let needsAdmin = task.needsAdmin
        let command = task.command
        let timeout = task.timeout

        let result = await Task.detached(priority: .userInitiated) {
            needsAdmin ? AdminShell.run(command) : Shell.sh(command, timeout: timeout)
        }.value

        guard let index = tasks.firstIndex(where: { $0.id == task.id }) else { return }
        tasks[index].running = false
        tasks[index].outcome = result.ok
            ? .success(Self.successMessage(for: task, result: result))
            // Real reason from the tool, not a generic "Failed."
            : .failure(result.failureMessage)
    }

    private static func successMessage(for task: MaintenanceTask, result: Shell.Result) -> String {
        switch task.id {
        case "verifydisk":
            // Surface First Aid's verdict rather than just "Done".
            let text = result.stdout
            if text.localizedCaseInsensitiveContains("appears to be OK") {
                return "The startup disk appears to be OK."
            }
            let tail = text.split(separator: "\n").suffix(2).joined(separator: " ")
            return tail.isEmpty ? "Verification finished." : String(tail)
        case "spotlight":
            return "Indexing restarted — Spotlight results fill in over the next while."
        case "launchservices":
            return "Rebuilt. \"Open With\" entries should be correct now."
        default:
            return "Done."
        }
    }
}
#endif
