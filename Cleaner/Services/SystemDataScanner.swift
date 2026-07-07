#if os(macOS)
import Foundation

struct SystemDataEntry: Identifiable {
    let url: URL
    let name: String
    /// Mutable so partially cleaned entries can shrink to their remainder.
    var bytes: Int64
    let category: String
    /// This app can clean it directly (trash or clear contents) as the user.
    let cleanable: Bool
    /// Clear the folder's contents but keep the folder itself.
    let clearContentsOnly: Bool
    /// Shown under the name — what this is, or why it can't be cleaned here.
    let note: String?
    var id: URL { url }

    init(url: URL, name: String, bytes: Int64, category: String,
         cleanable: Bool = true, clearContentsOnly: Bool = false, note: String? = nil) {
        self.url = url
        self.name = name
        self.bytes = bytes
        self.category = category
        self.cleanable = cleanable
        self.clearContentsOnly = clearContentsOnly
        self.note = note
    }
}

struct LocalSnapshot: Identifiable {
    /// The date token tmutil uses, e.g. "2026-07-07-093000".
    let dateToken: String
    let date: Date?
    var id: String { dateToken }
}

/// Breaks the opaque "System Data" storage category into its real
/// constituents: APFS local Time Machine snapshots, sandboxed-app container
/// caches, Electron-style Application Support caches, per-user temp files,
/// unified logs, and VM disk images — and cleans what is safe to clean.
@MainActor
@Observable
final class SystemDataScanner {
    var entries: [SystemDataEntry] = []
    var snapshots: [LocalSnapshot] = []
    var scanning = false
    var progressText = ""
    var lastFreedBytes: Int64 = 0
    var lastError: String?
    var lastActionMessage: String?
    /// Whether a Time Machine backup destination is configured — changes how
    /// honestly we can frame snapshot deletion.
    var hasBackupDestination = false
    var fullDiskAccess = true
    /// Serializes destructive operations so buttons can't re-fire mid-run;
    /// views observe it to disable destructive controls.
    private(set) var busy = false

    var cleanableBytes: Int64 {
        entries.filter(\.cleanable).map(\.bytes).reduce(0, +)
    }
    var measuredBytes: Int64 { entries.map(\.bytes).reduce(0, +) }

    static let categoryOrder = [
        "App container caches",
        "App Support caches",
        "Mail & Messages",
        "Temporary files",
        "Developer",
        "VM & container disk images",
        "System (not cleanable here)",
    ]

    func scan() async {
        guard !scanning else { return }
        scanning = true
        lastError = nil
        lastActionMessage = nil
        fullDiskAccess = FullDiskAccess.granted()
        progressText = "Listing local Time Machine snapshots…"

        let snapshotInfo = await Task.detached(priority: .userInitiated) {
            (snapshots: Self.listSnapshots(), hasDestination: Self.hasBackupDestination())
        }.value
        snapshots = snapshotInfo.snapshots
        hasBackupDestination = snapshotInfo.hasDestination

        progressText = "Measuring container caches — this can take a minute…"
        let found = await Task.detached(priority: .userInitiated) {
            Self.probe()
        }.value

        entries = found
        progressText = ""
        scanning = false
    }

    /// Returns bytes freed, or nil when another operation is still running.
    @discardableResult
    func clean(_ selection: [SystemDataEntry]) async -> Int64? {
        guard !busy else { return nil }
        busy = true
        defer { busy = false }
        var freed: Int64 = 0
        var failures: [String] = []
        var partials: [String] = []
        for entry in selection where entry.cleanable {
            let result = await Task.detached(priority: .userInitiated) {
                Self.remove(entry: entry)
            }.value
            freed += result.freed
            if result.complete {
                entries.removeAll { $0.id == entry.id }
            } else if result.freed > 0 {
                if let index = entries.firstIndex(where: { $0.id == entry.id }) {
                    entries[index].bytes = max(0, entry.bytes - result.freed)
                }
                partials.append(entry.name)
            } else {
                failures.append(entry.name)
            }
        }
        if !failures.isEmpty {
            lastError = "Could not clean: \(failures.prefix(4).joined(separator: ", "))"
        } else if !partials.isEmpty {
            lastError = "Some in-use files were skipped in: \(partials.joined(separator: ", ")). Quit apps and clean again for the rest."
        }
        lastFreedBytes += freed
        return freed
    }

    /// How many of the newest snapshots "Thin" keeps.
    static let thinKeepCount = 3

    /// Deletes all but the newest few snapshots (admin password prompt).
    /// Explicit keep-N is the only implementation that can honestly match a
    /// "keep recent" label — tmutil's own thinning is opaque.
    func thinSnapshots() async {
        guard !busy else {
            lastActionMessage = "Another operation is still running — try again when it finishes."
            return
        }
        busy = true
        defer { busy = false }
        lastActionMessage = nil
        let victims = snapshots.dropLast(Self.thinKeepCount).map(\.dateToken)
        guard !victims.isEmpty else {
            lastActionMessage = "Nothing to thin — \(snapshots.count) snapshots is already minimal."
            return
        }
        let command = victims
            .map { "tmutil deletelocalsnapshots \($0)" }
            .joined(separator: "; ")
        let ok = await Task.detached(priority: .userInitiated) {
            Self.runAsAdmin(command)
        }.value
        await refreshSnapshots()
        lastActionMessage = ok
            ? "Thinning done — \(snapshots.count) snapshots remain. Freed space appears within a few minutes."
            : "Thinning was cancelled or failed."
    }

