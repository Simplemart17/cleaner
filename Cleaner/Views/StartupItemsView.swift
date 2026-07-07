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
                )
                .overlay(alignment: .bottom) {
                    ScanButton(title: "Scan Startup Items", systemImage: "sparkle.magnifyingglass") {
                        Task { await scanner.scan() }
                    }
                    .padding(.bottom, 60)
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
            "Disable \(itemToDisable?.label ?? "")?",
            isPresented: Binding(
                get: { itemToDisable != nil },
                set: { if !$0 { itemToDisable = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Disable and move to Trash", role: .destructive) {
                if let item = itemToDisable {
                    Task { await scanner.disable(item) }
                }
                itemToDisable = nil
            }
        } message: {
            Text("The agent stops running at login. Its file moves to the Trash and can be put back to undo this.")
        }
        .alert("Couldn't disable item", isPresented: errorBinding) {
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
            Section {
                ForEach(scanner.items) { item in
                    row(item)
                }
            }
        }
    }

    private func row(_ item: LaunchItem) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(item.isLoaded ? Theme.accent : Color.secondary.opacity(0.3))
                .frame(width: 9, height: 9)
                .help(item.isLoaded ? "Loaded" : "Not loaded")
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
                Button("Disable") {
                    itemToDisable = item
                }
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
}
#endif
