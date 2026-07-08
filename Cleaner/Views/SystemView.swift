import SwiftUI

struct SystemView: View {
#if os(macOS)
    @State private var memory = SystemStats.memorySnapshot()
    @State private var processes: [ProcessSample] = []
    @State private var purging = false
    @State private var purgeMessage: String?
    @State private var sampling = false
    @State private var processToQuit: ProcessSample?
    @State private var quitMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                memoryCard
                loadCard
                processCard
            }
            .padding()
        }
        .navigationTitle("Performance")
        // .task cancels when the view disappears, so the sampling loop
        // doesn't keep spawning `ps` behind other sections.
        .task {
            while !Task.isCancelled {
                refreshStats()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Memory stats are a microsecond-cheap mach call; the `ps` sample is
    /// 50–300 ms, so it runs detached and never overlaps itself.
    private func refreshStats() {
        memory = SystemStats.memorySnapshot()
        guard !sampling else { return }
        sampling = true
        Task.detached(priority: .utility) {
            let samples = SystemStats.topProcesses()
            await MainActor.run {
                processes = samples
                sampling = false
            }
        }
    }

    private var memoryCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Eyebrow(text: "Memory")
                    Spacer()
                    Text("Pressure: \(memory.pressureLabel)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Theme.pressureColor(for: memory.pressureLabel).opacity(0.15),
                            in: Capsule()
                        )
                        .foregroundStyle(Theme.pressureColor(for: memory.pressureLabel))
                }

                MetricText(value: "\(Format.bytes(memory.usedBytes)) used")
                SegmentBar(
                    segments: [
                        .init(label: "App memory", value: Double(memory.appBytes), color: Theme.accent),
                        .init(label: "Wired", value: Double(memory.wiredBytes), color: .indigo),
                        .init(label: "Compressed", value: Double(memory.compressedBytes), color: .orange),
                        .init(label: "Cached files", value: Double(memory.cachedBytes), color: .gray.opacity(0.5)),
                    ],
                    total: Double(memory.totalBytes)
                )

                HStack(spacing: 20) {
                    stat("Total", Format.bytes(memory.totalBytes))
                    stat("Free", Format.bytes(memory.freeBytes))
                    stat("Swap used", Format.bytes(memory.swapUsedBytes))
                }

                Divider()

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Free inactive memory")
                            .font(.subheadline.weight(.medium))
                        Text("Runs the system `purge` command (asks for your password). macOS reuses cached memory on its own — use this only when a runaway app has left pressure high.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(purging ? "Purging…" : "Purge") {
                        purgeMemory()
                    }
                    .buttonStyle(.bordered)
                    .disabled(purging)
                }
                if let purgeMessage {
                    Text(purgeMessage)
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                }
            }
        }
    }

    private var loadCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Eyebrow(text: "Processor")
                let loads = SystemStats.loadAverages()
                HStack(spacing: 20) {
                    stat("Cores", "\(SystemStats.processorCount)")
                    stat("Load (1 min)", loads.map { String(format: "%.2f", $0.one) } ?? "—")
                    stat("Load (15 min)", loads.map { String(format: "%.2f", $0.fifteen) } ?? "—")
                    stat("Uptime", uptimeText)
                    stat("Thermal", SystemStats.thermalStateDescription)
                }
                if let loads = SystemStats.loadAverages(),
                   loads.one > Double(SystemStats.processorCount) {
                    Label(
                        "Load exceeds core count — something is keeping the CPU busy. Check the processes below.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                }
            }
        }
    }

    private var processCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Eyebrow(text: "Heaviest processes by memory")
                    Spacer()
                    Text("Live • updates every 3s")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Process").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text("Memory").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text("CPU").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Color.clear.frame(width: 1, height: 1)
                    }
                    Divider()
                    ForEach(processes) { process in
                        GridRow {
                            Text(process.name).lineLimit(1)
                            Text(Format.bytes(process.residentBytes)).monospacedDigit()
                            Text(String(format: "%.1f%%", process.cpuPercent)).monospacedDigit()
                                .foregroundStyle(process.cpuPercent > 80 ? .orange : .primary)
                            Button {
                                processToQuit = process
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Quit \(process.name)")
                        }
                        .font(.callout)
                    }
                }
                Text("Quit asks the app to close (Force Quit if it won't). Cleaner won't quit the system processes that keep your Mac running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let quitMessage {
                    Text(quitMessage).font(.caption).foregroundStyle(Theme.accent)
                }
            }
        }
        .confirmationDialog(
            "Quit \(processToQuit?.name ?? "")?",
            isPresented: Binding(
                get: { processToQuit != nil },
                set: { if !$0 { processToQuit = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let process = processToQuit {
                Button("Quit") { quit(process, force: false) }
                Button("Force Quit", role: .destructive) { quit(process, force: true) }
            }
        } message: {
            Text("Quit lets \(processToQuit?.name ?? "the app") save and close. Force Quit ends it immediately — unsaved work is lost.")
        }
    }

    private func quit(_ process: ProcessSample, force: Bool) {
        switch SystemStats.quit(pid: process.pid, name: process.name, force: force) {
        case .ok:
            quitMessage = "\(force ? "Force-quit" : "Quit") \(process.name)."
            processes.removeAll { $0.pid == process.pid }
        case .protected:
            quitMessage = "\(process.name) is a core system process — Cleaner won't quit it."
        case .failed:
            quitMessage = "Couldn't quit \(process.name) (it may belong to another user or need admin)."
        }
    }

    private var uptimeText: String {
        let days = Int(SystemStats.uptime) / 86400
        let hours = (Int(SystemStats.uptime) % 86400) / 3600
        return days > 0 ? "\(days)d \(hours)h" : "\(hours)h"
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func purgeMemory() {
        guard !purging else { return }
        purging = true
        purgeMessage = nil
        let before = memory.freeBytes
        Task.detached(priority: .userInitiated) {
            let script = "do shell script \"/usr/sbin/purge\" with administrator privileges"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            var success = false
            do {
                try process.run()
                process.waitUntilExit()
                success = process.terminationStatus == 0
            } catch {
                success = false
            }
            await MainActor.run {
                memory = SystemStats.memorySnapshot()
                let gained = memory.freeBytes > before ? memory.freeBytes - before : 0
                purgeMessage = success
                    ? "Done — free memory went from \(Format.bytes(before)) to \(Format.bytes(memory.freeBytes))\(gained > 0 ? " (+\(Format.bytes(gained)))" : "")."
                    : "Purge was cancelled or failed."
                purging = false
            }
        }
    }

#else
    // iOS / iPadOS

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        Eyebrow(text: "This device")
                        HStack(spacing: 24) {
                            stat("Memory", Format.bytes(SystemStats.physicalMemory))
                            stat("Available to apps", Format.bytes(SystemStats.availableToApp()))
                            stat("Thermal", SystemStats.thermalStateDescription)
                        }
                        if let storage = StorageSnapshot.current() {
                            Divider()
                            stat("Free storage", "\(Format.bytes(storage.available)) of \(Format.bytes(storage.total))")
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "How iOS manages memory")
                        Text("iPhone and iPad manage RAM automatically — the system suspends background apps and reclaims their memory the moment it's needed, so there is nothing to gain from a manual RAM cleaner. What actually makes a device feel slow is full storage: below about 10% free, the system struggles to cache and update.")
                            .font(.subheadline)
                        Text("The fastest wins are in this app: duplicate photos, large videos, screenshots, and duplicate files.")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.accent)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Eyebrow(text: "If it still feels slow")
                        tip("arrow.triangle.2.circlepath", "Restart the device — clears memory fragmentation after long uptimes.")
                        tip("battery.75percent", "Check Battery health in Settings — a degraded battery throttles the processor.")
                        tip("icloud", "Enable iCloud Photos with 'Optimize Storage' to keep full-size photos in the cloud.")
                        tip("app.badge", "Offload unused apps: Settings → App Store → Offload Unused Apps.")
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Performance")
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.headline).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func tip(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Theme.accent)
                .frame(width: 24)
            Text(text).font(.subheadline)
        }
    }
#endif
}
