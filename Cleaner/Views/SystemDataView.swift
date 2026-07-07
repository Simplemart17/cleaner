#if os(macOS)
import SwiftUI

struct SystemDataView: View {
    @Environment(SystemDataScanner.self) private var scanner
    @State private var selected = Set<URL>()
    @State private var confirmingClean = false
    @State private var confirmingSnapshotDelete = false
    @State private var confirmingSnapshotThin = false
    @State private var confirmingLogErase = false

    var body: some View {
        Group {
            if scanner.scanning {
                VStack(spacing: 14) {
                    ProgressView()
                    Text(scanner.progressText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if scanner.entries.isEmpty && scanner.snapshots.isEmpty {
                EmptyState(
                    icon: "internaldrive",
                    title: "Open up System Data",
                    message: "Settings lumps snapshots, hidden app caches, logs, temp files, and VM disks into one \"System Data\" number with no way to see inside. Cleaner measures each piece, cleans what's safe, and explains the rest."
                ) {
                    VStack(spacing: 12) {
                        ScanButton(title: "Probe System Data", systemImage: "sparkle.magnifyingglass") {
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
        .navigationTitle("System Data")
        .toolbar {
            if !scanner.entries.isEmpty || !scanner.snapshots.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        selected.removeAll()
                        Task { await scanner.scan() }
                    }
                }
            }
        }
        .confirmationDialog(
            "Clean \(selected.count) items?",
            isPresented: $confirmingClean,
            titleVisibility: .visible
        ) {
            Button("Clean — free \(Format.bytes(selectedBytes))", role: .destructive) {
                cleanSelected()
            }
        } message: {
            Text("Caches are rebuilt automatically. Temp locations are cleared in place; files still in use are skipped.")
        }
        .confirmationDialog(
            "Delete all \(scanner.snapshots.count) local snapshots?",
            isPresented: $confirmingSnapshotDelete,
            titleVisibility: .visible
        ) {
            Button("Delete all snapshots", role: .destructive) {
                Task { await scanner.deleteAllSnapshots() }
            }
        } message: {
            Text(scanner.hasBackupDestination
                ? "Local snapshots are on-disk Time Machine restore points. Deleting them frees space now; your backups on the Time Machine disk are unaffected."
                : "No Time Machine backup destination is configured — these snapshots are your only restore points. Deleting them removes your ability to roll back recent file changes.")
        }
        .confirmationDialog(
            "Thin snapshots?",
            isPresented: $confirmingSnapshotThin,
            titleVisibility: .visible
        ) {
            Button("Keep newest \(SystemDataScanner.thinKeepCount), delete the rest", role: .destructive) {
                Task { await scanner.thinSnapshots() }
            }
        } message: {
            Text("Removes all but the \(SystemDataScanner.thinKeepCount) newest snapshots. Older restore points are gone permanently.")
        }
        .confirmationDialog(
            "Erase all system logs?",
            isPresented: $confirmingLogErase,
            titleVisibility: .visible
        ) {
            Button("Erase system logs", role: .destructive) {
                Task { await scanner.eraseUnifiedLogs() }
            }
        } message: {
            Text("Clears the unified logging store. Only matters if you're actively debugging something — apps and macOS keep working normally.")
        }
        .alert("Some items couldn't be cleaned", isPresented: errorBinding) {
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
        return List {
            summarySection
            snapshotSection
            ForEach(SystemDataScanner.categoryOrder, id: \.self) { category in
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
                    verb: "Clean"
                ) {
                    confirmingClean = true
                }
                .disabled(scanner.busy)
            }
        }
    }

    private var summarySection: some View {
        Section {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    MetricText(value: Format.bytes(scanner.measuredBytes), size: 28)
                    Text("of System Data accounted for • \(Format.bytes(scanner.cleanableBytes)) cleanable right here")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select all cleanable") {
                    selected = Set(scanner.entries.filter(\.cleanable).map(\.id))
                }
                .font(.subheadline)
            }
            .padding(.vertical, 4)
            if let message = scanner.lastActionMessage {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
            }
            Text("The rest of Apple's \"System Data\" number is macOS itself, swap, and space already marked purgeable — the system reclaims those on its own.")
                .font(.caption)
                .foregroundStyle(.tertiary)
            if !scanner.fullDiskAccess {
                FullDiskAccessBanner()
            }
        }
    }

    @ViewBuilder
    private var snapshotSection: some View {
        Section("Time Machine local snapshots") {
            if scanner.snapshots.isEmpty {
                Label("No local snapshots on disk right now.", systemImage: "checkmark.seal")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(scanner.snapshots.count) snapshots on disk")
                                .font(.subheadline.weight(.medium))
                            if let oldest = scanner.snapshots.first?.date,
                               let newest = scanner.snapshots.last?.date {
                                Text("\(oldest.formatted(.dateTime.day().month().hour().minute())) → \(newest.formatted(.dateTime.day().month().hour().minute()))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if scanner.busy {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Thin (keep newest \(SystemDataScanner.thinKeepCount))") {
                                confirmingSnapshotThin = true
                            }
                            Button("Delete All", role: .destructive) {
                                confirmingSnapshotDelete = true
                            }
                        }
                    }
                    Text("Hourly on-disk restore points — a top cause of huge System Data. Apple doesn't show their size until it's freed. Both actions ask for your password; space returns within a few minutes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func row(_ entry: SystemDataEntry) -> some View {
        HStack(spacing: 10) {
            if entry.cleanable {
                Image(systemName: selected.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected.contains(entry.id) ? Theme.accent : Color.secondary)
            } else {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundStyle(Color.secondary)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                if let note = entry.note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if entry.name == "Unified system logs" {
                Button("Erase system logs…") {
                    confirmingLogErase = true
                }
                .controlSize(.small)
                .disabled(scanner.busy)
            }
            Text(Format.bytes(entry.bytes))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard entry.cleanable else { return }
            if selected.contains(entry.id) {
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
        let entries = scanner.entries.filter { selected.contains($0.id) && $0.cleanable }
        Task {
            guard let freed = await scanner.clean(entries) else { return }
            CleanupLedger.shared.record(freed: freed)
            selected.removeAll()
        }
    }
}
#endif
