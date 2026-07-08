import Foundation
import Photos
import CoreGraphics
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct PhotoDuplicateGroup: Identifiable {
    let id = UUID()
    var assets: [PHAsset]
    var isExact: Bool
    var totalBytes: Int64
    /// Space recovered if everything but the largest asset is deleted.
    var reclaimableBytes: Int64
}

struct LargeMediaItem: Identifiable {
    let asset: PHAsset
    let bytes: Int64
    var id: String { asset.localIdentifier }
}

/// Thread-safe cancellation flag shared with detached scan work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        flag = true
    }
}

@MainActor
@Observable
final class PhotoScanner {
    enum Phase: Equatable {
        case idle
        case denied
        case scanning
        case done
    }

    var phase: Phase = .idle
    var progressText = ""
    var progress: Double = 0

    var exactGroups: [PhotoDuplicateGroup] = []
    var similarGroups: [PhotoDuplicateGroup] = []
    var videoGroups: [PhotoDuplicateGroup] = []
    var screenshots: [LargeMediaItem] = []
    var largeVideos: [LargeMediaItem] = []
    /// Likely out-of-focus shots — review-only, never auto-selected.
    var blurryPhotos: [LargeMediaItem] = []
    /// Photos skipped because their originals aren't downloaded from iCloud.
    var unanalyzedCount = 0
    /// Bytes sent to Recently Deleted this session but not yet freed — Photos
    /// holds them ~30 days. Surfaced so the freed number stays honest.
    var pendingRecentlyDeletedBytes: Int64 = 0
    var lastError: String?

    /// Below this Laplacian variance a photo is flagged as blurry.
    static let blurThreshold: Double = 55

    /// Per-asset sizes computed once during the scan so views never hit the
    /// Photos database from `body`.
    private(set) var sizeByID: [String: Int64] = [:]

    private var cancelFlag: CancelFlag?
    /// High-water mark for progress callbacks, which complete out of order.
    private var analyzedHigh = 0

    var reclaimableBytes: Int64 {
        exactGroups.map(\.reclaimableBytes).reduce(0, +)
            + similarGroups.map(\.reclaimableBytes).reduce(0, +)
            + videoGroups.map(\.reclaimableBytes).reduce(0, +)
    }

    func bytes(for id: String) -> Int64 { sizeByID[id] ?? 0 }

    /// Hamming distance at or below which two dHashes count as "similar".
    private static let similarityThreshold = 6
    private static let largeVideoMinimumBytes: Int64 = 100_000_000

    func cancel() {
        cancelFlag?.cancel()
    }

    func scan() async {
        guard phase != .scanning else { return }
        phase = .scanning
        progress = 0
        progressText = "Requesting access…"
        // Installed before any await so Cancel works from the first moment.
        let cancel = CancelFlag()
        cancelFlag = cancel
        analyzedHigh = 0

        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            phase = .denied
            return
        }
        if cancel.isCancelled {
            phase = .idle
            progressText = ""
            return
        }

        progressText = "Fetching photo library…"
        exactGroups = []
        similarGroups = []
        videoGroups = []
        screenshots = []
        largeVideos = []
        blurryPhotos = []
        sizeByID = [:]
        unanalyzedCount = 0
        lastError = nil

        // Materializing tens of thousands of PHAssets is fetch work — keep
        // it off the main actor.
        let (imageAssets, videoAssets) = await Task.detached(priority: .userInitiated) {
            () -> ([PHAsset], [PHAsset]) in
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let images = PHAsset.fetchAssets(with: .image, options: options)
            let videos = PHAsset.fetchAssets(with: .video, options: options)
            var imageAssets: [PHAsset] = []
            imageAssets.reserveCapacity(images.count)
            images.enumerateObjects { asset, _, _ in imageAssets.append(asset) }
            var videoAssets: [PHAsset] = []
            videoAssets.reserveCapacity(videos.count)
            videos.enumerateObjects { asset, _, _ in videoAssets.append(asset) }
            return (imageAssets, videoAssets)
        }.value
        if cancel.isCancelled {
            phase = .idle
            progressText = ""
            return
        }

