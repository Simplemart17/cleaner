import Foundation
#if os(iOS)
import Photos
#endif

struct StorageCategory: Identifiable {
    let name: String
    let icon: String
    let bytes: Int64
    /// Hue 0…1 for the view's segmented bar and legend.
    let hue: Double
    var id: String { name }
}

/// Answers "where did my space go?" with a semantic breakdown, the entry
/// point every storage tool opens with. macOS measures the real user folders;
/// iOS buckets the photo library (the only large store the sandbox exposes).
@MainActor
@Observable
final class StorageCategoryScanner {
    var categories: [StorageCategory] = []
    var total: Int64 = 0
    var used: Int64 = 0
    var scanning = false
    var progressText = ""
#if os(macOS)
    /// Without Full Disk Access, protected folders read as 0 and get folded
    /// into "System & other" — the breakdown then looks complete but isn't.
    var fullDiskAccess = true
#endif
#if os(iOS)
    var offloadedFraction: Double = 0
#endif

    private var cancelFlag: CancelFlag?

    func cancel() { cancelFlag?.cancel() }

    func scan() async {
        guard !scanning else { return }
        scanning = true
        progressText = "Measuring…"
        categories = []
        let cancel = CancelFlag()
        cancelFlag = cancel

        let snapshot = StorageSnapshot.current()
        total = snapshot?.total ?? 0
        used = snapshot?.used ?? 0

#if os(macOS)
        fullDiskAccess = FullDiskAccess.granted()
        let measured = await Task.detached(priority: .userInitiated) {
            Self.measureMac(cancel: cancel)
        }.value
        if cancel.isCancelled { scanning = false; progressText = ""; return }
        var cats = measured
        let accounted = cats.map(\.bytes).reduce(0, +)
        let systemOther = max(0, used - accounted)
        cats.append(StorageCategory(
            name: "System & other", icon: "gearshape", bytes: systemOther, hue: 0.0
        ))
        categories = cats.sorted { $0.bytes > $1.bytes }
#else
        let result = await Self.measureIOS(cancel: cancel) { text in
            self.progressText = text
        }
        if cancel.isCancelled { scanning = false; progressText = ""; return }
        offloadedFraction = result.offloadedFraction
        let accounted = result.categories.map(\.bytes).reduce(0, +)
        var cats = result.categories
        cats.append(StorageCategory(
            name: "Apps & system", icon: "gearshape", bytes: max(0, used - accounted), hue: 0.0
        ))
        categories = cats.sorted { $0.bytes > $1.bytes }
#endif
        progressText = ""
        scanning = false
    }

#if os(macOS)
    nonisolated private static func measureMac(cancel: CancelFlag) -> [StorageCategory] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        // (name, icon, hue, [paths]) — measured concurrently.
        let specs: [(name: String, icon: String, hue: Double, urls: [URL])] = [
            ("Photos", "photo", 0.10, [home.appending(path: "Pictures")]),
            ("Applications", "app.badge", 0.58, [
                URL(fileURLWithPath: "/Applications"),
                home.appending(path: "Applications"),
            ]),
            ("Documents", "doc.text", 0.72, [home.appending(path: "Documents")]),
            ("Downloads", "arrow.down.circle", 0.86, [home.appending(path: "Downloads")]),
            ("Desktop", "menubar.dock.rectangle", 0.92, [home.appending(path: "Desktop")]),
            ("Music & Movies", "music.note", 0.30, [
                home.appending(path: "Music"),
                home.appending(path: "Movies"),
            ]),
            ("Developer", "hammer", 0.45, [
                home.appending(path: "Library/Developer"),
                home.appending(path: ".gradle"),
                home.appending(path: ".npm"),
                home.appending(path: ".cargo"),
                home.appending(path: "go"),
            ]),
            ("Mail & Messages", "envelope", 0.16, [
                home.appending(path: "Library/Mail"),
                home.appending(path: "Library/Messages"),
            ]),
            ("Caches & junk", "trash", 0.05, [
                home.appending(path: "Library/Caches"),
                home.appending(path: "Library/Logs"),
            ]),
        ]

        let lock = NSLock()
        var byIndex = [Int: Int64]()
        DispatchQueue.concurrentPerform(iterations: specs.count) { index in
            guard !cancel.isCancelled else { return }
            let bytes = specs[index].urls.reduce(Int64(0)) { $0 + CacheScanner.directorySize($1) }
            lock.lock(); byIndex[index] = bytes; lock.unlock()
        }
        return specs.enumerated().compactMap { index, spec in
            let bytes = byIndex[index] ?? 0
            guard bytes > 0 else { return nil }
            return StorageCategory(name: spec.name, icon: spec.icon, bytes: bytes, hue: spec.hue)
        }
    }
#endif

#if os(iOS)
    private struct IOSResult { var categories: [StorageCategory]; var offloadedFraction: Double }

    private static func measureIOS(
        cancel: CancelFlag, progress: @escaping @MainActor (String) -> Void
    ) async -> IOSResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else {
            return IOSResult(categories: [], offloadedFraction: 0)
        }
        await progress("Measuring photo library…")
        return await Task.detached(priority: .userInitiated) {
            var photoBytes: Int64 = 0, videoBytes: Int64 = 0, shotBytes: Int64 = 0
            var offloaded = 0, totalAssets = 0

            let opts = PHFetchOptions()
            let images = PHAsset.fetchAssets(with: .image, options: opts)
            let videos = PHAsset.fetchAssets(with: .video, options: opts)
            images.enumerateObjects { asset, _, stop in
                if cancel.isCancelled { stop.pointee = true; return }
                let bytes = PhotoScanner.estimatedBytes(of: asset)
                totalAssets += 1
                if bytes == 0 { offloaded += 1 }
                if asset.mediaSubtypes.contains(.photoScreenshot) { shotBytes += bytes }
                else { photoBytes += bytes }
            }
            videos.enumerateObjects { asset, _, stop in
                if cancel.isCancelled { stop.pointee = true; return }
                totalAssets += 1
                let bytes = PhotoScanner.estimatedBytes(of: asset)
                if bytes == 0 { offloaded += 1 }
                videoBytes += bytes
            }
            let cats = [
                StorageCategory(name: "Photos", icon: "photo", bytes: photoBytes, hue: 0.10),
                StorageCategory(name: "Videos", icon: "video", bytes: videoBytes, hue: 0.58),
                StorageCategory(name: "Screenshots", icon: "camera.viewfinder", bytes: shotBytes, hue: 0.86),
            ].filter { $0.bytes > 0 }
            let frac = totalAssets > 0 ? Double(offloaded) / Double(totalAssets) : 0
            return IOSResult(categories: cats, offloadedFraction: frac)
        }.value
    }
#endif
}
