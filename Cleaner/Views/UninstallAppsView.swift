#if os(macOS)
import SwiftUI
import AppKit

struct UninstallAppsView: View {
    @Environment(AppUninstaller.self) private var uninstaller
    @State private var search = ""
    @State private var sheetApp: InstalledApp?
    @State private var mode: Mode = .installed
    @State private var selectedOrphans = Set<URL>()
    @State private var confirmingOrphanRemoval = false

    enum Mode: String, CaseIterable, Identifiable {
        case installed = "Installed Apps"
        case leftovers = "Leftovers"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 4)

            switch mode {
            case .installed: installedContent
            case .leftovers: leftoversContent
            }
        }
        .navigationTitle("Uninstall Apps")
        .toolbar {
            if mode == .installed, !uninstaller.apps.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        Task { await uninstaller.scanApps() }
                    }
                }
            } else if mode == .leftovers, !uninstaller.orphans.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        selectedOrphans.removeAll()
                        Task { await uninstaller.scanOrphans() }
                    }
                }
            }
        }
        .sheet(item: $sheetApp) { app in
            UninstallSheet(app: app)
        }
        .alert("Couldn't finish uninstalling", isPresented: errorBinding) {
            Button("OK") { uninstaller.lastError = nil }
        } message: {
            Text(uninstaller.lastError ?? "")
        }
        .confirmationDialog(
            "Remove \(selectedOrphans.count) leftover items?",
            isPresented: $confirmingOrphanRemoval,
            titleVisibility: .visible
        ) {
            Button("Move to Trash — free \(Format.bytes(selectedOrphanBytes))", role: .destructive) {
                removeSelectedOrphans()
            }
        } message: {
            Text("These belong to apps that are no longer installed. Everything moves to the Trash and can be put back from History.")
        }
    }

    // MARK: - Leftovers (reverse uninstall)

    @ViewBuilder
    private var leftoversContent: some View {
        if uninstaller.scanningOrphans {
            VStack(spacing: 14) {
                ProgressView()
                Text("Looking for data left behind by apps you've deleted…")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if uninstaller.orphans.isEmpty {
            EmptyState(
                icon: "questionmark.folder",
                title: "Find leftovers from deleted apps",
                message: "Dragging an app to the Trash leaves its caches, preferences and containers behind — sometimes for years. This finds data whose owning app is no longer installed anywhere on your Mac."
            ) {
                ScanButton(title: "Scan for Leftovers", systemImage: "sparkle.magnifyingglass") {
                    Task { await uninstaller.scanOrphans() }
                }
            }
        } else {
            List {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(uninstaller.orphans.count) leftovers • \(Format.bytes(uninstaller.orphanBytes))")
                                .font(.headline)
                            Text("Every item here is named after an app identifier that no installed app claims.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Select all") {
                            selectedOrphans = Set(uninstaller.orphans.map(\.id))
                        }
                        .font(.subheadline)
                    }
                    .padding(.vertical, 2)
                    Text("Folders named after a product rather than an identifier (\"Google\", \"Adobe\") are deliberately not listed — vendors share them, so removing one can take a still-installed app's data with it.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
                Section {
                    ForEach(uninstaller.orphans) { orphan in
                        orphanRow(orphan)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !selectedOrphans.isEmpty {
                    DeleteBar(
                        count: selectedOrphans.count,
                        bytes: selectedOrphanBytes,
                        noun: "leftovers",
                        verb: "Move to Trash"
                    ) {
                        confirmingOrphanRemoval = true
                    }
                    .disabled(uninstaller.uninstalling)
                }
            }
        }
    }

    private func orphanRow(_ orphan: OrphanRemnant) -> some View {
        let isSelected = selectedOrphans.contains(orphan.id)
        return HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(orphan.bundleID).lineLimit(1).truncationMode(.middle)
                Text("\(orphan.kind) • \(orphan.ageDescription) • \(orphan.url.deletingLastPathComponent().path)")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(Format.bytes(orphan.bytes))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected { selectedOrphans.remove(orphan.id) }
            else { selectedOrphans.insert(orphan.id) }
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([orphan.url])
            }
        }
    }

    private var selectedOrphanBytes: Int64 {
        uninstaller.orphans.filter { selectedOrphans.contains($0.id) }
            .map(\.bytes).reduce(0, +)
    }

    private func removeSelectedOrphans() {
        let items = uninstaller.orphans.filter { selectedOrphans.contains($0.id) }
        Task {
            let freed = await uninstaller.removeOrphans(items)
            CleanupLedger.shared.record(freed: freed)
            selectedOrphans.removeAll()
        }
    }

    // MARK: - Installed apps

    @ViewBuilder
    private var installedContent: some View {
        Group {
            if uninstaller.scanningApps {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Finding installed apps and measuring their sizes…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if uninstaller.apps.isEmpty {
                EmptyState(
                    icon: "xmark.bin",
                    title: "Uninstall apps completely",
                    message: "Dragging an app to the Trash leaves its caches, preferences, containers, and launch agents behind. Cleaner finds every trace and removes the app plus all of it."
                ) {
                    ScanButton(title: "Scan Installed Apps", systemImage: "sparkle.magnifyingglass") {
                        Task { await uninstaller.scanApps() }
                    }
                }
            } else {
                appList
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { uninstaller.lastError != nil },
            set: { if !$0 { uninstaller.lastError = nil } }
        )
    }

    private var filteredApps: [InstalledApp] {
        guard !search.isEmpty else { return uninstaller.apps }
        return uninstaller.apps.filter {
            $0.name.localizedCaseInsensitiveContains(search)
                || $0.bundleID.localizedCaseInsensitiveContains(search)
        }
    }

    private var appList: some View {
        List {
            if let message = uninstaller.lastMessage {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
            }
            Section("\(filteredApps.count) apps — Apple's own apps aren't shown") {
                ForEach(filteredApps) { app in
                    row(app)
                }
            }
        }
        .searchable(text: $search, prompt: "Search apps")
    }

    private func row(_ app: InstalledApp) -> some View {
        Button {
            sheetApp = app
        } label: {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                    .resizable()
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.name)
                    Text(app.version.map { "\(app.bundleID) • v\($0)" } ?? app.bundleID)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text(Format.bytes(app.bundleBytes))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Detail sheet: every trace the app leaves, preselected for removal.
struct UninstallSheet: View {
    let app: InstalledApp
    @Environment(AppUninstaller.self) private var uninstaller
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<URL>()
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 580, minHeight: 480)
        .task {
            await uninstaller.scanRemnants(for: app)
            // Preselect only user-level (recoverable, trashed) remnants.
            // Permanent root-level deletions stay opt-in.
            selected = Set(uninstaller.remnants.filter { !$0.requiresAdmin }.map(\.id))
        }
        .confirmationDialog(
            "Uninstall \(app.name)?",
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button("Uninstall — free \(Format.bytes(totalBytes))", role: .destructive) {
                runUninstall()
            }
        } message: {
            Text(selectedRemnants.contains(where: \.requiresAdmin)
                ? "The app and its files move to the Trash. System-level leftovers are removed permanently after the password prompt."
                : "The app and its files move to the Trash.")
        }
    }

    private var runningApp: NSRunningApplication? {
        uninstaller.runningApplication(bundleID: app.bundleID)
    }

    private var selectedRemnants: [AppRemnant] {
        uninstaller.remnants.filter { selected.contains($0.id) }
    }

    private var totalBytes: Int64 {
        app.bundleBytes + selectedRemnants.map(\.bytes).reduce(0, +)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                .resizable()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.title3.weight(.semibold))
                Text(app.url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if runningApp != nil {
                Button("Quit App") {
                    runningApp?.terminate()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
    }

    private var content: some View {
        Group {
            if uninstaller.scanningRemnants {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Searching for every trace of \(app.name)…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section("App") {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                                .help("The app bundle is always removed")
                            Text(app.url.lastPathComponent)
                            Spacer()
                            Text(Format.bytes(app.bundleBytes))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                        }
                    }
                    if uninstaller.remnants.isEmpty {
                        Section {
                            Label("No other traces found — this app is tidy.", systemImage: "checkmark.seal")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Section {
                            ForEach(uninstaller.remnants) { remnant in
                                row(remnant)
                            }
                        } header: {
                            Text("Leftover files (\(uninstaller.remnants.count))")
                        } footer: {
                            if uninstaller.remnants.contains(where: \.requiresAdmin) {
                                Text("Items marked Admin are system-level and removed permanently — they're left unchecked by default. If this app added a login item, check System Settings → General → Login Items after uninstalling.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private func row(_ remnant: AppRemnant) -> some View {
        let isSelected = selected.contains(remnant.id)
        return HStack(spacing: 10) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(remnant.url.lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if remnant.requiresAdmin {
                        Text("Admin")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(remnant.kind) • \(remnant.url.deletingLastPathComponent().path)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Text(Format.bytes(remnant.bytes))
                .font(.subheadline)
                .monospacedDigit()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelected {
                selected.remove(remnant.id)
            } else {
                selected.insert(remnant.id)
            }
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([remnant.url])
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Cancel") { dismiss() }
            Spacer()
            if runningApp != nil {
                Label("Quit \(app.name) before uninstalling", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }
            Button(role: .destructive) {
                confirming = true
            } label: {
                Text(uninstaller.uninstalling
                    ? "Uninstalling…"
                    : "Uninstall — free \(Format.bytes(totalBytes))")
                    .font(.headline)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(uninstaller.uninstalling || uninstaller.scanningRemnants || runningApp != nil)
        }
        .padding(14)
    }

    private func runUninstall() {
        let remnants = selectedRemnants
        Task {
            guard let freed = await uninstaller.uninstall(app: app, remnants: remnants),
                  freed > 0 || uninstaller.lastError == nil else { return }
            CleanupLedger.shared.record(freed: freed)
            dismiss()
        }
    }
}
#endif
