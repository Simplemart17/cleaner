import Foundation
import Photos
import AVFoundation

/// Re-encodes an oversized video to a smaller preset and saves it back to the
/// library. This is the one way to reclaim space from a video you want to
/// keep — deleting is the only other option.
///
/// The original is never destroyed silently: it goes to Recently Deleted only
/// after the replacement has been written successfully, and only if asked.
@MainActor
@Observable
final class VideoCompressor {
    enum Quality: String, CaseIterable, Identifiable {
        case high1080 = "1080p"
        case medium720 = "720p"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .high1080: return "1080p (HEVC)"
            case .medium720: return "720p (HEVC)"
            }
        }

        var detail: String {
            switch self {
            case .high1080: return "Best balance — typically 40–60% smaller."
            case .medium720: return "Smallest files — typically 60–80% smaller."
            }
        }

        var preset: String {
            switch self {
            case .high1080: return AVAssetExportPresetHEVC1920x1080
            case .medium720: return AVAssetExportPreset1280x720
            }
        }
    }

    struct Outcome: Identifiable {
        let id = UUID()
        let originalBytes: Int64
        let newBytes: Int64
        let deletedOriginal: Bool
        var saved: Int64 { max(0, originalBytes - newBytes) }
    }

    var running = false
    var progress: Double = 0
    var statusText = ""
    var lastError: String?
    var outcomes: [Outcome] = []

    var totalSaved: Int64 { outcomes.map(\.saved).reduce(0, +) }

    private var cancelFlag = false

    func cancel() { cancelFlag = true }

    /// Compresses each item in turn. `replaceOriginal` sends the source asset
    /// to Recently Deleted once its replacement exists.
    func compress(
        items: [LargeMediaItem],
        quality: Quality,
        replaceOriginal: Bool,
        knownBytes: (String) -> Int64
    ) async {
        guard !running, !items.isEmpty else { return }
        running = true
        cancelFlag = false
        outcomes = []
        lastError = nil
        progress = 0
        var skipped = 0

        for (index, item) in items.enumerated() {
            if cancelFlag { break }
            statusText = "Compressing \(index + 1) of \(items.count)…"
            let originalBytes = knownBytes(item.asset.localIdentifier)
            do {
                let result = try await compressOne(
                    asset: item.asset, quality: quality,
                    replaceOriginal: replaceOriginal, originalBytes: originalBytes
                )
                outcomes.append(Outcome(
                    originalBytes: originalBytes,
                    newBytes: result.newBytes,
                    deletedOriginal: result.deletedOriginal
                ))
                skipped += (result.deletedOriginal || !replaceOriginal) ? 0 : 1
            } catch CompressionError.notSmaller {
                skipped += 1
            } catch {
                lastError = error.localizedDescription
            }
            progress = Double(index + 1) / Double(items.count)
        }

        let skippedNote = skipped > 0
            ? " \(skipped) already-efficient video\(skipped == 1 ? " was" : "s were") left as-is."
            : ""
        if !outcomes.isEmpty {
            let saved = totalSaved
            statusText = "Saved \(Format.bytes(saved)) across \(outcomes.count) video\(outcomes.count == 1 ? "" : "s").\(skippedNote)"
            // Compression frees space only once the originals leave Recently
            // Deleted, so it's recorded as pending, not as reclaimed.
            CleanupHistory.shared.record(
                tool: "Video Compression",
                summary: "Compressed \(outcomes.count) video\(outcomes.count == 1 ? "" : "s"), saving \(Format.bytes(saved))",
                freed: 0,
                items: []
            )
        } else if lastError == nil {
            statusText = skipped > 0
                ? "Nothing to do —\(skippedNote.isEmpty ? " these videos are already efficiently encoded." : skippedNote)"
                : "Nothing was compressed."
        } else {
            statusText = ""
        }
        running = false
    }

    private enum CompressionError: LocalizedError {
        case noExportSession
        case exportFailed(String)
        case saveFailed(String)
        case notSmaller

        var errorDescription: String? {
            switch self {
            case .noExportSession:
                return "This video can't be re-encoded (its original may still be in iCloud)."
            case .exportFailed(let reason): return "Compression failed: \(reason)"
            case .saveFailed(let reason): return "Couldn't save the compressed video: \(reason)"
            case .notSmaller:
                return "Already efficiently encoded — re-encoding would make it bigger, so it was left alone."
            }
        }
    }

    private func compressOne(
        asset: PHAsset, quality: Quality, replaceOriginal: Bool, originalBytes: Int64
    ) async throws -> (newBytes: Int64, deletedOriginal: Bool) {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat

        let session: AVAssetExportSession = try await withCheckedThrowingContinuation { continuation in
            PHImageManager.default().requestExportSession(
                forVideo: asset, options: options, exportPreset: quality.preset
            ) { session, _ in
                if let session {
                    continuation.resume(returning: session)
                } else {
                    continuation.resume(throwing: CompressionError.noExportSession)
                }
            }
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appending(path: "cleaner-\(UUID().uuidString).mov")
        session.outputURL = outputURL
        session.outputFileType = .mov
        session.shouldOptimizeForNetworkUse = false

        // Surface real progress while the export runs.
        let progressTask = Task { [weak self] in
            while !Task.isCancelled {
                let value = session.progress
                await MainActor.run { self?.progress = Double(value) }
                if value >= 1 { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { progressTask.cancel() }

        await session.export()

        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            throw CompressionError.exportFailed(
                session.error?.localizedDescription ?? "export did not complete"
            )
        }

        let newBytes = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size]
            as? NSNumber)??.int64Value ?? 0

        // Re-encoding an already-efficient video can produce a LARGER file.
        // Replacing the original would then cost space and quality, so bail
        // out and leave the library untouched.
        guard newBytes > 0, originalBytes == 0 || newBytes < originalBytes else {
            try? FileManager.default.removeItem(at: outputURL)
            throw CompressionError.notSmaller
        }

        // Write the replacement into the library first…
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .video, fileURL: outputURL, options: nil)
                request.creationDate = asset.creationDate
                request.location = asset.location
            }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw CompressionError.saveFailed(error.localizedDescription)
        }
        try? FileManager.default.removeItem(at: outputURL)

        // …and only then retire the original. If this fails the user now has
        // both copies, so report it rather than claiming space was saved.
        var deleted = false
        if replaceOriginal {
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets([asset] as NSArray)
                }
                deleted = true
            } catch {
                lastError = "Compressed copy saved, but the original couldn't be removed — both are now in your library."
            }
        }
        return (newBytes, deleted)
    }
}
