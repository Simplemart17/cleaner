#if os(macOS)
import Foundation

/// One file or folder in the storage map tree.
final class DiskNode: Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    var size: Int64
    let isDirectory: Bool
    /// A synthetic "n smaller items" node that stands in for the long tail.
    let isAggregate: Bool
    var children: [DiskNode] = []

    init(url: URL, name: String, size: Int64, isDirectory: Bool, isAggregate: Bool = false) {
        self.url = url
        self.name = name
        self.size = size
        self.isDirectory = isDirectory
        self.isAggregate = isAggregate
    }
}

/// Builds a size-aggregated tree of a folder for the treemap. Bundles count
/// as single items; per directory only the 40 largest children are kept and
/// the rest are folded into one aggregate node to bound memory.
@MainActor
@Observable
final class DiskMapScanner {
    enum Phase: Equatable {
        case idle
        case scanning
        case done
    }

    var phase: Phase = .idle
    var root: DiskNode?
    var filesSeen = 0
    var bytesSeen: Int64 = 0
    var fullDiskAccess = true

    private var cancelFlag: CancelFlag?

    func cancel() {
        cancelFlag?.cancel()
    }

    func scan(folder: URL) async {
        guard phase != .scanning else { return }
        phase = .scanning
        root = nil
        filesSeen = 0
        bytesSeen = 0
        fullDiskAccess = FullDiskAccess.granted()
        let cancel = CancelFlag()
        cancelFlag = cancel

        let tree = await Task.detached(priority: .userInitiated) {
            let box = ProgressBox()
            return Self.buildTree(at: folder, box: box, cancel: cancel) { files, bytes in
                Task { @MainActor [weak self] in
                    guard let self, self.phase == .scanning else { return }
                    self.filesSeen = max(self.filesSeen, files)
                    self.bytesSeen = max(self.bytesSeen, bytes)
                }
            }
        }.value

        if cancel.isCancelled {
            phase = .idle
            return
        }
        filesSeen = tree.fileCount
        bytesSeen = tree.node.size
        root = tree.node
        phase = .done
    }

    // MARK: - Tree building (runs off the main actor)

    private final class ProgressBox {
        var files = 0
        var bytes: Int64 = 0
    }

    nonisolated private static let childLimit = 40

    nonisolated private static func buildTree(
        at url: URL,
        box: ProgressBox,
        cancel: CancelFlag,
        report: @escaping (Int, Int64) -> Void
    ) -> (node: DiskNode, fileCount: Int) {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
            .totalFileAllocatedSizeKey, .fileSizeKey,
        ]
        let node = DiskNode(url: url, name: url.lastPathComponent, size: 0, isDirectory: true)
        if cancel.isCancelled { return (node, 0) }
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(keys), options: []
        )) ?? []

        var directories: [DiskNode] = []
        // Files stay lightweight tuples until we know which survive the cut —
        // materializing a class per file costs real memory on 500k-file scans.
        var fileEntries: [(url: URL, size: Int64)] = []
        var total: Int64 = 0
        var fileCount = 0

        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                let subtree = buildTree(at: entry, box: box, cancel: cancel, report: report)
                if values.isPackage == true {
                    // Apps and other bundles read as one item, not a folder.
                    subtree.node.children = []
                }
                total += subtree.node.size
                fileCount += subtree.fileCount
                directories.append(subtree.node)
            } else {
                let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                total += size
                fileCount += 1
                box.files += 1
                box.bytes += size
                if box.files % 512 == 0 {
                    report(box.files, box.bytes)
                }
                fileEntries.append((entry, size))
            }
        }

        fileEntries.sort { $0.size > $1.size }
        var nodes = directories
        nodes.reserveCapacity(directories.count + min(fileEntries.count, childLimit) + 1)
        for file in fileEntries.prefix(childLimit) {
            nodes.append(DiskNode(
                url: file.url, name: file.url.lastPathComponent,
                size: file.size, isDirectory: false
            ))
        }
        let droppedFiles = fileEntries.dropFirst(childLimit)
        var aggregateSize = droppedFiles.reduce(Int64(0)) { $0 + $1.size }
        var aggregateCount = droppedFiles.count

        nodes.sort { $0.size > $1.size }
        if nodes.count > childLimit {
            let tail = nodes[childLimit...]
            aggregateSize += tail.map(\.size).reduce(0, +)
            aggregateCount += tail.count
            nodes = Array(nodes[..<childLimit])
        }
        if aggregateSize > 0 {
            nodes.append(DiskNode(
                url: url,
                name: "\(aggregateCount) smaller items",
                size: aggregateSize,
                isDirectory: false,
                isAggregate: true
            ))
            // The treemap layout expects descending sizes; the aggregate can
            // outweigh kept items, so restore the invariant.
            nodes.sort { $0.size > $1.size }
        }

        node.size = total
        node.children = nodes
        return (node, fileCount)
    }
}
#endif
