#if os(macOS)
import Foundation

struct LaunchItem: Identifiable {
    let url: URL
    let label: String
    let program: String?
    let scope: String
    /// Whether launchd currently has this job loaded for the user session.
    var isLoaded: Bool
    /// Persistently disabled via `launchctl disable` (survives reboot).
    var isDisabled: Bool
    /// Only user-scope items can be toggled/removed without admin rights.
    var isUserRemovable: Bool
    var id: URL { url }
}

/// A modern login/background item from the BackgroundTaskManagement (BTM)
/// store — the macOS 13+ replacement for loose LaunchAgents plists, and where
/// most auto-start items now live. Read-only here; managed in System Settings.
struct BackgroundLoginItem: Identifiable {
    let id = UUID()
    let name: String
    let developer: String?
    let type: String
    let enabled: Bool
}

/// Audits everything that starts automatically — loose launchd agents/daemons
/// AND modern BTM login items — the most common cause of a slow Mac.
@MainActor
@Observable
final class LaunchItemsScanner {
    var items: [LaunchItem] = []
    var backgroundItems: [BackgroundLoginItem] = []
    var scanning = false
    var lastError: String?

    func scan() async {
        guard !scanning else { return }
        scanning = true
        lastError = nil

        let home = FileManager.default.homeDirectoryForCurrentUser
        let locations: [(url: URL, scope: String, removable: Bool, isDaemon: Bool)] = [
            (home.appending(path: "Library/LaunchAgents"), "User login item", true, false),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), "All-users login item", false, false),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), "System daemon", false, true),
        ]

        let found = await Task.detached(priority: .userInitiated) {
            () -> (items: [LaunchItem], btm: [BackgroundLoginItem]) in
            let loadedLabels = Self.loadedLaunchdLabels()
            let disabledLabels = Self.disabledLaunchdLabels()
            var results: [LaunchItem] = []
            for location in locations {
                guard let children = try? FileManager.default.contentsOfDirectory(
                    at: location.url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for child in children where child.pathExtension == "plist" {
                    guard let data = try? Data(contentsOf: child),
                          let plist = try? PropertyListSerialization.propertyList(
                              from: data, format: nil
                          ) as? [String: Any] else { continue }
                    let label = plist["Label"] as? String
                        ?? child.deletingPathExtension().lastPathComponent
                    let program = plist["Program"] as? String
                        ?? (plist["ProgramArguments"] as? [String])?.first
                    let isLoaded = location.isDaemon
                        ? Self.isSystemDaemonLoaded(label)
                        : loadedLabels.contains(label)
                    results.append(LaunchItem(
                        url: child,
                        label: label,
                        program: program,
                        scope: location.scope,
                        isLoaded: isLoaded,
                        isDisabled: disabledLabels.contains(label),
                        isUserRemovable: location.removable
                    ))
                }
            }
            let sorted = results.sorted {
                ($0.isLoaded ? 0 : 1, $0.label.lowercased())
                    < ($1.isLoaded ? 0 : 1, $1.label.lowercased())
            }
            return (sorted, Self.backgroundLoginItems())
        }.value

        items = found.items
        backgroundItems = found.btm
        scanning = false
    }

    /// Persistently enable/disable a user agent WITHOUT deleting its plist —
    /// so a user can turn something off to test slowness, then restore it.
    func setEnabled(_ item: LaunchItem, enabled: Bool) async {
        guard item.isUserRemovable else { return }
        let uid = getuid()
        let path = item.url.path
        let label = item.label
        // Re-read launchd's actual state afterward instead of assuming the
        // command worked — a failed toggle must not show the wrong switch.
        let truth = await Task.detached(priority: .userInitiated) {
            () -> (disabled: Bool, loaded: Bool) in
            if enabled {
                _ = Self.runLaunchctl(["enable", "gui/\(uid)/\(label)"])
                _ = Self.runLaunchctl(["bootstrap", "gui/\(uid)", path])
            } else {
                _ = Self.runLaunchctl(["bootout", "gui/\(uid)/\(label)"])
                _ = Self.runLaunchctl(["disable", "gui/\(uid)/\(label)"])
            }
            return (Self.disabledLaunchdLabels().contains(label),
                    Self.loadedLaunchdLabels().contains(label))
        }.value
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index].isDisabled = truth.disabled
            items[index].isLoaded = truth.loaded
        }
        if truth.disabled == enabled {
            lastError = "Couldn't \(enabled ? "enable" : "disable") \(label). It may be managed by the system."
        }
    }

    /// Unloads a user launch agent and moves its plist to the Trash so it no
    /// longer starts at login. The plist can be restored from the Trash.
    func remove(_ item: LaunchItem) async {
        guard item.isUserRemovable else { return }
        let result = await Task.detached(priority: .userInitiated) {
            () -> (ok: Bool, trashedPath: String?) in
            _ = Self.runLaunchctl(["bootout", "gui/\(getuid())", item.url.path])
            let outcome = TrashService.trash(item.url)
            return (outcome.ok, outcome.trashedURL?.path)
        }.value
        if result.ok {
            CleanupHistory.shared.record(
                tool: "Startup Items", summary: "Disabled and removed \(item.label)",
                freed: 0,
                items: [HistoryItem(originalPath: item.url.path, trashedPath: result.trashedPath, permanent: false)]
            )
            items.removeAll { $0.id == item.id }
        } else {
            lastError = "Could not remove \(item.label)."
        }
    }

    // MARK: - launchd probes

    nonisolated private static func isSystemDaemonLoaded(_ label: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "system/\(label)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    nonisolated private static func loadedLaunchdLabels() -> Set<String> {
        guard let output = runLaunchctl(["list"]) else { return [] }
        var labels = Set<String>()
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            if let label = columns.last { labels.insert(String(label)) }
        }
        return labels
    }

    /// Labels persistently disabled in the user GUI domain.
    nonisolated private static func disabledLaunchdLabels() -> Set<String> {
        guard let output = runLaunchctl(["print-disabled", "gui/\(getuid())"]) else { return [] }
        var labels = Set<String>()
        for line in output.split(separator: "\n") {
            // Lines look like:  "com.foo.bar" => disabled
            guard line.contains("=> disabled") || line.contains("=> true") else { continue }
            if let start = line.firstIndex(of: "\""),
               let end = line[line.index(after: start)...].firstIndex(of: "\"") {
                labels.insert(String(line[line.index(after: start)..<end]))
            }
        }
        return labels
    }

    nonisolated private static func runLaunchctl(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    // MARK: - BTM (modern login items)

    nonisolated private static func backgroundLoginItems() -> [BackgroundLoginItem] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sfltool")
        process.arguments = ["dumpbtm"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let output = String(data: data, encoding: .utf8) else { return [] }
        return parseBTM(output)
    }

    /// Best-effort parse of `sfltool dumpbtm` records. Format varies across
    /// macOS versions, so this reads the stable "Name/Developer/Type/
    /// Disposition" fields and ignores the rest.
    nonisolated static func parseBTM(_ output: String) -> [BackgroundLoginItem] {
        var items: [BackgroundLoginItem] = []
        var name: String?, developer: String?, type: String?, enabled = true
        var seenName = false

        func flush() {
            if let name, seenName, !name.isEmpty {
                items.append(BackgroundLoginItem(
                    name: name, developer: developer,
                    type: type ?? "Login item", enabled: enabled
                ))
            }
            name = nil; developer = nil; type = nil; enabled = true; seenName = false
        }

        for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // A new record starts at "#<n>:" or a UUID header.
            if line.hasPrefix("#") || line.lowercased().hasPrefix("uuid:") {
                flush()
            }
            func value(after key: String) -> String? {
                guard line.lowercased().hasPrefix(key.lowercased()) else { return nil }
                return line.dropFirst(key.count).trimmingCharacters(in: CharacterSet(charactersIn: " :\t"))
            }
            if let v = value(after: "Name:") { name = v; seenName = true }
            else if let v = value(after: "Developer Name:") { developer = v }
            else if let v = value(after: "Type:") { type = friendlyType(v) }
            else if let v = value(after: "Disposition:") {
                enabled = v.lowercased().contains("enabled")
            }
        }
        flush()

        // Dedup by name+type (BTM lists duplicates across containers).
        var seen = Set<String>()
        return items.filter { seen.insert("\($0.name)|\($0.type)").inserted }
    }

    nonisolated private static func friendlyType(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("agent") { return "Launch agent" }
        if lower.contains("daemon") { return "Daemon" }
        if lower.contains("app") { return "App (opens at login)" }
        if lower.contains("login") { return "Login item" }
        return raw
    }
}
#endif