    /// Deletes every local Time Machine snapshot (admin password prompt).
    func deleteAllSnapshots() async {
        guard !busy else {
            lastActionMessage = "Another operation is still running — try again when it finishes."
            return
        }
        busy = true
        defer { busy = false }
        lastActionMessage = nil
        let tokens = snapshots.map(\.dateToken)
        guard !tokens.isEmpty else { return }
        let command = tokens
            .map { "tmutil deletelocalsnapshots \($0)" }
            .joined(separator: "; ")
        let ok = await Task.detached(priority: .userInitiated) {
            Self.runAsAdmin(command)
        }.value
        await refreshSnapshots()
        lastActionMessage = ok
            ? "Deleted local snapshots — \(snapshots.count) remain. Freed space appears within a few minutes."
            : "Snapshot deletion was cancelled or failed."
    }

    /// Erases the unified logging store (admin password prompt) — often
    /// several GB under /private/var/db/diagnostics.
    func eraseUnifiedLogs() async {
        guard !busy else {
            lastActionMessage = "Another operation is still running — try again when it finishes."
            return
        }
        busy = true
        defer { busy = false }
        lastActionMessage = nil
        let ok = await Task.detached(priority: .userInitiated) {
            Self.runAsAdmin("log erase --all")
        }.value
        lastActionMessage = ok
            ? "Unified logs erased."
            : "Log erase was cancelled or failed."
        if ok {
            entries.removeAll { $0.url.path == "/private/var/db/diagnostics" }
        }
    }

    private func refreshSnapshots() async {
        snapshots = await Task.detached(priority: .userInitiated) {
            Self.listSnapshots()
        }.value
    }

    // MARK: - Probing (runs off the main actor)

    nonisolated private static func probe() -> [SystemDataEntry] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var results: [SystemDataEntry] = []
        let minBytes: Int64 = 25_000_000

        func add(_ url: URL, name: String? = nil, category: String,
                 cleanable: Bool = true, contentsOnly: Bool = false,
                 note: String? = nil, minimum: Int64 = 25_000_000) {
            let size = CacheScanner.directorySize(url)
            guard size >= minimum else { return }
            results.append(SystemDataEntry(
                url: url, name: name ?? url.lastPathComponent, bytes: size,
                category: category, cleanable: cleanable,
                clearContentsOnly: contentsOnly, note: note
            ))
        }

        // Whole containers listed under "VM & container disk images" below —
        // measuring their caches too would double-count them.
        let wholeContainerNames: Set<String> = ["com.docker.docker", "com.utmapp.UTM"]

