import Foundation
import CryptoKit

struct ScannedFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date
    var id: URL { url }

    var name: String { url.lastPathComponent }
}

struct DuplicateFileGroup: Identifiable {
    let id = UUID()
    let checksum: String
    var files: [ScannedFile]

    var fileSize: Int64 { files.first?.size ?? 0 }
    /// Space recovered if all copies but one are deleted.
    var wastedBytes: Int64 { fileSize * Int64(max(0, files.count - 1)) }
}

/// Scans a user-chosen folder for duplicate files (by content hash) and the
/// largest files, in a single pass. Works on iOS and macOS through
/// security-scoped folder access granted by the document picker.
@MainActor
@Observable
final class FileScanner {
    enum Phase: Equatable {
        case idle
        case scanning
        case done
    }

    var phase: Phase = .idle
    var folderName: String?
    var filesSeen = 0
    var bytesSeen: Int64 = 0
    var progressText = ""
    var duplicateGroups: [DuplicateFileGroup] = []
    var largeFiles: [ScannedFile] = []
    var lastError: String?
    var lastFreedBytes: Int64 = 0

    var wastedBytes: Int64 { duplicateGroups.map(\.wastedBytes).reduce(0, +) }

    private var scopedURL: URL?

    private static let largeFileMinimumBytes: Int64 = 25_000_000
    private static let largeFileLimit = 200
    private static let partialHashLimit = 128 * 1024

    func scan(folder: URL) async {
        guard phase != .scanning else { return }
        phase = .scanning
        filesSeen = 0
        bytesSeen = 0
        duplicateGroups = []
        largeFiles = []
        lastError = nil
        folderName = folder.lastPathComponent

        // Keep the security scope open for the whole session so deletion of
        // results still works after the scan finishes.
        if let previous = scopedURL {
            previous.stopAccessingSecurityScopedResource()
            scopedURL = nil
        }
        if folder.startAccessingSecurityScopedResource() {
            scopedURL = folder
        }

        progressText = "Listing files…"
        let files = await Task.detached(priority: .userInitiated) {
            Self.enumerateFiles(in: folder)
        }.value
        filesSeen = files.count
        bytesSeen = files.map(\.size).reduce(0, +)

        progressText = "Comparing \(files.count) files…"
        await Task.yield()
        let groups = await Task.detached(priority: .userInitiated) {
            Self.findDuplicates(in: files)
        }.value

        duplicateGroups = groups.sorted { $0.wastedBytes > $1.wastedBytes }
        largeFiles = files
            .filter { $0.size >= Self.largeFileMinimumBytes }
            .sorted { $0.size > $1.size }
            .prefix(Self.largeFileLimit)
            .map { $0 }
        progressText = ""
        phase = .done
    }

    /// Moves files to the Trash where the platform supports it, otherwise
    /// deletes them. Returns the number of bytes freed.
    @discardableResult
    func delete(files: [ScannedFile]) async -> Int64 {
        var freed: Int64 = 0
        var failures: [String] = []
        for file in files {
            do {
                do {
                    try FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
                } catch {
                    // iCloud Drive and some providers don't support trashing.
                    try FileManager.default.removeItem(at: file.url)
                }
                freed += file.size
            } catch {
                failures.append(file.name)
            }
        }
        if !failures.isEmpty {
            lastError = "Could not delete: \(failures.prefix(3).joined(separator: ", "))"
                + (failures.count > 3 ? " and \(failures.count - 3) more" : "")
        }
        lastFreedBytes += freed
        removeFromResults(urls: Set(files.map(\.url)))
        return freed
    }

    private func removeFromResults(urls: Set<URL>) {
        duplicateGroups = duplicateGroups.compactMap { group in
            var group = group
            group.files.removeAll { urls.contains($0.url) }
            return group.files.count > 1 ? group : nil
        }
        largeFiles.removeAll { urls.contains($0.url) }
    }

    // MARK: - Scanning (runs off the main actor)

    nonisolated private static func enumerateFiles(in folder: URL) -> [ScannedFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var files: [ScannedFile] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0 else { continue }
            files.append(ScannedFile(
                url: url,
                size: Int64(size),
                modified: values.contentModificationDate ?? .distantPast
            ))
        }
        return files
    }

    nonisolated private static func findDuplicates(in files: [ScannedFile]) -> [DuplicateFileGroup] {
        // Stage 1: only files with an identical byte size can be duplicates.
        var bySize: [Int64: [ScannedFile]] = [:]
        for file in files where file.size >= 1024 {
            bySize[file.size, default: []].append(file)
        }

        var groups: [DuplicateFileGroup] = []
        for (_, candidates) in bySize where candidates.count > 1 {
            // Stage 2: hash only the first 128 KB to cheaply separate files.
            var byPartial: [String: [ScannedFile]] = [:]
            for file in candidates {
                guard let partial = sha256(of: file.url, limit: partialHashLimit) else { continue }
                byPartial[partial, default: []].append(file)
            }
            for (_, partialMatches) in byPartial where partialMatches.count > 1 {
                // Stage 3: full-content hash confirms true duplicates.
                var byFull: [String: [ScannedFile]] = [:]
                for file in partialMatches {
                    guard let full = sha256(of: file.url, limit: nil) else { continue }
                    byFull[full, default: []].append(file)
                }
                for (checksum, matches) in byFull where matches.count > 1 {
                    let sorted = matches.sorted { $0.modified < $1.modified }
                    groups.append(DuplicateFileGroup(checksum: checksum, files: sorted))
                }
            }
        }
        return groups
    }

    nonisolated private static func sha256(of url: URL, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var remaining = limit ?? Int.max
        let chunkSize = 1024 * 1024
        while remaining > 0 {
            let toRead = min(chunkSize, remaining)
            guard let data = try? handle.read(upToCount: toRead), !data.isEmpty else { break }
            hasher.update(data: data)
            remaining -= data.count
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
