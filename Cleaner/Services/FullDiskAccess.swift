#if os(macOS)
import Foundation
import AppKit

/// TCC gates several System-Data locations (Trash, device backups, Mail,
/// Messages) even for non-sandboxed apps. Without Full Disk Access they
/// silently measure as zero, so scanners check and views offer the fix.
enum FullDiskAccess {
    /// Checked at every scan, not once at launch — ad-hoc-signed dev builds
    /// lose their grant on each rebuild.
    static func granted() -> Bool {
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")
            return true
        } catch {
            return (error as NSError).code != NSFileReadNoPermissionError
        }
    }

    @MainActor
    static func openSettings() {
        let pane = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        if let url = URL(string: pane) {
            NSWorkspace.shared.open(url)
        }
    }
}

import SwiftUI

/// One-line banner shown when scans ran without Full Disk Access.
struct FullDiskAccessBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .foregroundStyle(.orange)
            Text("Some locations (Trash, device backups, Mail, Messages) can't be measured without Full Disk Access.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Grant Access…") {
                FullDiskAccess.openSettings()
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
#endif
