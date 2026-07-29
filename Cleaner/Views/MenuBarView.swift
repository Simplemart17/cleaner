#if os(macOS)
import SwiftUI
import AppKit

/// Cheap, always-on stats for the menu bar. Deliberately avoids anything
/// expensive (no `ps`, no directory walks) — this refreshes forever in the
/// background, so it only reads volume capacity and Mach memory counters.
@MainActor
@Observable
final class MenuBarStats {
    var storage: StorageSnapshot?
    var memory = MemorySnapshot(totalBytes: 0)

    func refresh() {
        storage = StorageSnapshot.current()
        memory = SystemStats.memorySnapshot()
    }
}

/// The compact label shown in the menu bar itself.
struct MenuBarLabel: View {
    var stats: MenuBarStats

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            if let storage = stats.storage {
                Text(Format.percent(storage.fractionAvailable))
                    .monospacedDigit()
            }
        }
    }

    private var symbol: String {
        guard let storage = stats.storage else { return "internaldrive" }
        if storage.fractionAvailable < 0.05 { return "exclamationmark.triangle.fill" }
        if storage.fractionAvailable < 0.10 { return "internaldrive.fill" }
        return "internaldrive"
    }
}

/// The popover contents.
struct MenuBarContent: View {
    var stats: MenuBarStats
    var trend = StorageTrend.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let storage = stats.storage {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Storage").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Format.bytes(storage.available)) free")
                            .font(.caption).monospacedDigit()
                    }
                    ProgressView(value: min(1, max(0, storage.fractionUsed)))
                        .tint(storage.fractionAvailable < 0.10 ? .orange : Theme.accent)
                    if let summary = trend.summary {
                        Text(summary)
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Memory").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(stats.memory.pressureLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Theme.pressureColor(for: stats.memory.pressureLabel))
                }
                ProgressView(value: min(1, max(0, stats.memory.fractionUsed)))
                    .tint(Theme.pressureColor(for: stats.memory.pressureLabel))
                Text("\(Format.bytes(stats.memory.usedBytes)) used of \(Format.bytes(stats.memory.totalBytes))")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }

            Divider()

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            } label: {
                Label("Open Cleaner", systemImage: "sparkles")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 260)
        .task {
            // Refresh while the popover is open; the app-level loop keeps the
            // label itself current.
            while !Task.isCancelled {
                stats.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}
#endif