        let total = imageAssets.count
        let analysis = await Task.detached(priority: .userInitiated) {
            Self.analyze(assets: imageAssets, cancel: cancel) { done in
                Task { @MainActor [weak self] in
                    guard let self, self.phase == .scanning else { return }
                    // Completion callbacks race; only ever move forward.
                    guard done > self.analyzedHigh else { return }
                    self.analyzedHigh = done
                    self.progress = total > 0 ? Double(done) / Double(total) : 1
                    self.progressText = "Analyzed \(min(done, total)) of \(total) photos"
                }
            }
        }.value

        if cancel.isCancelled {
            phase = .idle
            progressText = ""
            return
        }

        progress = 1
        progressText = "Grouping duplicates and checking videos…"
        let grouped = await Task.detached(priority: .userInitiated) {
            let groups = Self.group(hashes: analysis.hashes, assets: imageAssets)
            let videoItems = videoAssets.map {
                LargeMediaItem(asset: $0, bytes: Self.estimatedBytes(of: $0))
            }
            // Zero-byte videos are offloaded to iCloud; still worth surfacing
            // when they're long enough to be large once downloaded.
            let largeVideos = videoItems
                .filter { $0.bytes >= Self.largeVideoMinimumBytes || ($0.bytes == 0 && $0.asset.duration >= 180) }
                .sorted { $0.bytes > $1.bytes }
            let videoDupes = Self.groupVideos(videoAssets, cancel: cancel)
            return (groups: groups, videos: largeVideos, videoGroups: videoDupes)
        }.value

        if cancel.isCancelled {
            phase = .idle
            progressText = ""
            return
        }

        var sizes = analysis.sizes
        for group in grouped.groups.exact + grouped.groups.similar + grouped.videoGroups {
            for (id, bytes) in group.memberSizes { sizes[id] = bytes }
        }
        for video in grouped.videos { sizes[video.asset.localIdentifier] = video.bytes }
        for item in analysis.blurry { sizes[item.asset.localIdentifier] = item.bytes }

