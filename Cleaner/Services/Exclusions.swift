import Foundation

/// A user-managed "never touch" list plus a hardcoded protected-paths floor.
/// Every cleaner consults this before offering or deleting an item, so one
/// place governs what the app is allowed to remove.
@MainActor
@Observable
final class Exclusions {
    static let shared = Exclusions()

    private(set) var paths: [String] = []
    private let defaultsKey = "cleaner.exclusions.v1"

    private init() {
        paths = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
    }

    /// Critical locations the app must never delete, regardless of feature.
    /// Checked in addition to the user list.
    nonisolated static func protectedPaths() -> Set<String> {
        // NSHomeDirectory is cross-platform; homeDirectoryForCurrentUser is
        // macOS-only. On iOS this is the app's sandbox home.
        let home = URL(fileURLWithPath: NSHomeDirectory())
        var set: Set<String> = [
            home.path,
            "/", "/System", "/Library", "/Applications", "/usr", "/bin", "/sbin",
            "/private", "/var", "/etc", "/opt", "/cores",
        ]
        for sub in ["Library", "Desktop", "Documents", "Downloads", "Movies",
                    "Music", "Pictures", "Public", "Library/Keychains",
                    "Library/Application Support", "Library/Mobile Documents"] {
            set.insert(home.appending(path: sub).path)
        }
        return set
    }

    func add(_ url: URL) {
        let path = url.standardizedFileURL.path
        guard !paths.contains(path) else { return }
        paths.append(path)
        paths.sort()
        persist()
    }

    func remove(_ path: String) {
        paths.removeAll { $0 == path }
        persist()
    }

    /// True if the URL is user-excluded or sits inside an excluded folder.
    func isExcluded(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Snapshot usable from `nonisolated` scan code running off the main actor.
    func snapshot() -> ExclusionSnapshot {
        ExclusionSnapshot(userPaths: paths, protectedPaths: Self.protectedPaths())
    }

    private func persist() {
        UserDefaults.standard.set(paths, forKey: defaultsKey)
    }
}

/// Immutable, Sendable copy of the exclusion state for background scanners.
struct ExclusionSnapshot: Sendable {
    let userPaths: [String]
    let protectedPaths: Set<String>

    /// Excluded: on the user list, inside a user-listed folder, or an exact
    /// protected path. (Protected paths block deleting the *root* itself but
    /// still allow cleaning items inside, e.g. inside ~/Library/Caches.)
    func isExcluded(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        if protectedPaths.contains(path) { return true }
        return userPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }
}
