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

    func scan(folder: URL) async {
        guard phase != .scanning else { return }
        phase = .scanning
        root = nil
        filesSeen = 0
        bytesSeen = 0

        let tree = await Task.detached(priority: .userInitiated) {
            let box = ProgressBox()
            return Self.buildTree(at: folder, box: box) { files, bytes in
                Task { @MainActor [weak self] in
                    self?.filesSeen = files
                    self?.bytesSeen = bytes
                }
            }
        }.value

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
        report: @escaping (Int, Int64) -> Void
    ) -> (node: DiskNode, fileCount: Int) {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey,
            .totalFileAllocatedSizeKey, .fileSizeKey,
        ]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(keys), options: []
        )) ?? []

        var nodes: [DiskNode] = []
        var total: Int64 = 0
        var fileCount = 0

        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: keys),
                  values.isSymbolicLink != true else { continue }
            if values.isDirectory == true {
                let subtree = buildTree(at: entry, box: box, report: report)
                if values.isPackage == true {
                    // Apps and other bundles read as one item, not a folder.
                    subtree.node.children = []
                }
                total += subtree.node.size
                fileCount += subtree.fileCount
                nodes.append(subtree.node)
            } else {
                let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
                total += size
                fileCount += 1
                box.files += 1
                box.bytes += size
                if box.files % 5000 == 0 {
                    report(box.files, box.bytes)
                }
                nodes.append(DiskNode(
                    url: entry, name: entry.lastPathComponent, size: size, isDirectory: false
                ))
            }
        }

        nodes.sort { $0.size > $1.size }
        if nodes.count > childLimit {
            let tail = nodes[childLimit...]
            let tailSize = tail.map(\.size).reduce(0, +)
            nodes = Array(nodes[..<childLimit])
            if tailSize > 0 {
                nodes.append(DiskNode(
                    url: url,
                    name: "\(tail.count) smaller items",
                    size: tailSize,
                    isDirectory: false,
                    isAggregate: true
                ))
            }
        }

        let node = DiskNode(url: url, name: url.lastPathComponent, size: total, isDirectory: true)
        node.children = nodes
        return (node, fileCount)
    }
}
#endif
