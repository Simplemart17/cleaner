import Foundation
import CryptoKit

struct ScannedFile: Identifiable, Hashable {
    let url: URL
    let size: Int64
    let modified: Date
    /// Filesystem identity — hard links to the same file share one value.
    let resourceID: NSObject?
    var id: URL { url }

    var name: String { url.lastPathComponent }
}

struct DuplicateFileGroup: Identifiable {
    let id = UUID()
    let checksum: String
    var files: [ScannedFile]

    var fileSize: Int64 { files.first?.size ?? 0 }
    /// Upper bound on space recovered if all copies but one are deleted
    /// (APFS clones may free less).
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

    private var scopedURLs: [URL] = []
    private var cancelFlag: CancelFlag?
    private var deleting = false

    private static let largeFileMinimumBytes: Int64 = 25_000_000
    private static let largeFileLimit = 200
    private static let partialHashLimit = 128 * 1024
    /// Above this size an extra middle+tail sampled hash runs before the
    /// full-content hash, so multi-GB near-misses aren't read end to end.
    private static let sampleStageMinimumBytes: Int64 = 64_000_000

    func cancel() {
        cancelFlag?.cancel()
    }

    func scan(folder: URL) async {
        await scan(folders: [folder])
    }

    /// Scans one or more folders in a single pass, so duplicates that live
    /// ACROSS Downloads/Desktop/Documents are found (they can't be with a
    /// per-folder scan).
    func scan(folders: [URL]) async {
        guard phase != .scanning else {
            lastError = "A scan is already running."
            return
        }
        guard !folders.isEmpty else { return }
        phase = .scanning
        filesSeen = 0
        bytesSeen = 0
        duplicateGroups = []
        largeFiles = []
        lastError = nil
        folderName = folders.count == 1
            ? folders[0].lastPathComponent
            : "\(folders.count) folders"
        let cancel = CancelFlag()
        cancelFlag = cancel

        // Keep security scopes open for the whole session so deletion of
        // results still works after the scan finishes.
        for previous in scopedURLs { previous.stopAccessingSecurityScopedResource() }
        scopedURLs = folders.filter { $0.startAccessingSecurityScopedResource() }
        let exclusions = Exclusions.shared.snapshot()

        progressText = "Listing files…"
        let files = await Task.detached(priority: .userInitiated) {
            () -> [ScannedFile] in
            // De-dup roots so a folder and its ancestor don't double-count.
            let roots = Self.minimalRoots(folders)
            var all: [ScannedFile] = []
            var seen = Set<URL>()
            for root in roots {
                for file in Self.enumerateFiles(in: root, cancel: cancel, exclusions: exclusions)
                where seen.insert(file.url).inserted {
                    all.append(file)
                }
            }
            return all
        }.value
        if cancel.isCancelled {
            phase = .idle
            progressText = ""
            return
        }
        filesSeen = files.count
        bytesSeen = files.map(\.size).reduce(0, +)

        progressText = "Comparing \(files.count) files…"
        let groups = await Task.detached(priority: .userInitiated) {
            Self.findDuplicates(in: files, cancel: cancel) { hashed, toHash in
                Task { @MainActor [weak self] in
                    guard let self, self.phase == .scanning else { return }
                    self.progressText = "Comparing contents — \(min(hashed, toHash)) of \(toHash) candidate files"
                }
            }
        }.value
        if cancel.isCancelled {
            phase = .idle
            progressText = ""
            return
        }

        duplicateGroups = groups.sorted { $0.wastedBytes > $1.wastedBytes }
        largeFiles = files
            .filter { $0.size >= Self.largeFileMinimumBytes }
            .sorted { $0.size > $1.size }
            .prefix(Self.largeFileLimit)
            .map { $0 }
        progressText = ""
        phase = .done
    }

    /// Moves files to the Trash and returns the number of bytes freed.
    /// On macOS a file that can't be trashed is reported, never permanently
    /// deleted. On iOS, locations without Trash support (some file
    /// providers) fall back to immediate deletion, and that is reported.
    @discardableResult
    func delete(files: [ScannedFile]) async -> Int64 {
        guard !deleting else { return 0 }
        deleting = true
        defer { deleting = false }
        let outcome = await Task.detached(priority: .userInitiated) {
            Self.performDelete(files: files)
        }.value
        if !outcome.failures.isEmpty {
            lastError = "Couldn't move to the Trash: \(outcome.failures.prefix(3).joined(separator: ", "))"
                + (outcome.failures.count > 3 ? " and \(outcome.failures.count - 3) more" : "")
        } else if outcome.permanentlyDeleted > 0 {
            lastError = "\(outcome.permanentlyDeleted) items were deleted immediately — their location doesn't support the Trash."
        }
        lastFreedBytes += outcome.freed
        if !outcome.historyItems.isEmpty {
            CleanupHistory.shared.record(
                tool: "Duplicate Files", summary: "Removed \(outcome.historyItems.count) files",
                freed: outcome.freed, items: outcome.historyItems
            )
        }
        removeFromResults(urls: outcome.removedURLs)
        return outcome.freed
    }

    private struct DeleteOutcome {
        var freed: Int64 = 0
        var removedURLs = Set<URL>()
        var failures: [String] = []
        var permanentlyDeleted = 0
        var historyItems: [HistoryItem] = []
    }

    nonisolated private static func performDelete(files: [ScannedFile]) -> DeleteOutcome {
        var outcome = DeleteOutcome()
        for file in files {
            let result = TrashService.trash(file.url)
            if result.ok {
                outcome.freed += file.size
                outcome.removedURLs.insert(file.url)
                if result.permanent { outcome.permanentlyDeleted += 1 }
                outcome.historyItems.append(HistoryItem(
                    originalPath: file.url.path,
                    trashedPath: result.trashedURL?.path,
                    permanent: result.permanent
                ))
            } else {
                outcome.failures.append(file.name)
            }
        }
        return outcome
    }

