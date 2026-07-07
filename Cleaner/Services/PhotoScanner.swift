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
    var screenshots: [LargeMediaItem] = []
    var largeVideos: [LargeMediaItem] = []
    var lastError: String?

    var reclaimableBytes: Int64 {
        exactGroups.map(\.reclaimableBytes).reduce(0, +)
            + similarGroups.map(\.reclaimableBytes).reduce(0, +)
    }

    /// Hamming distance at or below which two dHashes count as "similar".
    private static let similarityThreshold = 6
    private static let largeVideoMinimumBytes: Int64 = 100_000_000

    func scan() async {
        guard phase != .scanning else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            phase = .denied
            return
        }

        phase = .scanning
        progress = 0
        progressText = "Fetching photo library…"
        exactGroups = []
        similarGroups = []
        screenshots = []
        largeVideos = []
        lastError = nil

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

        let total = imageAssets.count
        var hashes: [(index: Int, hash: UInt64)] = []
        var foundScreenshots: [LargeMediaItem] = []

        for (index, asset) in imageAssets.enumerated() {
            if asset.mediaSubtypes.contains(.photoScreenshot) {
                foundScreenshots.append(
                    LargeMediaItem(asset: asset, bytes: Self.estimatedBytes(of: asset))
                )
            }
            let hash = await Task.detached(priority: .userInitiated) {
                Self.hash(for: asset)
            }.value
            if let hash {
                hashes.append((index, hash))
            }
            if index % 25 == 0 || index == total - 1 {
                progress = total > 0 ? Double(index + 1) / Double(total) : 1
                progressText = "Analyzed \(index + 1) of \(total) photos"
                await Task.yield()
            }
        }

        progressText = "Grouping duplicates…"
        let (exact, similar) = Self.group(hashes: hashes, assets: imageAssets)
        exactGroups = exact
        similarGroups = similar

        progressText = "Checking videos…"
        largeVideos = videoAssets
            .map { LargeMediaItem(asset: $0, bytes: Self.estimatedBytes(of: $0)) }
            .filter { $0.bytes >= Self.largeVideoMinimumBytes }
            .sorted { $0.bytes > $1.bytes }

        screenshots = foundScreenshots
        progressText = ""
        phase = .done
    }

    /// Deletes assets through Photos; the system shows its own confirmation
    /// and the items land in Recently Deleted (recoverable for ~30 days).
    func delete(assets: [PHAsset]) async -> Bool {
        guard !assets.isEmpty else { return true }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            let removedIDs = Set(assets.map(\.localIdentifier))
            prune(removedIDs: removedIDs)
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
                let sizes = group.assets.map(Self.estimatedBytes(of:))
                group.totalBytes = sizes.reduce(0, +)
                group.reclaimableBytes = group.totalBytes - (sizes.max() ?? 0)
                return group
            }
        }
        exactGroups = prune(exactGroups)
        similarGroups = prune(similarGroups)
        screenshots.removeAll { removedIDs.contains($0.asset.localIdentifier) }
        largeVideos.removeAll { removedIDs.contains($0.asset.localIdentifier) }
    }

    // MARK: - Analysis helpers (run off the main actor)

    nonisolated private static func hash(for asset: PHAsset) -> UInt64? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .fastFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        var result: UInt64?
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
                result = PerceptualHash.dHash(cgImage)
            }
        }
        return result
    }

    nonisolated static func estimatedBytes(of asset: PHAsset) -> Int64 {
        PHAssetResource.assetResources(for: asset)
            .compactMap { ($0.value(forKey: "fileSize") as? NSNumber)?.int64Value }
            .max() ?? 0
    }

    nonisolated private static func group(
        hashes: [(index: Int, hash: UInt64)],
        assets: [PHAsset]
    ) -> (exact: [PhotoDuplicateGroup], similar: [PhotoDuplicateGroup]) {
        // Exact: identical 64-bit dHash.
        var byHash: [UInt64: [Int]] = [:]
        for entry in hashes {
            byHash[entry.hash, default: []].append(entry.index)
        }

        var exactIndices = Set<Int>()
        var exact: [PhotoDuplicateGroup] = []
        for (_, indices) in byHash where indices.count > 1 {
            exactIndices.formUnion(indices)
            exact.append(makeGroup(indices: indices, assets: assets, isExact: true))
        }

        // Similar: greedy clustering of the remaining unique hashes by
        // Hamming distance to each cluster's representative hash.
        var representatives: [(hash: UInt64, members: [Int])] = []
        for (hash, indices) in byHash {
            guard indices.count == 1, let index = indices.first,
                  !exactIndices.contains(index) else { continue }
            if let match = representatives.firstIndex(where: {
                PerceptualHash.hammingDistance($0.hash, hash) <= similarityThreshold
            }) {
                representatives[match].members.append(index)
            } else {
                representatives.append((hash, [index]))
            }
        }
        let similar = representatives
            .filter { $0.members.count > 1 }
            .map { makeGroup(indices: $0.members, assets: assets, isExact: false) }

        let sortBySize: (PhotoDuplicateGroup, PhotoDuplicateGroup) -> Bool = {
            $0.reclaimableBytes > $1.reclaimableBytes
        }
        return (exact.sorted(by: sortBySize), similar.sorted(by: sortBySize))
    }

    nonisolated private static func makeGroup(
        indices: [Int], assets: [PHAsset], isExact: Bool
    ) -> PhotoDuplicateGroup {
        let members = indices.map { assets[$0] }
        let sizes = members.map(estimatedBytes(of:))
        let total = sizes.reduce(0, +)
        return PhotoDuplicateGroup(
            assets: members,
            isExact: isExact,
            totalBytes: total,
            reclaimableBytes: total - (sizes.max() ?? 0)
        )
    }
}
