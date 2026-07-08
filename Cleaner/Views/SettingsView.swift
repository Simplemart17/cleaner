import SwiftUI
import UniformTypeIdentifiers

/// Cross-cutting safety and setup: the global ignore list every cleaner
/// respects, plus (on macOS) a first-run permissions hub so features don't
/// silently come up empty.
struct SettingsView: View {
    var exclusions = Exclusions.shared
    @State private var pickingItem = false
#if os(macOS)
    @State private var fullDiskAccess = true
#endif

    var body: some View {
        List {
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