    /// Only files that were actually deleted leave the results.
    private func removeFromResults(urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        duplicateGroups = duplicateGroups.compactMap { group in
            var group = group
            group.files.removeAll { urls.contains($0.url) }
            return group.files.count > 1 ? group : nil
        }
        largeFiles.removeAll { urls.contains($0.url) }
    }

    // MARK: - Scanning (runs off the main actor)

    /// Drops any folder that is contained within another selected folder, so
    /// picking both ~/Downloads and ~/Downloads/Sub doesn't scan twice.
    nonisolated private static func minimalRoots(_ folders: [URL]) -> [URL] {
        let standardized = folders.map { $0.standardizedFileURL }
        return standardized.filter { candidate in
            !standardized.contains { other in
                other != candidate && candidate.path.hasPrefix(other.path + "/")
            }
        }
    }

    nonisolated private static func enumerateFiles(
        in folder: URL, cancel: CancelFlag, exclusions: ExclusionSnapshot
    ) -> [ScannedFile] {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey,
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var files: [ScannedFile] = []
        var checked = 0
        for case let url as URL in enumerator {
            checked += 1
            if checked % 1024 == 0, cancel.isCancelled { return files }
            if exclusions.isExcluded(url) {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0 else { continue }
            files.append(ScannedFile(
                url: url,
                size: Int64(size),
                modified: values.contentModificationDate ?? .distantPast,
                resourceID: values.fileResourceIdentifier as? NSObject
            ))
        }
        return files
    }

    nonisolated private static func findDuplicates(
        in files: [ScannedFile],
        cancel: CancelFlag,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) -> [DuplicateFileGroup] {
        // Stage 1: only files with an identical byte size can be duplicates.
        var bySize: [Int64: [ScannedFile]] = [:]
        for file in files where file.size >= 1024 {
            bySize[file.size, default: []].append(file)
        }
        let sizeBuckets = bySize.values.filter { $0.count > 1 }
        let toHash = sizeBuckets.map(\.count).reduce(0, +)
        var hashed = 0

        var groups: [DuplicateFileGroup] = []
        for bucket in sizeBuckets {
            if cancel.isCancelled { return groups }

            // Hard links are one file on disk — deleting a "copy" frees
            // nothing, so keep a single representative per identity.
            var seenIDs = Set<NSObject>()
            let candidates = bucket.filter { file in
                file.resourceID.map { seenIDs.insert($0).inserted } ?? true
            }
            guard candidates.count > 1 else {
                hashed += bucket.count
                onProgress(hashed, toHash)
                continue
            }

            // Stage 2: hash only the first 128 KB to cheaply separate files.
            var byPartial: [String: [ScannedFile]] = [:]
            for file in candidates {
                if cancel.isCancelled { return groups }
                guard let partial = sha256(of: file.url, limit: partialHashLimit) else { continue }
                byPartial[partial, default: []].append(file)
                hashed += 1
                if hashed % 20 == 0 { onProgress(hashed, toHash) }
            }
            for (_, partialMatches) in byPartial where partialMatches.count > 1 {
                // Stage 2.5: for big files, a middle+tail sample avoids
                // reading multi-GB head-identical non-duplicates end to end.
                var sampleBuckets: [[ScannedFile]] = [partialMatches]
                if partialMatches[0].size >= sampleStageMinimumBytes {
                    var bySample: [String: [ScannedFile]] = [:]
                    for file in partialMatches {
                        guard let sample = sampledSHA256(of: file.url, size: file.size) else { continue }
                        bySample[sample, default: []].append(file)
                    }
                    sampleBuckets = bySample.values.filter { $0.count > 1 }
                }
                // Stage 3: full-content hash confirms true duplicates.
                for sampleBucket in sampleBuckets {
                    var byFull: [String: [ScannedFile]] = [:]
                    for file in sampleBucket {
                        if cancel.isCancelled { return groups }
                        guard let full = sha256(of: file.url, limit: nil) else { continue }
                        byFull[full, default: []].append(file)
                    }
                    for (checksum, matches) in byFull where matches.count > 1 {
                        let sorted = matches.sorted { $0.modified < $1.modified }
                        groups.append(DuplicateFileGroup(checksum: checksum, files: sorted))
                    }
                }
            }
            onProgress(hashed, toHash)
        }
        return groups
    }

    nonisolated private static func sha256(of url: URL, limit: Int?) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        var remaining = limit ?? Int.max
        var totalRead = 0
        let chunkSize = 1024 * 1024
        while remaining > 0 {
            let data: Data?
            do {
                data = try handle.read(upToCount: min(chunkSize, remaining))
            } catch {
                // A read error is not EOF. Emitting a checksum here would let
                // two different unreadable files "match" as exact duplicates.
                return nil
            }
            guard let data, !data.isEmpty else { break }
            hasher.update(data: data)
            remaining -= data.count
            totalRead += data.count
        }
        // Nothing readable (dataless iCloud file, truncated since listing) —
        // refuse to produce a comparable hash.
        guard totalRead > 0 else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Hashes 128 KB from the middle and 128 KB from the tail (the head is
    /// already known equal from the partial stage).
    nonisolated private static func sampledSHA256(of url: URL, size: Int64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        var hasher = SHA256()
        let chunk = 128 * 1024
        for offset in [size / 2, max(0, size - Int64(chunk))] {
            guard (try? handle.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? handle.read(upToCount: chunk), !data.isEmpty else { return nil }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
