import Foundation
#if os(macOS)
import AppKit
#endif
import Photos

/// One verified capability. `detail` always says what was actually observed,
/// never a guess.
struct CheckResult: Identifiable {
    enum Status: String {
        case pass, warn, fail
    }

    let id: String
    let name: String
    let category: String
    var status: Status
    var detail: String
}

/// Runs the app's external dependencies for real and reports what happened.
///
/// This exists because a code review can't catch "Apple deleted this binary in
/// the latest macOS" or "this tool now needs a permission it didn't before" —
/// only executing it can. Every probe here is read-only and safe to run at any
/// time. When something in the app stops working, this is the first stop.
@MainActor
@Observable
final class SelfCheck {
    var results: [CheckResult] = []
    var running = false
    var lastRun: Date?

    var passCount: Int { results.filter { $0.status == .pass }.count }
    var failCount: Int { results.filter { $0.status == .fail }.count }
    var warnCount: Int { results.filter { $0.status == .warn }.count }

    func run() async {
        guard !running else { return }
        running = true
        results = []

        var collected: [CheckResult] = []
#if os(macOS)
        collected += await Task.detached(priority: .userInitiated) {
            Self.toolChecks()
        }.value
#endif
        collected += await permissionChecks()
        collected += systemReadChecks()
        collected += storageWriteChecks()

        results = collected
        lastRun = .now
        running = false
    }

    // MARK: - External tools (macOS)

#if os(macOS)
    /// Each entry actually invokes the tool with a harmless argument and
    /// checks the observed output, rather than only testing for existence.
    nonisolated private static func toolChecks() -> [CheckResult] {
        var out: [CheckResult] = []

        func check(
            _ id: String, _ name: String, _ tool: String, _ args: [String],
            feature: String, timeout: TimeInterval = 20,
            expect: (Shell.Result) -> (Bool, String)
        ) {
            guard FileManager.default.isExecutableFile(atPath: tool) else {
                out.append(CheckResult(
                    id: id, name: name, category: "Command-line tools", status: .fail,
                    detail: "\(tool) does not exist on this macOS version. \(feature) cannot work."
                ))
                return
            }
            let result = Shell.run(tool, args, timeout: timeout)
            let (ok, note) = expect(result)
            out.append(CheckResult(
                id: id, name: name, category: "Command-line tools",
                status: ok ? .pass : .fail,
                detail: ok ? note : "\(feature) may fail: \(result.failureMessage)"
            ))
        }

        check("ps", "Process list (ps)", "/bin/ps", ["-Aco", "pid=,comm="],
              feature: "The Performance process list") { r in
            let lines = r.stdout.split(separator: "\n").count
            return (r.ok && lines > 5, "Reported \(lines) running processes.")
        }

        check("launchctl", "Startup items (launchctl)", "/bin/launchctl", ["list"],
              feature: "The Startup Items audit") { r in
            let lines = r.stdout.split(separator: "\n").count
            return (r.ok && lines > 1, "Listed \(max(0, lines - 1)) loaded jobs.")
        }

        check("sfltool", "Login items (sfltool)", "/usr/bin/sfltool", ["dumpbtm"],
              feature: "Modern login-item detection", timeout: 30) { r in
            // Without Full Disk Access this exits non-zero — a real warning,
            // but the feature degrades rather than breaking.
            let items = LaunchItemsScanner.parseBTM(r.stdout).count
            return (r.ok, "Parsed \(items) background login items.")
        }

        check("tmutil", "Time Machine (tmutil)", "/usr/bin/tmutil", ["listlocalsnapshots", "/"],
              feature: "Local snapshot cleanup") { r in
            let count = r.stdout.split(separator: "\n")
                .filter { $0.contains("com.apple.TimeMachine") }.count
            return (r.ok, "Found \(count) local snapshots.")
        }

        check("mdutil", "Spotlight (mdutil)", "/usr/bin/mdutil", ["-s", "/"],
              feature: "Reindex Spotlight") { r in
            (r.ok, r.stdout.contains("Indexing enabled")
                ? "Indexing is enabled on the startup disk."
                : "Spotlight responded.")
        }

        check("diskutil", "Disk tools (diskutil)", "/usr/sbin/diskutil", ["info", "/"],
              feature: "Verify startup disk") { r in
            (r.ok, "Startup volume information is readable.")
        }

        check("defaults", "Preferences (defaults)", "/usr/bin/defaults", ["read", "-g", "AppleShowAllExtensions"],
              feature: "Preference cleanup during uninstall") { r in
            // A missing key is a normal non-zero exit; only a launch failure
            // means the tool is unusable.
            (r.status != -1 && r.status != -2, "Preference domain reads work.")
        }

        // Tools used without arguments elsewhere: verify presence + a trivial
        // invocation that cannot change anything.
        for (id, name, tool, args, feature) in [
            ("dscacheutil", "DNS cache (dscacheutil)", "/usr/bin/dscacheutil", ["-h"], "Flush DNS cache"),
            ("killall", "Process signals (killall)", "/usr/bin/killall", ["-l"], "Restart Finder & Dock"),
            ("atsutil", "Font cache (atsutil)", "/usr/bin/atsutil", ["server", "-ping"], "Rebuild font caches"),
        ] as [(String, String, String, [String], String)] {
            guard FileManager.default.isExecutableFile(atPath: tool) else {
                out.append(CheckResult(
                    id: id, name: name, category: "Command-line tools", status: .fail,
                    detail: "\(tool) is missing on this macOS version. \(feature) cannot work."
                ))
                continue
            }
            let result = Shell.run(tool, args, timeout: 15)
            // These print usage/status; any response that isn't a launch
            // failure or a hang proves the tool runs.
            let usable = result.status != -1 && result.status != -2
            out.append(CheckResult(
                id: id, name: name, category: "Command-line tools",
                status: usable ? .pass : .fail,
                detail: usable ? "Responds to invocation." : "\(feature) may fail: \(result.failureMessage)"
            ))
        }

        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        let lsOK = FileManager.default.isExecutableFile(atPath: lsregister)
        out.append(CheckResult(
            id: "lsregister", name: "Launch Services (lsregister)", category: "Command-line tools",
            status: lsOK ? .pass : .fail,
            detail: lsOK
                ? "Present. Rebuilding \"Open With\" entries is available."
                : "Missing on this macOS version — Rebuild Launch Services cannot work."
        ))

        // Regression guard for the pipe-deadlock class of bug: run a command
        // that emits far more than a pipe buffer holds and confirm it returns.
        let volume = 400_000
        let started = Date()
        let flood = Shell.sh("head -c \(volume) /dev/zero | tr '\\0' 'x'", timeout: 25)
        let elapsed = Date().timeIntervalSince(started)
        let drained = flood.ok && flood.stdout.count >= volume
        out.append(CheckResult(
            id: "pipe-drain", name: "Large tool output handling", category: "Command-line tools",
            status: drained ? .pass : .fail,
            detail: drained
                ? String(format: "Captured %d KB of output in %.1fs without blocking.", volume / 1024, elapsed)
                : "A verbose command did not complete — output handling is broken."
        ))

        return out
    }
#endif

