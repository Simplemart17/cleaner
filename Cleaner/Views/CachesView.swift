#if os(macOS)
import SwiftUI

struct CachesView: View {
    @Environment(CacheScanner.self) private var scanner
    @State private var selected = Set<URL>()
    @State private var confirmingClean = false

    var body: some View {
        Group {
            if scanner.scanning {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Measuring caches, logs, and developer junk…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if scanner.entries.isEmpty {
                EmptyState(
                    icon: "trash.slash",
                    title: "Find reclaimable junk",
                    message: "Cleaner measures app caches, logs, Xcode build products, old device backups, and the Trash. Caches are rebuilt by apps automatically — quit heavy apps before cleaning."
                ) {
                    VStack(spacing: 12) {
                        ScanButton(title: "Scan for Junk", systemImage: "sparkle.magnifyingglass") {
                            Task { await scanner.scan() }
                        }
                        if !scanner.fullDiskAccess {
                            FullDiskAccessBanner()
                                .frame(maxWidth: 520)
                        }
                    }
                }
            } else {
                results
            }
        }
        .navigationTitle("Caches & Junk")
        .toolbar {
            if !scanner.entries.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        selected.removeAll()
                        Task { await scanner.scan() }
                    }
                }
            }
        }
        .confirmationDialog(
            "Remove \(selected.count) items?",
            isPresented: $confirmingClean,
            titleVisibility: .visible
        ) {
            Button("Remove — free \(Format.bytes(selectedBytes))", role: .destructive) {
                cleanSelected()
            }
        } message: {
            Text("Cache and log folders go to the Trash. Emptying the Trash itself is permanent.")
        }
        .alert("Some items couldn't be removed", isPresented: errorBinding) {
            Button("OK") { scanner.lastError = nil }
        } message: {
            Text(scanner.lastError ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { scanner.lastError != nil },
            set: { if !$0 { scanner.lastError = nil } }
        )
    }

    private var results: some View {
        let grouped = Dictionary(grouping: scanner.entries, by: \.category)
        let categoryOrder = ["Trash", "Device backups", "Developer", "Xcode", "App caches", "Logs"]
        return List {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        MetricText(value: Format.bytes(scanner.totalBytes), size: 28)
                        Text("reclaimable across \(scanner.entries.count) locations")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if scanner.cleaning {
                        ProgressView().controlSize(.small)
                    }
                    Button("Select all") {
                        selected = Set(scanner.entries.map(\.id))
                    }
                    .font(.subheadline)
                }
                .padding(.vertical, 4)
                if !scanner.fullDiskAccess {
                    FullDiskAccessBanner()
                }
            }
            ForEach(categoryOrder, id: \.self) { category in
                if let entries = grouped[category] {
                    Section(category) {
                        ForEach(entries) { entry in
                            row(entry)
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty {
                DeleteBar(
                    count: selected.count,
                    bytes: selectedBytes,
                    noun: "items",
                    verb: "Remove"
                ) {
                    confirmingClean = true
                }
                .disabled(scanner.cleaning)
            }
        }
    }

    private func row(_ entry: CacheEntry) -> some View {
        let isSelected = selected.contains(entry.id)
        return HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                Text(entry.url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(Format.bytes(entry.bytes))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                selected.remove(entry.id)
            } else {
                selected.insert(entry.id)
            }
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([entry.url])
            }
        }
    }

    private var selectedBytes: Int64 {
        scanner.entries.filter { selected.contains($0.id) }.map(\.bytes).reduce(0, +)
    }

    private func cleanSelected() {
        let entries = scanner.entries.filter { selected.contains($0.id) }
        Task {
            guard let freed = await scanner.clean(entries) else { return }
            CleanupLedger.shared.record(freed: freed)
            selected.removeAll()
        }
    }
}
#endif