        sizeByID = sizes
        exactGroups = grouped.groups.exact.map(\.group)
        similarGroups = grouped.groups.similar.map(\.group)
        videoGroups = grouped.videoGroups.map(\.group)
        screenshots = analysis.screenshots
        largeVideos = grouped.videos
        blurryPhotos = analysis.blurry.sorted { $0.bytes > $1.bytes }
        unanalyzedCount = analysis.unanalyzed
        progressText = ""
        phase = .done
    }

    /// Deletes assets through Photos; the system shows its own confirmation
    /// and the items land in Recently Deleted (recoverable for ~30 days).
    /// Space isn't actually freed until the user empties Recently Deleted, so
    /// the freed bytes are tracked as *pending*, not credited as reclaimed.
    func delete(assets: [PHAsset]) async -> Bool {
        guard !assets.isEmpty else { return true }
        let bytes = assets.reduce(Int64(0)) { $0 + self.bytes(for: $1.localIdentifier) }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            let removedIDs = Set(assets.map(\.localIdentifier))
            prune(removedIDs: removedIDs)
            pendingRecentlyDeletedBytes += bytes
            // freed: 0 — the space isn't reclaimed until Recently Deleted is
            // emptied, so it must not inflate the honest History total.
            CleanupHistory.shared.record(
                tool: "Photos",
                summary: "Sent \(assets.count) items (\(Format.bytes(bytes))) to Recently Deleted",
                freed: 0,
                items: assets.map {
                    HistoryItem(originalPath: $0.localIdentifier, trashedPath: nil, permanent: false)
                }
            )
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func prune(removedIDs: Set<String>) {
        func prune(_ groups: [PhotoDuplicateGroup]) -> [PhotoDuplicateGroup] {
            groups.compactMap { group in
                var group = group
                group.assets.removeAll { removedIDs.contains($0.localIdentifier) }
                guard group.assets.count > 1 else { return nil }
                let sizes = group.assets.map { bytes(for: $0.localIdentifier) }
                group.totalBytes = sizes.reduce(0, +)
                group.reclaimableBytes = group.totalBytes - (sizes.max() ?? 0)
                return group
            }
        }
        exactGroups = prune(exactGroups)
        similarGroups = prune(similarGroups)
        videoGroups = prune(videoGroups)
        screenshots.removeAll { removedIDs.contains($0.asset.localIdentifier) }
        largeVideos.removeAll { removedIDs.contains($0.asset.localIdentifier) }
        blurryPhotos.removeAll { removedIDs.contains($0.asset.localIdentifier) }
        for id in removedIDs { sizeByID.removeValue(forKey: id) }
    }

    // MARK: - Analysis helpers (run off the main actor)

    private struct Analysis {
        var hashes: [(index: Int, hash: UInt64)]
        var screenshots: [LargeMediaItem]
        var blurry: [LargeMediaItem]
        var sizes: [String: Int64]
        /// Only images whose pixels couldn't be loaded (iCloud-offloaded) —
        /// featureless images are skipped deliberately and not counted here.
        var unanalyzed: Int
    }

    /// Hashes every image concurrently across cores (GCD pool, not the Swift
    /// cooperative pool, because the image requests block).
    nonisolated private static func analyze(
        assets: [PHAsset],
        cancel: CancelFlag,
        onProgress: @escaping @Sendable (Int) -> Void
    ) -> Analysis {
        let lock = NSLock()
        var hashes: [(index: Int, hash: UInt64)] = []
        var screenshots: [LargeMediaItem] = []
        var blurry: [LargeMediaItem] = []
        var sizes: [String: Int64] = [:]
        var done = 0
        var notLoaded = 0

        DispatchQueue.concurrentPerform(iterations: assets.count) { index in
            // GCD workers don't drain autorelease pools while saturated;
            // without this, thousands of decoded thumbnails pile up in RAM.
            autoreleasepool {
                guard !cancel.isCancelled else { return }
                let asset = assets[index]
                let isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)
                let (hash, imageLoaded, sharpness) = Self.hash(for: asset)
                var screenshot: LargeMediaItem?
                if isScreenshot {
                    screenshot = LargeMediaItem(asset: asset, bytes: Self.estimatedBytes(of: asset))
                }
                // Flag blurry only for real photos (not screenshots), and
                // never for tiny thumbnails where the metric is unreliable.
                var blurryItem: LargeMediaItem?
                if !isScreenshot, let sharpness, sharpness < blurThreshold,
                   asset.pixelWidth >= 512, asset.pixelHeight >= 512 {
                    blurryItem = LargeMediaItem(asset: asset, bytes: Self.estimatedBytes(of: asset))
                }
                lock.lock()
                if let hash { hashes.append((index, hash)) }
                if !imageLoaded { notLoaded += 1 }
                if let screenshot {
                    screenshots.append(screenshot)
                    sizes[asset.localIdentifier] = screenshot.bytes
                }
                if let blurryItem {
                    blurry.append(blurryItem)
                    sizes[asset.localIdentifier] = blurryItem.bytes
                }
                done += 1
                let count = done
                lock.unlock()
                if count % 100 == 0 || count == assets.count {
                    onProgress(count)
                }
            }
        }

        hashes.sort { $0.index < $1.index }
        screenshots.sort { $0.bytes > $1.bytes }
        return Analysis(
            hashes: hashes,
            screenshots: screenshots,
            blurry: blurry,
            sizes: sizes,
            unanalyzed: notLoaded
        )
    }

    /// `imageLoaded` distinguishes "no local pixels" (iCloud-offloaded) from
    /// a deliberate featureless-image skip. `sharpness` is the blur metric.
    nonisolated private static func hash(
        for asset: PHAsset
    ) -> (hash: UInt64?, imageLoaded: Bool, sharpness: Double?) {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        var result: UInt64?
        var sharpness: Double?
        var loaded = false
        PHImageManager.default().requestImage(
            for: asset,
            targetSize: CGSize(width: 64, height: 64),
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            guard let image else { return }
#if canImport(UIKit)
            let cgImage = image.cgImage
#else
            let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
#endif
            if let cgImage {
                loaded = true
                result = PerceptualHash.dHash(cgImage)
                sharpness = PerceptualHash.sharpness(cgImage)
            }
        }
        return (result, loaded, sharpness)
    }

    /// Groups videos whose poster frames hash identically and whose duration
    /// and dimensions match — re-downloaded/AirDropped copies waste more per
    /// item than photo dupes but are otherwise only listed as "large".
    nonisolated private static func groupVideos(
        _ assets: [PHAsset], cancel: CancelFlag
    ) -> [SizedGroup] {
        guard assets.count > 1 else { return [] }
        // Key: poster dHash + rounded duration + dimensions. Only videos that
        // agree on all three are called duplicates.
        var byKey: [String: [Int]] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: assets.count) { index in
            autoreleasepool {
                guard !cancel.isCancelled else { return }
                let asset = assets[index]
                let (hash, loaded, _) = Self.hash(for: asset)
                guard loaded, let hash else { return }
                let key = "\(hash)-\(Int(asset.duration.rounded()))-\(asset.pixelWidth)x\(asset.pixelHeight)"
                lock.lock(); byKey[key, default: []].append(index); lock.unlock()
            }
        }
        var groups: [SizedGroup] = []
        for key in byKey.keys.sorted() {
            let indices = byKey[key]!
            guard indices.count > 1 else { continue }
            groups.append(makeGroup(indices: indices, assets: assets, isExact: true))
        }
        return groups.sorted { $0.group.reclaimableBytes > $1.group.reclaimableBytes }
    }

    nonisolated static func estimatedBytes(of asset: PHAsset) -> Int64 {
        PHAssetResource.assetResources(for: asset)
            .compactMap { ($0.value(forKey: "fileSize") as? NSNumber)?.int64Value }
            .max() ?? 0
    }

    struct SizedGroup {
        var group: PhotoDuplicateGroup
        var memberSizes: [(String, Int64)]
    }

    nonisolated private static func group(
        hashes: [(index: Int, hash: UInt64)],
        assets: [PHAsset]
    ) -> (exact: [SizedGroup], similar: [SizedGroup]) {
        var byHash: [UInt64: [Int]] = [:]
        for entry in hashes {
            byHash[entry.hash, default: []].append(entry.index)
        }

        // Exact: identical dHash corroborated by identical pixel dimensions
        // and identical original file size. Hash-equal assets that fail
        // corroboration fall through to "similar", the honest label.
        var exact: [SizedGroup] = []
        var leftoverForSimilar: [(hash: UInt64, index: Int)] = []
        // Sorted iteration keeps grouping deterministic across rescans.
        for hash in byHash.keys.sorted() {
            let indices = byHash[hash]!
            guard indices.count > 1 else {
                leftoverForSimilar.append((hash, indices[0]))
                continue
            }
            var byIdentity: [String: [Int]] = [:]
            for index in indices {
                let asset = assets[index]
                let bytes = estimatedBytes(of: asset)
                // Zero means "size unknown" (offloaded original) — that's no
                // corroboration, so the honest label is "similar".
                guard bytes > 0 else {
                    leftoverForSimilar.append((hash, index))
                    continue
                }
                let key = "\(asset.pixelWidth)x\(asset.pixelHeight)-\(bytes)"
                byIdentity[key, default: []].append(index)
            }
            for key in byIdentity.keys.sorted() {
                let members = byIdentity[key]!
                if members.count > 1 {
                    exact.append(makeGroup(indices: members, assets: assets, isExact: true))
                } else {
                    leftoverForSimilar.append((hash, members[0]))
                }
            }
        }

        // Similar: greedy clustering by Hamming distance to representatives.
        var representatives: [(hash: UInt64, members: [Int])] = []
        for entry in leftoverForSimilar {
            if let match = representatives.firstIndex(where: {
                PerceptualHash.hammingDistance($0.hash, entry.hash) <= similarityThreshold
            }) {
                representatives[match].members.append(entry.index)
            } else {
                representatives.append((entry.hash, [entry.index]))
            }
        }
        let similar = representatives
            .filter { $0.members.count > 1 }
            .map { makeGroup(indices: $0.members, assets: assets, isExact: false) }

        let bySize: (SizedGroup, SizedGroup) -> Bool = {
            $0.group.reclaimableBytes > $1.group.reclaimableBytes
        }
        return (exact.sorted(by: bySize), similar.sorted(by: bySize))
    }

    nonisolated private static func makeGroup(
        indices: [Int], assets: [PHAsset], isExact: Bool
    ) -> SizedGroup {
        let members = indices.map { assets[$0] }
        let memberSizes = members.map { ($0.localIdentifier, estimatedBytes(of: $0)) }
        let sizes = memberSizes.map(\.1)
        let total = sizes.reduce(0, +)
        return SizedGroup(
            group: PhotoDuplicateGroup(
                assets: members,
                isExact: isExact,
                totalBytes: total,
                reclaimableBytes: total - (sizes.max() ?? 0)
            ),
            memberSizes: memberSizes
        )
    }
}
