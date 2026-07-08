import SwiftUI

/// "Where did my space go?" — a segmented bar + legend of storage by category.
/// Reused on the Overview of both platforms.
struct StorageBreakdownCard: View {
    var scanner: StorageCategoryScanner

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Eyebrow(text: "Where your space went")
                    Spacer()
                    if scanner.scanning {
                        ProgressView().controlSize(.small)
                    } else if !scanner.categories.isEmpty {
                        Button("Rescan") { Task { await scanner.scan() } }
                            .font(.caption)
                    }
                }

                if scanner.categories.isEmpty && !scanner.scanning {
                    Button {
                        Task { await scanner.scan() }
                    } label: {
                        Label("Analyze storage", systemImage: "chart.pie")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                } else if scanner.scanning {
                    Text(scanner.progressText.isEmpty ? "Measuring…" : scanner.progressText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    SegmentBar(
                        segments: scanner.categories.map {
                            .init(label: $0.name, value: Double($0.bytes), color: color(for: $0))
                        },
                        total: Double(max(scanner.used, scanner.categories.map(\.bytes).reduce(0,+)))
                    )
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(scanner.categories) { cat in
                            HStack(spacing: 8) {
                                Image(systemName: cat.icon)
                                    .font(.caption)
                                    .foregroundStyle(color(for: cat))
                                    .frame(width: 16)
                                Text(cat.name).font(.caption)
                                Spacer(minLength: 4)
                                Text(Format.bytes(cat.bytes))
                                    .font(.caption.weight(.medium))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
#if os(macOS)
                    if !scanner.fullDiskAccess {
                        FullDiskAccessBanner()
                    }
                    Text("\"System & other\" also holds macOS itself and anything not broken out above.")
                        .font(.caption2).foregroundStyle(.tertiary)
#endif
#if os(iOS)
                    if scanner.offloadedFraction > 0.01 {
                        Text("\(Format.percent(scanner.offloadedFraction)) of your photos are optimized to iCloud — their full size lives in the cloud, not on the device.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
#endif
                }
            }
        }
    }

    private func color(for cat: StorageCategory) -> Color {
        if cat.hue == 0 { return .gray.opacity(0.55) }
        return Color(hue: cat.hue, saturation: 0.55, brightness: 0.75)
    }
}
