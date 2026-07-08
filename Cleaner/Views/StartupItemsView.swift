#if os(macOS)
import SwiftUI

struct StartupItemsView: View {
    @Environment(LaunchItemsScanner.self) private var scanner
    @State private var itemToDisable: LaunchItem?

    var body: some View {
        Group {
            if scanner.scanning {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Reading launch agents and daemons…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if scanner.items.isEmpty {
                EmptyState(
                    icon: "power",
                    title: "Audit startup items",
                    message: "Background agents that start at login are the most common reason a Mac feels slow. See everything that launches automatically and disable what you don't recognize or need."
                ) {
                    ScanButton(title: "Scan Startup Items", systemImage: "sparkle.magnifyingglass") {
                        Task { await scanner.scan() }
                    }
                }
            } else {
                results
            }
        }
        .navigationTitle("Startup Items")
        .toolbar {
            if !scanner.items.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button("Rescan", systemImage: "arrow.clockwise") {
                        Task { await scanner.scan() }
                    }
                }
            }
        }
        .confirmationDialog(
            "Remove \(itemToDisable?.label ?? "")?",
            isPresented: Binding(
                get: { itemToDisable != nil },
                set: { if !$0 { itemToDisable = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove and move to Trash", role: .destructive) {
                if let item = itemToDisable {
                    Task { await scanner.remove(item) }
                }
                itemToDisable = nil
            }
        } message: {
            Text("The agent stops running at login and its file moves to the Trash. To turn it off without deleting, use the toggle instead.")
        }
        .alert("Couldn't change item", isPresented: errorBinding) {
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
        let running = scanner.items.filter(\.isLoaded).count
        return List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(scanner.items.count) startup items, \(running) currently loaded")
                        .font(.headline)
                    Text("Apple's own items live elsewhere and aren't shown — everything here was added by apps. Only user login items can be disabled without admin rights.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            Section("launchd agents & daemons") {
                ForEach(scanner.items) { item in
                    row(item)
                }
            }
            if !scanner.backgroundItems.isEmpty {
                Section {
                    ForEach(scanner.backgroundItems) { item in
                        backgroundRow(item)
                    }
                } header: {
                    Text("Login & background items (macOS 13+)")
                } footer: {
                    Text("Modern apps register here instead of dropping a launchd file. These can't be toggled from an app — open System Settings → General → Login Items to manage them.")
                }
            }
        }
    }

    private func row(_ item: LaunchItem) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(item.isLoaded ? Theme.accent : Color.secondary.opacity(0.3))
                .frame(width: 9, height: 9)
                .help(item.isLoaded ? "Loaded" : (item.isDisabled ? "Disabled" : "Not loaded"))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                HStack(spacing: 6) {
                    Text(item.scope)
                    if let program = item.program {
                        Text("•")
                        Text(program)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if item.isUserRemovable {
                // Non-destructive: flip on/off without deleting the plist.
                Toggle("", isOn: Binding(
                    get: { !item.isDisabled },
                    set: { on in Task { await scanner.setEnabled(item, enabled: on) } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(item.isDisabled ? "Enable at login" : "Disable at login")
                Button("Remove") { itemToDisable = item }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .contextMenu {
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
    }

    private func backgroundRow(_ item: BackgroundLoginItem) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(item.enabled ? Theme.accent : Color.secondary.opacity(0.3))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text([item.type, item.developer].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(item.enabled ? "On" : "Off")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
#endif
