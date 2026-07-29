import SwiftUI
import Photos

/// Shrink oversized videos instead of deleting them.
struct CompressVideosSheet: View {
    let items: [LargeMediaItem]
    var scanner: PhotoScanner
    @Environment(VideoCompressor.self) private var compressor
    @Environment(\.dismiss) private var dismiss

    @State private var quality: VideoCompressor.Quality = .high1080
    @State private var replaceOriginal = true
    @State private var confirming = false

    private var totalBytes: Int64 {
        items.reduce(0) { $0 + scanner.bytes(for: $1.asset.localIdentifier) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 420)
        .confirmationDialog(
            "Compress \(items.count) video\(items.count == 1 ? "" : "s")?",
            isPresented: $confirming, titleVisibility: .visible
        ) {
            Button("Compress", role: .destructive) { start() }
        } message: {
            Text(replaceOriginal
                ? "A smaller copy is added to your library first; only then does the original move to Recently Deleted, where you can still recover it."
                : "A smaller copy is added to your library. The originals are kept, so this uses more space until you remove them yourself.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Compress videos").font(.title3.weight(.semibold))
            Text("\(items.count) selected • \(Format.bytes(totalBytes)) today")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Quality").font(.subheadline.weight(.medium))
                    ForEach(VideoCompressor.Quality.allCases) { option in
                        Button {
                            quality = option
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: quality == option ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(quality == option ? Theme.accent : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.title)
                                    Text(option.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Toggle("Move originals to Recently Deleted after compressing", isOn: $replaceOriginal)
                    .font(.subheadline)

                if !replaceOriginal {
                    Label("Keeping the originals means your library grows until you delete them yourself.",
                          systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if compressor.running {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: compressor.progress)
                        Text(compressor.statusText)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if !compressor.outcomes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(compressor.statusText, systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(Theme.accent)
                        Text("Space is reclaimed once you empty Recently Deleted in Photos.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let error = compressor.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
        }
    }

    private var footer: some View {
        HStack {
            Button(compressor.outcomes.isEmpty ? "Cancel" : "Done") {
                if compressor.running { compressor.cancel() } else { dismiss() }
            }
            Spacer()
            Button {
                confirming = true
            } label: {
                Text(compressor.running ? "Compressing…" : "Compress \(items.count) video\(items.count == 1 ? "" : "s")")
                    .font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(compressor.running || items.isEmpty)
        }
        .padding(14)
    }

    private func start() {
        Task {
            await compressor.compress(
                items: items,
                quality: quality,
                replaceOriginal: replaceOriginal,
                knownBytes: { scanner.bytes(for: $0) }
            )
            if replaceOriginal {
                // Refresh so the compressed originals leave the results list.
                await scanner.scan()
            }
        }
    }
}
