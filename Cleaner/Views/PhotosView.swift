import SwiftUI
import Photos

struct PhotosView: View {
    @Environment(PhotoScanner.self) private var scanner
    @State private var selected = Set<String>()
    @State private var confirmingDelete = false

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                EmptyState(
                    icon: "photo.on.rectangle.angled",
                    title: "Find duplicate photos",
                    message: "Cleaner compares every photo visually to catch exact copies and near-identical shots, plus screenshots and large videos. Deleted items go to Recently Deleted for 30 days."
                )
                .overlay(alignment: .bottom) {
                    ScanButton(title: "Scan Photo Library", systemImage: "sparkle.magnifyingglass") {
                        Task { await scanner.scan() }
                    }
                    .padding(.bottom, 60)
                }
            case .denied:
                EmptyState(
                    icon: "lock.shield",
                    title: "Photos access needed",
                    message: "Allow photo access in Settings → Privacy & Security → Photos, then scan again."
                )
            case .scanning:
                VStack(spacing: 14) {
                    ProgressView(value: scanner.progress)
                        .frame(maxWidth: 320)
                    Text(scanner.progressText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done:
                results
            }
        }
        .navigationTitle("Photos")
        .toolbar {
            if scanner.phase == .done {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        selected.removeAll()
                        Task { await scanner.scan() }
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete \(selected.count) photos?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete — free \(Format.bytes(selectedBytes))", role: .destructive) {
                deleteSelected()
            }
        } message: {
            Text("They move to Recently Deleted in Photos, where they can be recovered for about 30 days.")
        }
    }

    private var hasResults: Bool {
        !scanner.exactGroups.isEmpty || !scanner.similarGroups.isEmpty
            || !scanner.screenshots.isEmpty || !scanner.largeVideos.isEmpty
    }

    private var results: some View {
        Group {
            if !hasResults {
                EmptyState(
                    icon: "checkmark.seal",
                    title: "Your library is tidy",
                    message: "No duplicates, screenshots, or oversized videos found."
                )
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !scanner.exactGroups.isEmpty {
                            groupSection(
                                title: "Exact duplicates",
                                subtitle: "Visually identical copies. The largest of each group stays unselected.",
                                groups: scanner.exactGroups
                            )
                        }
                        if !scanner.similarGroups.isEmpty {
                            groupSection(
                                title: "Similar photos",
                                subtitle: "Near-identical shots, like bursts and retakes. Review before deleting.",
                                groups: scanner.similarGroups
                            )
                        }
                        if !scanner.screenshots.isEmpty {
                            mediaSection(
                                title: "Screenshots",
                                items: scanner.screenshots
                            )
                        }
                        if !scanner.largeVideos.isEmpty {
                            mediaSection(
                                title: "Large videos (100 MB+)",
                                items: scanner.largeVideos
                            )
                        }
                    }
                    .padding()
                    .padding(.bottom, 80)
                }
                .overlay(alignment: .bottom) {
                    if !selected.isEmpty {
                        DeleteBar(
                            count: selected.count,
                            bytes: selectedBytes,
                            noun: "items"
                        ) {
                            confirmingDelete = true
                        }
                    }
                }
            }
        }
    }

    private func groupSection(title: String, subtitle: String, groups: [PhotoDuplicateGroup]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader(
                title: title,
                subtitle: subtitle,
                trailing: "Select copies"
            ) {
                for group in groups {
                    let keep = bestAsset(in: group)
                    for asset in group.assets where asset.localIdentifier != keep {
                        selected.insert(asset.localIdentifier)
                    }
                }
            }
            ForEach(groups) { group in
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(group.assets.count) photos • \(Format.bytes(group.totalBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(group.assets, id: \.localIdentifier) { asset in
                                    thumbnail(asset, keepBadge: asset.localIdentifier == bestAsset(in: group))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func mediaSection(title: String, items: [LargeMediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let total = items.map(\.bytes).reduce(0, +)
            sectionHeader(
                title: title,
                subtitle: "\(items.count) items • \(Format.bytes(total))",
                trailing: "Select all"
            ) {
                for item in items { selected.insert(item.asset.localIdentifier) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(items) { item in
                        VStack(spacing: 4) {
                            thumbnail(item.asset, keepBadge: false)
                            Text(Format.bytes(item.bytes))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func sectionHeader(
        title: String, subtitle: String, trailing: String, onTrailing: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(trailing, action: onTrailing)
                .font(.subheadline)
        }
    }

    private func thumbnail(_ asset: PHAsset, keepBadge: Bool) -> some View {
        let isSelected = selected.contains(asset.localIdentifier)
        return AssetThumbnail(asset: asset)
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isSelected ? Theme.accent : .black.opacity(0.35))
                    .padding(5)
            }
            .overlay(alignment: .bottomLeading) {
                if keepBadge {
                    Text("Best")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(4)
                }
            }
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Theme.accent, lineWidth: 3)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if isSelected {
                    selected.remove(asset.localIdentifier)
                } else {
                    selected.insert(asset.localIdentifier)
                }
            }
    }

    /// The asset worth keeping: highest resolution wins.
    private func bestAsset(in group: PhotoDuplicateGroup) -> String {
        group.assets.max { a, b in
            a.pixelWidth * a.pixelHeight < b.pixelWidth * b.pixelHeight
        }?.localIdentifier ?? ""
    }

    private var selectedAssets: [PHAsset] {
        var seen = Set<String>()
        var assets: [PHAsset] = []
        let all = scanner.exactGroups.flatMap(\.assets)
            + scanner.similarGroups.flatMap(\.assets)
            + scanner.screenshots.map(\.asset)
            + scanner.largeVideos.map(\.asset)
        for asset in all where selected.contains(asset.localIdentifier) {
            if seen.insert(asset.localIdentifier).inserted {
                assets.append(asset)
            }
        }
        return assets
    }

    private var selectedBytes: Int64 {
        selectedAssets.map(PhotoScanner.estimatedBytes(of:)).reduce(0, +)
    }

    private func deleteSelected() {
        let assets = selectedAssets
        let bytes = selectedBytes
        Task {
            if await scanner.delete(assets: assets) {
                CleanupLedger.shared.record(freed: bytes)
                selected.removeAll()
            }
        }
    }
}

/// Async-loading square thumbnail for a photo asset.
struct AssetThumbnail: View {
    let asset: PHAsset
    var side: CGFloat = 92

    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(.tertiary)
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .task(id: asset.localIdentifier) {
            image = await Self.load(asset: asset, side: side * 2)
        }
    }

    private static func load(asset: PHAsset, side: CGFloat) async -> CGImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: side, height: side),
                contentMode: .aspectFill,
                options: options
            ) { platformImage, _ in
#if canImport(UIKit)
                continuation.resume(returning: platformImage?.cgImage)
#else
                continuation.resume(
                    returning: platformImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                )
#endif
            }
        }
    }
}