    // MARK: - Permissions

    private func permissionChecks() async -> [CheckResult] {
        var out: [CheckResult] = []

        let photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let photoOK = photoStatus == .authorized || photoStatus == .limited
        out.append(CheckResult(
            id: "photos", name: "Photo library access", category: "Permissions",
            status: photoOK ? .pass : .warn,
            detail: photoOK
                ? (photoStatus == .limited ? "Granted for selected photos only." : "Granted.")
                : "Not granted — the Photos tools will find nothing until you allow access."
        ))

#if os(macOS)
        let fda = FullDiskAccess.granted()
        out.append(CheckResult(
            id: "fda", name: "Full Disk Access", category: "Permissions",
            status: fda ? .pass : .warn,
            detail: fda
                ? "Granted — Trash, backups, Mail and Messages can be measured."
                : "Not granted — those locations silently measure as 0. Re-granting is needed after each rebuild."
        ))
#endif
        return out
    }

    // MARK: - System reads

    private func systemReadChecks() -> [CheckResult] {
        var out: [CheckResult] = []

        if let snapshot = StorageSnapshot.current(), snapshot.total > 0 {
            out.append(CheckResult(
                id: "storage", name: "Storage statistics", category: "System",
                status: .pass,
                detail: "\(Format.bytes(snapshot.available)) free of \(Format.bytes(snapshot.total))."
            ))
        } else {
            out.append(CheckResult(
                id: "storage", name: "Storage statistics", category: "System",
                status: .fail, detail: "Could not read volume capacity."
            ))
        }

#if os(macOS)
        let memory = SystemStats.memorySnapshot()
        let memoryOK = memory.totalBytes > 0 && memory.usedBytes > 0
        out.append(CheckResult(
            id: "memory", name: "Memory statistics", category: "System",
            status: memoryOK ? .pass : .fail,
            detail: memoryOK
                ? "\(Format.bytes(memory.usedBytes)) used of \(Format.bytes(memory.totalBytes)); pressure \(memory.pressureLabel.lowercased())."
                : "host_statistics64 returned no usable data."
        ))
#endif
        return out
    }

    // MARK: - Our own storage

    private func storageWriteChecks() -> [CheckResult] {
        var out: [CheckResult] = []
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Cleaner", directoryHint: .isDirectory)
        let probe = dir.appending(path: ".selfcheck")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("ok".utf8).write(to: probe)
            try FileManager.default.removeItem(at: probe)
            out.append(CheckResult(
                id: "appsupport", name: "History & settings storage", category: "App data",
                status: .pass, detail: "Cleanup history and trends can be saved."
            ))
        } catch {
            out.append(CheckResult(
                id: "appsupport", name: "History & settings storage", category: "App data",
                status: .fail,
                detail: "Cannot write to Application Support: \(error.localizedDescription)"
            ))
        }

        let historyCount = CleanupHistory.shared.records.count
        out.append(CheckResult(
            id: "history", name: "Cleanup history", category: "App data",
            status: .pass,
            detail: historyCount == 0 ? "No cleanups recorded yet." : "\(historyCount) cleanups recorded."
        ))
        return out
    }
}
