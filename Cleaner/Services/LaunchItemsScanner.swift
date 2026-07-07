#if os(macOS)
import Foundation

struct LaunchItem: Identifiable {
    let url: URL
    let label: String
    let program: String?
    let scope: String
    /// Whether launchd currently has this job loaded for the user session.
    var isLoaded: Bool
    /// Only user-scope items can be disabled without admin rights.
    var isUserRemovable: Bool
    var id: URL { url }
}

/// Audits launchd agents and daemons — the most common cause of a slow Mac.
/// Third-party items load at login/boot and keep running in the background.
@MainActor
@Observable
final class LaunchItemsScanner {
    var items: [LaunchItem] = []
    var scanning = false
    var lastError: String?

    func scan() async {
        guard !scanning else { return }
        scanning = true
        lastError = nil

        let home = FileManager.default.homeDirectoryForCurrentUser
        let locations: [(url: URL, scope: String, removable: Bool)] = [
            (home.appending(path: "Library/LaunchAgents"), "User login item", true),
            (URL(fileURLWithPath: "/Library/LaunchAgents"), "All-users login item", false),
            (URL(fileURLWithPath: "/Library/LaunchDaemons"), "System daemon", false),
        ]

        let found = await Task.detached(priority: .userInitiated) {
            let loadedLabels = Self.loadedLaunchdLabels()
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
                    results.append(LaunchItem(
                        url: child,
                        label: label,
                        program: program,
                        scope: location.scope,
                        isLoaded: loadedLabels.contains(label),
                        isUserRemovable: location.removable
                    ))
                }
            }
            return results.sorted {
                ($0.isLoaded ? 0 : 1, $0.label.lowercased())
                    < ($1.isLoaded ? 0 : 1, $1.label.lowercased())
            }
        }.value

        items = found
        scanning = false
    }

    /// Unloads a user launch agent and moves its plist to the Trash so it no
    /// longer starts at login. The plist can be restored from the Trash.
    func disable(_ item: LaunchItem) async {
        guard item.isUserRemovable else { return }
        _ = Self.runLaunchctl(["bootout", "gui/\(getuid())", item.url.path])
        do {
            try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
            items.removeAll { $0.id == item.id }
        } catch {
            lastError = "Could not remove \(item.label): \(error.localizedDescription)"
        }
    }

    nonisolated private static func loadedLaunchdLabels() -> Set<String> {
        guard let output = runLaunchctl(["list"]) else { return [] }
        var labels = Set<String>()
        for line in output.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
            if let label = columns.last {
                labels.insert(String(label))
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
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }
}
#endif