        // Sandboxed apps keep caches inside their containers, invisible in
        // ~/Library/Caches. This is a large slice of "System Data".
        let containers = home.appending(path: "Library/Containers")
        for container in (try? fm.contentsOfDirectory(
            at: containers, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? [] {
            guard !wholeContainerNames.contains(container.lastPathComponent) else { continue }
            let caches = container.appending(path: "Data/Library/Caches")
            let size = CacheScanner.directorySize(caches)
            guard size >= minBytes else { continue }
            results.append(SystemDataEntry(
                url: caches, name: container.lastPathComponent, bytes: size,
                category: "App container caches",
                note: "Sandboxed app cache — rebuilt automatically"
            ))
        }
        let groupContainers = home.appending(path: "Library/Group Containers")
        for container in (try? fm.contentsOfDirectory(
            at: groupContainers, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? [] {
            add(container.appending(path: "Library/Caches"),
                name: container.lastPathComponent,
                category: "App container caches",
                note: "Shared app-group cache — rebuilt automatically")
        }

        // Electron and Chromium apps (Slack, VS Code, Teams, browsers) cache
        // inside Application Support instead of ~/Library/Caches.
        let appSupport = home.appending(path: "Library/Application Support")
        let electronCacheNames = ["Cache", "Code Cache", "GPUCache", "CachedData", "Service Worker"]
        for app in (try? fm.contentsOfDirectory(
            at: appSupport, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? [] {
            for cacheName in electronCacheNames {
                let cache = app.appending(path: cacheName)
                let size = CacheScanner.directorySize(cache)
                guard size >= minBytes else { continue }
                results.append(SystemDataEntry(
                    url: cache, name: "\(app.lastPathComponent) — \(cacheName)",
                    bytes: size, category: "App Support caches",
                    note: "App-managed cache — rebuilt automatically"
                ))
            }
        }

        // Mail attachments and Messages attachments.
        add(home.appending(path: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"),
            name: "Mail Downloads", category: "Mail & Messages",
            note: "Attachment previews — originals stay on the mail server")
        add(home.appending(path: "Library/Messages/Attachments"),
            name: "Messages Attachments", category: "Mail & Messages",
            cleanable: false,
            note: "Your message photos and files — delete inside Messages instead")

        // Per-user cache and temp trees under /private/var/folders.
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_CACHE_DIR, &buffer, buffer.count) > 0 {
            let url = URL(fileURLWithPath: String(cString: buffer))
            add(url, name: "User cache (var/folders)", category: "Temporary files",
                contentsOnly: true,
                note: "Best effort — quit apps first; apps recreate what they need")
        }
        if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 {
            let url = URL(fileURLWithPath: String(cString: buffer))
            add(url, name: "User temp (var/folders)", category: "Temporary files",
                contentsOnly: true,
                note: "Best effort — quit apps first; apps recreate what they need")
        }

        // Developer junk that Settings counts as System Data.
        add(home.appending(path: "Library/Developer/CoreSimulator/Devices"),
            name: "iOS Simulators", category: "Developer", cleanable: false,
            note: "Run 'xcrun simctl delete unavailable' in Terminal, or delete devices in Xcode")
        add(home.appending(path: "Library/Android/sdk"),
            name: "Android SDK", category: "Developer", cleanable: false,
            note: "Manage in Android Studio's SDK Manager")

        // VM and container disk images are often the single biggest item.
        let vmImages: [(path: String, name: String, note: String)] = [
            ("Library/Containers/com.docker.docker", "Docker Desktop",
             "Reclaim space in Docker Desktop: Settings → Resources → Disk, or 'docker system prune'"),
            ("Library/Containers/com.utmapp.UTM", "UTM virtual machines",
             "Delete unused VMs inside UTM"),
            ("Parallels", "Parallels virtual machines",
             "Manage disks inside Parallels Desktop"),
            (".orbstack", "OrbStack", "Reclaim space inside OrbStack"),
        ]
        for vm in vmImages {
            add(home.appending(path: vm.path), name: vm.name,
                category: "VM & container disk images", cleanable: false, note: vm.note)
        }

        // System-owned locations: measured for visibility, cleaned elsewhere.
        add(URL(fileURLWithPath: "/private/var/db/diagnostics"),
            name: "Unified system logs", category: "System (not cleanable here)",
            cleanable: false,
            note: "Use 'Erase system logs' below — needs your password")
        add(URL(fileURLWithPath: "/Library/Caches"),
            name: "System-wide caches", category: "System (not cleanable here)",
            cleanable: false,
            note: "Owned by macOS — cleared on reboot or by the system")
        add(URL(fileURLWithPath: "/Library/Updates"),
            name: "Staged macOS updates", category: "System (not cleanable here)",
            cleanable: false,
            note: "Removed automatically after the update installs")
        add(URL(fileURLWithPath: "/private/var/vm"),
            name: "Swap & sleep image", category: "System (not cleanable here)",
            cleanable: false,
            note: "Managed by macOS — shrinks after a reboot; high swap means memory pressure")

        return results.sorted { $0.bytes > $1.bytes }
    }

    nonisolated private static func remove(entry: SystemDataEntry) -> (freed: Int64, complete: Bool) {
        let fm = FileManager.default
        if entry.clearContentsOnly {
            // Best effort: some files are locked or in use. What was removed
            // still counts as freed; the remainder stays visible.
            let children = (try? fm.contentsOfDirectory(
                at: entry.url, includingPropertiesForKeys: nil
            )) ?? []
            var freed: Int64 = 0
            var failed = 0
            for child in children {
                let childSize = CacheScanner.directorySize(child)
                do {
                    try fm.removeItem(at: child)
                    freed += childSize
                } catch {
                    failed += 1
                }
            }
            return (freed, failed == 0)
        } else {
            // Trash only — a cache that can't be trashed is reported, never
            // silently deleted forever.
            do {
                try fm.trashItem(at: entry.url, resultingItemURL: nil)
                return (entry.bytes, true)
            } catch {
                return (0, false)
            }
        }
    }

    // MARK: - Snapshots & privileged commands

    nonisolated private static func hasBackupDestination() -> Bool {
        guard let output = run("/usr/bin/tmutil", ["destinationinfo"]) else { return false }
        return !output.contains("No destinations configured")
    }

    nonisolated private static func listSnapshots() -> [LocalSnapshot] {
        guard let output = run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]) else { return [] }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.timeZone = .current
        var found: [LocalSnapshot] = []
        for line in output.split(separator: "\n") {
            // Lines look like: com.apple.TimeMachine.2026-07-07-093000.local
            guard line.hasPrefix("com.apple.TimeMachine.") else { continue }
            let token = line
                .replacingOccurrences(of: "com.apple.TimeMachine.", with: "")
                .replacingOccurrences(of: ".local", with: "")
            found.append(LocalSnapshot(dateToken: token, date: formatter.date(from: token)))
        }
        return found.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    nonisolated private static func runAsAdmin(_ command: String) -> Bool {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
#endif
