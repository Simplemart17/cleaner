import SwiftUI

/// Persisted audit log of every cleanup, with one-click "Put Back" for
/// trash-backed items — the trust layer for a delete-heavy tool.
struct HistoryView: View {
    var history = CleanupHistory.shared
    @State private var confirmingClear = false

    var body: some View {
        Group {
            if history.records.isEmpty {
                EmptyState(
                    icon: "clock.arrow.circlepath",
                    title: "No cleanups yet",
                    message: "Everything you remove with Cleaner is logged here — what, when, how much space, and where it went. Trashed items can be put back with one click."
                )
            } else {
                List {
                    Section {
                        HStack {
                            Text("\(Format.bytes(totalFreed)) freed across \(history.records.count) cleanups")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button("Clear History", role: .destructive) { confirmingClear = true }
                                .font(.caption)
                        }
                    }
                    ForEach(history.records) { record in
                        row(record)
                    }
                }
            }
        }
        .navigationTitle("History")
        .confirmationDialog("Clear cleanup history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { history.clear() }
        } message: {
            Text("This only forgets the log — it doesn't restore anything. Items already in the Trash stay there.")
        }
    }

    private var totalFreed: Int64 { history.records.map(\.freedBytes).reduce(0, +) }

    private func row(_ record: CleanupRecord) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(record.summary).font(.body)
                Text("\(record.tool) • \(record.date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Format.bytes(record.freedBytes))
                .font(.subheadline.weight(.medium)).monospacedDigit()
            if record.isUndoable {
                Button("Put Back") {
                    let restored = history.undo(record)
                    if restored == 0 { /* nothing to restore; silently no-op */ }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }
}
