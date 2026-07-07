#if os(macOS)
import Foundation

struct CacheEntry: Identifiable {
    let url: URL
    let name: String
    let bytes: Int64
    let category: String
    /// Entries like the Trash are deleted permanently instead of trashed.
    let permanentDelete: Bool
    var id: URL { url }
}

/// Measures reclaimable junk in the user's Library — per-app caches, logs,
/// Xcode derived data, old iOS device backups, and the Trash — so it can be
/// reviewed and removed. Apps rebuild caches on next launch.
@MainActor
@Observable
final class CacheScanner {
    var entries: [CacheEntry] = []
    var scanning = false
    var lastFreedBytes: Int64 = 0
    var lastError: String?

    var totalBytes: Int64 { entries.map(\.bytes).reduce(0, +) }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        lastError = nil

        let home = FileManager.default.homeDirectoryForCurrentUser

        // Locations whose *children* are listed individually.
        let expandable: [(url: URL, category: String)] = [
            (home.appending(path: "Library/Caches"), "App caches"),
            (home.appending(path: "Library/Logs"), "Logs"),
            (home.appending(path: "Library/Developer/Xcode/DerivedData"), "Xcode"),
            (home.appending(path: "Library/Developer/CoreSimulator/Caches"), "Xcode"),
            (home.appending(path: "Library/Application Support/MobileSync/Backup"), "Device backups"),
        ]
        // Locations measured as a single entry.
        let singles: [(url: URL, category: String, permanent: Bool)] = [
            (home.appending(path: ".Trash"), "Trash", true),
            (home.appending(path: "Library/Developer/Xcode/iOS DeviceSupport"), "Xcode", false),
            (home.appending(path: "Library/Developer/Xcode/Archives"), "Xcode", false),
        ]

        let found = await Task.detached(priority: .userInitiated) {
            var results: [CacheEntry] = []
            for location in expandable {
                guard let children = try? FileManager.default.contentsOfDirectory(
                    at: location.url,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for child in children {
                    let size = Self.directorySize(child)
                    guard size > 1024 * 1024 else { continue }
                    results.append(CacheEntry(
                        url: child,
                        name: child.lastPathComponent,
                        bytes: size,
                        category: location.category,
                        permanentDelete: false
                    ))
                }
            }
            for single in singles {
                let size = Self.directorySize(single.url)
                guard size > 1024 * 1024 else { continue }
                results.append(CacheEntry(
                    url: single.url,
                    name: single.category == "Trash" ? "Trash" : single.url.lastPathComponent,
                    bytes: size,
                    category: single.category,
                    permanentDelete: single.permanent
                ))
            }
            return results.sorted { $0.bytes > $1.bytes }
        }.value

        entries = found
        scanning = false
    }

    @discardableResult
    func clean(_ selection: [CacheEntry]) async -> Int64 {
        var freed: Int64 = 0
        var failures: [String] = []
        for entry in selection {
            do {
                if entry.permanentDelete {
                    // Emptying the Trash: remove its contents, keep the folder.
                    let children = (try? FileManager.default.contentsOfDirectory(
                        at: entry.url, includingPropertiesForKeys: nil
                    )) ?? []
                    for child in children {
                        try FileManager.default.removeItem(at: child)
                    }
                } else {
                    try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil)
                }
                freed += entry.bytes
                entries.removeAll { $0.id == entry.id }
            } catch {
                failures.append(entry.name)
            }
        }
        if !failures.isEmpty {
            lastError = "Could not remove: \(failures.joined(separator: ", "))"
        }
        lastFreedBytes += freed
        return freed
    }

    nonisolated static func directorySize(_ url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return 0
        }
        if !isDirectory.boolValue {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let child as URL in enumerator {
            let values = try? child.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return total
    }
}
#endif
