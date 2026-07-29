import SwiftUI

struct DashboardView: View {
    @Binding var selection: AppSection?
    @Environment(PhotoScanner.self) private var photoScanner
    @Environment(FileScanner.self) private var fileScanner
    @Environment(StorageCategoryScanner.self) private var storageCategory
#if os(macOS)
    @Environment(CacheScanner.self) private var cacheScanner
#endif

    @State private var storage = StorageSnapshot.current()
#if os(macOS)
    @State private var memory = SystemStats.memorySnapshot()
#endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                heroCard
                StorageTrendCard()
                StorageBreakdownCard(scanner: storageCategory)
#if os(macOS)
                memoryCard
#endif
                recommendationsCard
                toolGrid
            }
            .padding()
        }
        .navigationTitle("Overview")
        // .task cancels when the view disappears — no background refreshing
        // while another section is open.
        .task {
            while !Task.isCancelled {
                storage = StorageSnapshot.current()
#if os(macOS)
                memory = SystemStats.memorySnapshot()
#endif
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Storage hero

    private var heroCard: some View {
        Card {
            HStack(spacing: 24) {
                ZStack {
                    RingGauge(fraction: storage?.fractionAvailable ?? 0)
                    VStack(spacing: 2) {
                        MetricText(value: Format.percent(storage?.fractionAvailable ?? 0), size: 26)
                        Text("free").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 120, height: 120)

                VStack(alignment: .leading, spacing: 10) {
                    Eyebrow(text: "Storage")
                    if let storage {
                        MetricText(value: Format.bytes(storage.available))
                        Text("available of \(Format.bytes(storage.total))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if storage.fractionAvailable < 0.10 {
                            Label("Storage is almost full", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                    } else {
                        Text("Storage information is unavailable.")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
        }
    }

#if os(macOS)
    private var memoryCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Eyebrow(text: "Memory")
                    Spacer()
                    Text(memory.pressureLabel)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Theme.pressureColor(for: memory.pressureLabel).opacity(0.15),
                            in: Capsule()
                        )
                        .foregroundStyle(Theme.pressureColor(for: memory.pressureLabel))
                }
                SegmentBar(
                    segments: [
                        .init(label: "App memory", value: Double(memory.appBytes), color: Theme.accent),
                        .init(label: "Wired", value: Double(memory.wiredBytes), color: .indigo),
                        .init(label: "Compressed", value: Double(memory.compressedBytes), color: .orange),
                    ],
                    total: Double(memory.totalBytes)
                )
                Text("\(Format.bytes(memory.usedBytes)) used of \(Format.bytes(memory.totalBytes)) • Swap \(Format.bytes(memory.swapUsedBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
#endif

    // MARK: Recommendations

    private struct Recommendation: Identifiable {
        let icon: String
        let text: String
        let destination: AppSection
        /// Derived from content, never a fresh UUID. `recommendations` is a
        /// computed property, so a generated id would differ on every body
        /// evaluation; ForEach would treat the rows as brand new each pass,
        /// rebuild them, and that rebuild would schedule another pass —
        /// pinning a core at 100% for as long as any recommendation shows.
        var id: String { "\(destination.rawValue)-\(icon)" }
    }

    private var recommendations: [Recommendation] {
        var items: [Recommendation] = []
        if let storage, storage.fractionAvailable < 0.10 {
            items.append(.init(
                icon: "externaldrive.badge.exclamationmark",
                text: "Less than 10% of storage is free. Start with large files — they free the most space fastest.",
                destination: .largeFiles
            ))
        }
        if photoScanner.reclaimableBytes > 0 {
            items.append(.init(
                icon: "photo.stack",
                text: "Duplicate photos are holding \(Format.bytes(photoScanner.reclaimableBytes)). Review and delete the copies.",
                destination: .photos
            ))
        }
        if fileScanner.wastedBytes > 0 {
            items.append(.init(
                icon: "doc.on.doc",
                text: "Duplicate files are wasting up to \(Format.bytes(fileScanner.wastedBytes)) in \(fileScanner.folderName ?? "the scanned folder").",
                destination: .duplicateFiles
            ))
        }
#if os(macOS)
        if cacheScanner.totalBytes > 1_000_000_000 {
            items.append(.init(
                icon: "trash",
                text: "Caches and junk take up \(Format.bytes(cacheScanner.totalBytes)). Apps rebuild caches when needed.",
                destination: .caches
            ))
        }
        if memory.pressureLabel != "Normal" {
            items.append(.init(
                icon: "memorychip",
                text: "Memory pressure is \(memory.pressureLabel.lowercased()). See which apps are using the most.",
                destination: .system
            ))
        }
#endif
        return items
    }

    @ViewBuilder
    private var recommendationsCard: some View {
        if !recommendations.isEmpty {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    Eyebrow(text: "Recommended")
                    ForEach(recommendations) { item in
                        Button {
                            selection = item.destination
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.icon)
                                    .font(.title3)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 28)
                                Text(item.text)
                                    .font(.subheadline)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Tools

    private var toolGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
#if os(macOS)
            toolCard(.smartScan, subtitle: "One click — clean all safe junk")
#endif
            toolCard(
                .photos, subtitle: photoScanner.phase == .done
                    ? "\(photoScanner.exactGroups.count + photoScanner.similarGroups.count) duplicate groups found"
                    : "Find duplicate and similar photos"
            )
            toolCard(
                .duplicateFiles, subtitle: fileScanner.phase == .done
                    ? "\(fileScanner.duplicateGroups.count) duplicate groups found"
                    : "Scan any folder for identical files"
            )
            toolCard(
                .largeFiles, subtitle: fileScanner.largeFiles.isEmpty
                    ? "Surface the biggest space hogs"
                    : "\(fileScanner.largeFiles.count) large files found"
            )
#if os(macOS)
            toolCard(.storageMap, subtitle: "Every file drawn to scale")
            toolCard(
                .caches, subtitle: cacheScanner.entries.isEmpty
                    ? "Caches, logs, Xcode junk, Trash"
                    : "\(Format.bytes(cacheScanner.totalBytes)) reclaimable"
            )
            toolCard(.systemData, subtitle: "Open up the opaque System Data")
            toolCard(.uninstaller, subtitle: "Remove apps and every trace of them")
            toolCard(.startupItems, subtitle: "Audit what launches at login")
            toolCard(.maintenance, subtitle: "DNS, Spotlight, and upkeep fixes")
#endif
            toolCard(.system, subtitle: "Memory, load, and heavy apps")
            toolCard(.history, subtitle: "What was cleaned — with undo")
        }
    }

    private func toolCard(_ section: AppSection, subtitle: String) -> some View {
        Button {
            selection = section
        } label: {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: section.icon)
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                    Text(section.title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true)
                        .multilineTextAlignment(.leading)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
