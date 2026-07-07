#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

/// Squarified treemap layout (Bruls, Huizing, van Wijk) — keeps tiles close
/// to square so area comparisons stay readable.
enum Treemap {
    static func layout(sizes: [Int64], in rect: CGRect) -> [CGRect] {
        let total = sizes.reduce(Int64(0), +)
        guard total > 0, rect.width > 1, rect.height > 1 else {
            return sizes.map { _ in .zero }
        }
        let scale = Double(rect.width * rect.height) / Double(total)
        let areas = sizes.map { Double($0) * scale }

        var result = [CGRect](repeating: .zero, count: areas.count)
        var remaining = rect
        var row: [Int] = []
        var index = 0

        func worstRatio(_ indices: [Int], side: Double) -> Double {
            let sum = indices.reduce(0.0) { $0 + areas[$1] }
            guard sum > 0, side > 0 else { return .infinity }
            let largest = indices.map { areas[$0] }.max() ?? 0
            let smallest = indices.map { areas[$0] }.min() ?? 0
            guard smallest > 0 else { return .infinity }
            let sideSquared = side * side
            return max(sideSquared * largest / (sum * sum), (sum * sum) / (sideSquared * smallest))
        }

        func placeRow(_ indices: [Int]) {
            let sum = indices.reduce(0.0) { $0 + areas[$1] }
            guard sum > 0 else { return }
            if remaining.width >= remaining.height {
                let stripWidth = CGFloat(sum) / remaining.height
                var y = remaining.minY
                for i in indices {
                    let height = stripWidth > 0 ? CGFloat(areas[i]) / stripWidth : 0
                    result[i] = CGRect(x: remaining.minX, y: y, width: stripWidth, height: height)
                    y += height
                }
                remaining.origin.x += stripWidth
                remaining.size.width -= stripWidth
            } else {
                let stripHeight = CGFloat(sum) / remaining.width
                var x = remaining.minX
                for i in indices {
                    let width = stripHeight > 0 ? CGFloat(areas[i]) / stripHeight : 0
                    result[i] = CGRect(x: x, y: remaining.minY, width: width, height: stripHeight)
                    x += width
                }
                remaining.origin.y += stripHeight
                remaining.size.height -= stripHeight
            }
        }

        while index < areas.count {
            if row.isEmpty {
                row = [index]
                index += 1
                continue
            }
            let side = Double(min(remaining.width, remaining.height))
            if worstRatio(row + [index], side: side) <= worstRatio(row, side: side) {
                row.append(index)
                index += 1
            } else {
                placeRow(row)
                row = []
            }
        }
        placeRow(row)
        return result
    }
}

struct StorageMapView: View {
    @Environment(DiskMapScanner.self) private var scanner
    @State private var pickingFolder = false
    /// Zoom path from the scanned root down to the directory on screen.
    @State private var path: [DiskNode] = []
    @State private var selectedNode: DiskNode?
    @State private var nodeToTrash: DiskNode?
    @State private var trashError: String?
    /// Bumped after deletions so the map relays out mutated nodes.
    @State private var version = 0

