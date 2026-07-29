import SwiftUI
import Photos

struct PhotosView: View {
    @Environment(PhotoScanner.self) private var scanner
    @State private var selected = Set<String>()
    @State private var confirmingDelete = false
    /// Non-nil while the compression sheet is open. Holds a stable identity:
    /// minting a new one inside the sheet binding would change the item's id
    /// on every body evaluation and make SwiftUI re-present the sheet.
    @State private var compressRequest: CompressionRequest?

    /// Large videos the user has ticked, if any.
    private var selectedLargeVideos: [LargeMediaItem] {
        scanner.largeVideos.filter { selected.contains($0.asset.localIdentifier) }
    }

    var body: some View {
        Group {
            switch scanner.phase {
            case .idle:
                EmptyState(
                    icon: "photo.on.rectangle.angled",
                    title: "Find duplicate photos",
                    message: "Cleaner compares every photo visually to catch exact copies and near-identical shots, plus screenshots and large videos. Deleted items go to Recently Deleted for 30 days."
                ) {
                    ScanButton(title: "Scan Photo Library", systemImage: "sparkle.magnifyingglass") {
                        Task { await scanner.scan() }
                    }
                }
            case .denied:
                EmptyState(
                    icon: "lock.shield",
                    title: "Photos access needed",
                    message: "Allow photo access in Settings → Privacy & Security → Photos, then scan again."
                ) {
                    HStack(spacing: 12) {
                        Button("Open Settings") { openPrivacySettings() }
                            .buttonStyle(.borderedProminent)
                        Button("Try Again") {
                            Task { await scanner.scan() }
                        }
                    }
                }
            case .scanning:
                VStack(spacing: 14) {
                    ProgressView(value: scanner.progress)
                        .frame(maxWidth: 320)
                    Text(scanner.progressText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                    Button("Cancel") { scanner.cancel() }
                        .controlSize(.small)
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
            Button(
                selectedBytes > 0 ? "Delete — free \(Format.bytes(selectedBytes))" : "Delete",
                role: .destructive
            ) {
                deleteSelected()
            }
        } message: {
            Text("They move to Recently Deleted in Photos, where they can be recovered for about 30 days.")
        }
        .alert("Couldn't delete photos", isPresented: errorBinding) {
            Button("OK") { scanner.lastError = nil }
        } message: {
            Text(scanner.lastError ?? "")
        }
        .sheet(item: $compressRequest) { request in
            CompressVideosSheet(items: request.items, scanner: scanner)
        }
    }

    /// Wrapper so an array can drive `.sheet(item:)`.
    struct CompressionRequest: Identifiable {
        let id = UUID()
        let items: [LargeMediaItem]
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { scanner.lastError != nil },
            set: { if !$0 { scanner.lastError = nil } }
        )
    }

    private func openPrivacySettings() {
#if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
#else
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
#endif
    }

    /// A zero size means the original lives in iCloud, not that it's empty.
    private func sizeLabel(_ bytes: Int64) -> String {
        bytes > 0 ? Format.bytes(bytes) : "in iCloud"
    }

    private var hasResults: Bool {
        !scanner.exactGroups.isEmpty || !scanner.similarGroups.isEmpty
            || !scanner.videoGroups.isEmpty || !scanner.blurryPhotos.isEmpty
            || !scanner.screenshots.isEmpty || !scanner.largeVideos.isEmpty
    }

    private var results: some View {
        Group {
            if !hasResults {
                EmptyState(
                    icon: "checkmark.seal",
                    title: "Your library is tidy",
                    message: scanner.unanalyzedCount > 0
                        ? "No duplicates, screenshots, or oversized videos found. \(scanner.unanalyzedCount) photos couldn't be analyzed because their originals aren't downloaded from iCloud."
                        : "No duplicates, screenshots, or oversized videos found."
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        if scanner.pendingRecentlyDeletedBytes > 0 {
                            Label(
                                "\(Format.bytes(scanner.pendingRecentlyDeletedBytes)) is waiting in Recently Deleted. Open Photos → Recently Deleted and empty it to actually free that space.",
                                systemImage: "clock.badge.exclamationmark"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        if scanner.unanalyzedCount > 0 {
                            Label(
                                "\(scanner.unanalyzedCount) photos couldn't be analyzed (originals not downloaded from iCloud).",
                                systemImage: "icloud.and.arrow.down"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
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
                        if !scanner.videoGroups.isEmpty {
                            groupSection(
                                title: "Duplicate videos",
                                subtitle: "Same clip saved more than once (re-downloads, AirDrops). One copy stays unselected.",
                                groups: scanner.videoGroups
                            )
                        }
                        if !scanner.blurryPhotos.isEmpty {
                            mediaSection(
                                title: "Blurry photos",
                                items: scanner.blurryPhotos,
                                caption: "Likely out of focus — review before deleting; none are pre-selected."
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
                                items: scanner.largeVideos,
                                caption: "Compress these to keep the memory and reclaim most of the space."
                            )
                            Button {
                                compressRequest = CompressionRequest(
                                    items: selectedLargeVideos.isEmpty
                                        ? scanner.largeVideos
                                        : selectedLargeVideos
                                )
                            } label: {
                                Label(
                                    selectedLargeVideos.isEmpty
                                        ? "Compress all \(scanner.largeVideos.count) large videos…"
                                        : "Compress \(selectedLargeVideos.count) selected video\(selectedLargeVideos.count == 1 ? "" : "s")…",
                                    systemImage: "arrow.down.right.and.arrow.up.left"
                                )
                                .font(.subheadline.weight(.medium))
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding()
                }
                .safeAreaInset(edge: .bottom) {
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
                        Text("\(group.assets.count) photos • \(sizeLabel(group.totalBytes))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 10) {
                                ForEach(group.assets, id: \.localIdentifier) { asset in
                                    thumbnail(
                                        asset,
                                        keepBadge: asset.localIdentifier == bestAsset(in: group),
                                        group: group
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func mediaSection(title: String, items: [LargeMediaItem], caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let total = items.map(\.bytes).reduce(0, +)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            sectionHeader(
                title: title,
                subtitle: total > 0 ? "\(items.count) items • \(Format.bytes(total))" : "\(items.count) items",
                trailing: "Select all"
            ) {
                for item in items { selected.insert(item.asset.localIdentifier) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(items) { item in
                        VStack(spacing: 4) {
                            thumbnail(item.asset, keepBadge: false)
                            Text(sizeLabel(item.bytes))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(height: 116)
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

    private func thumbnail(
        _ asset: PHAsset, keepBadge: Bool, group: PhotoDuplicateGroup? = nil
    ) -> some View {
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
                } else if let group, group.isExact {
                    // Exact duplicates exist to dedupe, not to erase the
                    // photo entirely — one copy must stay unselected.
                    if group.assets.contains(where: {
                        $0.localIdentifier != asset.localIdentifier
                            && !selected.contains($0.localIdentifier)
                    }) {
                        selected.insert(asset.localIdentifier)
                    }
                } else {
                    selected.insert(asset.localIdentifier)
                }
            }
    }

    /// The asset worth keeping: largest on disk, ties broken by resolution —
    /// matches how reclaimable space is computed.
    private func bestAsset(in group: PhotoDuplicateGroup) -> String {
        group.assets.max { a, b in
            let bytesA = scanner.bytes(for: a.localIdentifier)
            let bytesB = scanner.bytes(for: b.localIdentifier)
            if bytesA != bytesB { return bytesA < bytesB }
            return a.pixelWidth * a.pixelHeight < b.pixelWidth * b.pixelHeight
        }?.localIdentifier ?? ""
    }

    private var selectedAssets: [PHAsset] {
        var seen = Set<String>()
        var assets: [PHAsset] = []
        let all = scanner.exactGroups.flatMap(\.assets)
            + scanner.similarGroups.flatMap(\.assets)
            + scanner.videoGroups.flatMap(\.assets)
            + scanner.screenshots.map(\.asset)
            + scanner.largeVideos.map(\.asset)
            + scanner.blurryPhotos.map(\.asset)
        for asset in all where selected.contains(asset.localIdentifier) {
            if seen.insert(asset.localIdentifier).inserted {
                assets.append(asset)
            }
        }
        return assets
    }

    /// Dictionary lookups only — no Photos-database I/O in `body`.
    private var selectedBytes: Int64 {
        selected.reduce(0) { $0 + scanner.bytes(for: $1) }
    }

    private func deleteSelected() {
        // Defense in depth: never let a stale selection erase every copy in
        // an exact-duplicate group (photo OR video — video groups are exact).
        var toDelete = selected
        for group in scanner.exactGroups + scanner.videoGroups
        where group.assets.allSatisfy({ toDelete.contains($0.localIdentifier) }) {
            toDelete.remove(bestAsset(in: group))
        }
        let assets = selectedAssets.filter { toDelete.contains($0.localIdentifier) }
        Task {
            // No CleanupLedger credit: the items only go to Recently Deleted,
            // so space isn't freed yet. PhotoScanner tracks it as pending and
            // the results banner tells the user to empty Recently Deleted.
            if await scanner.delete(assets: assets) {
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
