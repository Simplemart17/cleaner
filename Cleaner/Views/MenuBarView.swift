#if os(macOS)
import SwiftUI
import AppKit

/// Cheap, always-on stats for the menu bar. Deliberately avoids anything
/// expensive (no `ps`, no directory walks) — this refreshes forever in the
/// background, so it only reads volume capacity and Mach memory counters.
///
/// Refreshing is driven by a timer this object owns, never by a `.task` on a
/// view that displays it. Mutating state the menu-bar label reads, from a
/// task the label owns, re-creates that task on every update: the status item
/// rebuilds, the task restarts, it mutates again — an infinite scene-rebuild
/// loop that pins a core at 100%.
@MainActor
@Observable
final class MenuBarStats {
    private(set) var storage: StorageSnapshot?
    private(set) var memory = MemorySnapshot(totalBytes: 0)

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastRefresh = Date.distantPast

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit { timer?.invalidate() }

    func refresh() {
        lastRefresh = .now
        let newStorage = StorageSnapshot.current()
        let newMemory = SystemStats.memorySnapshot()
        // Assigning an identical value still notifies observers and rebuilds
        // the status item, so only publish genuine changes.
        if newStorage != storage { storage = newStorage }
        if newMemory != memory { memory = newMemory }
    }

    /// Used when the popover opens. Rate-limited so that the rebuild it
    /// triggers cannot cause it to fire again.
    func refreshIfStale(maxAge: TimeInterval = 5) {
        guard Date().timeIntervalSince(lastRefresh) > maxAge else { return }
        refresh()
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
    // Deliberately NOT @Environment(\.openWindow): reading it inside a
    // MenuBarExtra makes this content depend on the scene list, while
    // updating the status item changes that list — a cycle that re-runs the
    // whole scene graph forever and pins a core at 100%. AppKit activation
    // does the same job with no dependency on scene state.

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
                // Raise the existing window; if the user closed it, ask
                // AppKit to re-open via the standard reopen path.
                if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    window.makeKeyAndOrderFront(nil)
                } else {
                    NSApp.sendAction(#selector(NSApplication.newWindowForTab(_:)), to: nil, from: nil)
                }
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
        // Rate-limited and one-shot: a loop here would mutate state the menu
        // bar label reads and spin the scene graph.
        .onAppear { stats.refreshIfStale() }
    }
}
#endif