    /// Folders whose loss would break the account — never deletable here.
    private static let protectedPaths: Set<String> = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.path,
            home.appending(path: "Library").path,
            home.appending(path: "Library/Application Support").path,
            home.appending(path: "Desktop").path,
            home.appending(path: "Documents").path,
        ]
    }()

    private func isProtected(_ node: DiskNode) -> Bool {
        Self.protectedPaths.contains(node.url.path)
    }

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                EmptyState(
                    icon: "square.grid.3x3.topleft.filled",
                    title: "See where the space went",
                    message: "Every file and folder drawn to scale — the big rectangles are your big problems. Click a folder to zoom in. macOS may ask permission for Desktop, Documents, and Downloads on the first scan."
                ) {
                    HStack(spacing: 12) {
                        ScanButton(title: "Map Home Folder", systemImage: "house") {
                            Task {
                                await scanner.scan(
                                    folder: FileManager.default.homeDirectoryForCurrentUser
                                )
                                path = []
                            }
                        }
                        Button("Choose Folder…") { pickingFolder = true }
                            .controlSize(.large)
                    }
                }
            case .scanning:
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Measured \(scanner.filesSeen.formatted()) files • \(Format.bytes(scanner.bytesSeen))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Button("Cancel") { scanner.cancel() }
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                if let root = scanner.root {
                    map(root: root)
                }
            }
        }
        .navigationTitle("Storage Map")
        .toolbar {
            if scanner.phase == .done {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        if let root = scanner.root {
                            let url = root.url
                            path = []
                            selectedNode = nil
                            Task { await scanner.scan(folder: url) }
                        }
                    }
                }
                ToolbarItem(placement: .automatic) {
                    Button("Choose Folder…", systemImage: "folder.badge.gearshape") {
                        pickingFolder = true
                    }
                }
            }
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result {
                path = []
                selectedNode = nil
                Task { await scanner.scan(folder: url) }
            }
        }
        .confirmationDialog(
            "Move \(nodeToTrash?.name ?? "") to the Trash?",
            isPresented: Binding(
                get: { nodeToTrash != nil },
                set: { if !$0 { nodeToTrash = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Move to Trash — free \(Format.bytes(nodeToTrash?.size ?? 0))", role: .destructive) {
                if let node = nodeToTrash { trash(node) }
                nodeToTrash = nil
            }
        } message: {
            if let node = nodeToTrash {
                Text(node.isDirectory
                    ? "\(node.url.path)\nEverything inside this folder moves to the Trash."
                    : node.url.path)
            }
        }
        .alert("Couldn't move to the Trash", isPresented: Binding(
            get: { trashError != nil },
            set: { if !$0 { trashError = nil } }
        )) {
            Button("OK") { trashError = nil }
        } message: {
            Text(trashError ?? "")
        }
    }

    private var current: DiskNode? { path.last ?? scanner.root }

    private func map(root: DiskNode) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            breadcrumbBar(root: root)
            if !scanner.fullDiskAccess {
                FullDiskAccessBanner()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
            }
            Divider()
            GeometryReader { proxy in
                let nodes = displayedNodes
                let rects = Treemap.layout(
                    sizes: nodes.map(\.size),
                    in: CGRect(origin: .zero, size: proxy.size).insetBy(dx: 2, dy: 2)
                )
                ZStack(alignment: .topLeading) {
                    ForEach(Array(zip(nodes, rects)), id: \.0.id) { node, rect in
                        if rect.width > 3, rect.height > 3 {
                            tile(node, rect: rect)
                        }
                    }
                }
            }
            .id(version)
            if let selectedNode {
                selectionBar(selectedNode)
            }
        }
    }

    private var displayedNodes: [DiskNode] {
        (current?.children ?? []).filter { $0.size > 0 }
    }

    private func breadcrumbBar(root: DiskNode) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                crumb(root, isLast: path.isEmpty) {
                    path = []
                    selectedNode = nil
                }
                ForEach(Array(path.enumerated()), id: \.element.id) { index, node in
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    crumb(node, isLast: index == path.count - 1) {
                        path = Array(path.prefix(index + 1))
                        selectedNode = nil
                    }
                }
                Spacer()
                Text("\(displayedNodes.count) items • \(Format.bytes(current?.size ?? 0))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func crumb(_ node: DiskNode, isLast: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(node.name)
                .font(.subheadline.weight(isLast ? .semibold : .regular))
                .foregroundStyle(isLast ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }

    private func tile(_ node: DiskNode, rect: CGRect) -> some View {
        let inset = rect.insetBy(dx: 1, dy: 1)
        let isSelected = selectedNode?.id == node.id
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(color(for: node))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(.white, lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if inset.width > 64, inset.height > 30 {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(node.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text(Format.bytes(node.size))
                            .font(.caption2)
                            .opacity(0.75)
                    }
                    .foregroundStyle(.white)
                    .padding(5)
                }
            }
            .frame(width: inset.width, height: inset.height)
            .position(x: inset.midX, y: inset.midY)
            .help("\(node.name) — \(Format.bytes(node.size))")
            .onTapGesture {
                if node.isDirectory, !node.children.isEmpty {
                    path.append(node)
                    selectedNode = nil
                } else if !node.isAggregate {
                    selectedNode = node
                }
            }
            .contextMenu {
                if !node.isAggregate {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([node.url])
                    }
                    if !isProtected(node) {
                        Button("Move to Trash", role: .destructive) {
                            nodeToTrash = node
                        }
                    }
                }
            }
    }

    private func selectionBar(_ node: DiskNode) -> some View {
        HStack(spacing: 12) {
            Image(systemName: node.isDirectory ? "folder.fill" : "doc.fill")
                .foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.name).font(.subheadline.weight(.medium))
                Text(node.url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(Format.bytes(node.size))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([node.url])
            }
            if !isProtected(node) {
                Button("Move to Trash", role: .destructive) {
                    nodeToTrash = node
                }
            }
        }
        .padding(10)
        .background(.bar)
    }

    /// Stable per-name hue in the app's teal-to-indigo family; folders read
    /// deeper, files lighter.
    private func color(for node: DiskNode) -> Color {
        if node.isAggregate {
            return Color(white: 0.5).opacity(0.35)
        }
        var hash: UInt64 = 5381
        for byte in node.name.utf8 {
            hash = hash &* 33 &+ UInt64(byte)
        }
        let hue = 0.40 + Double(hash % 256) / 256.0 * 0.25
        return node.isDirectory
            ? Color(hue: hue, saturation: 0.52, brightness: 0.66)
            : Color(hue: hue, saturation: 0.30, brightness: 0.80)
    }

    private func trash(_ node: DiskNode) {
        guard !isProtected(node) else {
            trashError = "\(node.name) is a system-critical folder — Cleaner won't delete it. Zoom in and remove specific items instead."
            return
        }
        Task {
            // Trashing a large tree can take seconds — keep it off the
            // main thread.
            let url = node.url
            let error: String? = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let error {
                trashError = "\(node.name): \(error)"
                return
            }
            CleanupLedger.shared.record(freed: node.size)
            current?.children.removeAll { $0.id == node.id }
            scanner.root?.size -= node.size
            for ancestor in path {
                ancestor.size -= node.size
            }
            if selectedNode?.id == node.id {
                selectedNode = nil
            }
            version += 1
        }
    }
}
#endif
