import SwiftUI
import UniformTypeIdentifiers

/// Cross-cutting safety and setup: the global ignore list every cleaner
/// respects, plus (on macOS) a first-run permissions hub so features don't
/// silently come up empty.
struct SettingsView: View {
    var exclusions = Exclusions.shared
    @Environment(ScheduleService.self) private var schedule
    @State private var pickingItem = false
#if os(macOS)
    @State private var fullDiskAccess = true
    private var appSettings = AppSettings.shared
#endif

    var body: some View {
        @Bindable var schedule = schedule
        return List {
            Section {
                Picker("Automatic scan", selection: $schedule.frequency) {
                    ForEach(ScheduleService.Frequency.allCases) { Text($0.title).tag($0) }
                }
                if schedule.frequency != .off {
                    Toggle("Also clean safe junk automatically", isOn: $schedule.autoClean)
                    Text(schedule.autoClean
                        ? "Rebuildable caches are removed without asking. Photos, files and system data are never touched automatically."
                        : "Scans and tells you what it found — nothing is deleted without you.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(schedule.nextRunDescription)
                        .font(.caption).foregroundStyle(.tertiary)
                    if let summary = schedule.lastRunSummary, let last = schedule.lastRun {
                        Text("Last run \(last.formatted(.relative(presentation: .named))): \(summary)")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                Toggle("Notify me about low storage and results", isOn: $schedule.notificationsEnabled)
                if schedule.notificationsEnabled && !schedule.notificationsAuthorized {
                    Label("macOS hasn't granted notification permission to this build.",
                          systemImage: "bell.slash")
                        .font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Automation")
            } footer: {
                Text("Scheduled runs happen while Cleaner is open — it never runs in the background when quit.")
            }

#if os(macOS)
            Section {
                Toggle("Show storage and memory in the menu bar", isOn: Binding(
                    get: { appSettings.menuBarEnabled },
                    set: { appSettings.menuBarEnabled = $0 }
                ))
            } header: {
                Text("Menu bar")
            } footer: {
                Text("A compact readout of free space and memory pressure, with a shortcut back into the app.")
            }
#endif
#if os(macOS)
            Section {
                permissionRow(
                    granted: fullDiskAccess,
                    title: "Full Disk Access",
                    detail: "Needed to measure the Trash, device backups, Mail, and Messages.",
                    action: { FullDiskAccess.openSettings() }
                )
            } header: {
                Text("Permissions")
            } footer: {
                Text("Grant is per-build for ad-hoc-signed apps — you may need to re-grant after rebuilding.")
            }
#endif

            Section {
                if exclusions.paths.isEmpty {
                    Text("Nothing excluded. Add folders or files here and no cleaner will ever touch them.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(exclusions.paths, id: \.self) { path in
                        HStack {
                            Image(systemName: "hand.raised.fill").foregroundStyle(Theme.accent)
                            Text(path).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove") { exclusions.remove(path) }
                                .controlSize(.small)
                        }
                    }
                }
                Button {
                    pickingItem = true
                } label: {
                    Label("Add item to never touch", systemImage: "plus.circle")
                }
            } header: {
                Text("Protected items (ignore list)")
            } footer: {
                Text("Every cleaner — caches, files, storage map, uninstaller — skips anything on this list.")
            }
        }
        .navigationTitle("Settings")
#if os(macOS)
        .task { fullDiskAccess = FullDiskAccess.granted() }
#endif
        .fileImporter(
            isPresented: $pickingItem,
            allowedContentTypes: [.item, .folder],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                for url in urls { exclusions.add(url) }
            }
        }
    }

#if os(macOS)
    private func permissionRow(granted: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? Theme.accent : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted {
                Button("Grant…", action: action).controlSize(.small)
            }
        }
    }
#endif
}
