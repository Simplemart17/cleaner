import SwiftUI

/// Shows what the app's external dependencies are actually doing right now.
/// First stop when a feature stops working after a macOS update.
struct DiagnosticsView: View {
    @Environment(SelfCheck.self) private var check

    var body: some View {
        Group {
            if check.results.isEmpty && !check.running {
                EmptyState(
                    icon: "stethoscope",
                    title: "Check that everything works",
                    message: "Runs every system tool Cleaner depends on and reports what actually happened. A macOS update can remove or change a tool underneath the app — this is how you find out which feature stopped working, and why."
                ) {
                    ScanButton(title: "Run Self-Check", systemImage: "play.circle") {
                        Task { await check.run() }
                    }
                }
            } else if check.running {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Running every tool and permission probe…")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                results
            }
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            if !check.results.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button("Run Again", systemImage: "arrow.clockwise") {
                        Task { await check.run() }
                    }
                }
            }
        }
    }

    private var results: some View {
        let grouped = Dictionary(grouping: check.results, by: \.category)
        let order = ["Command-line tools", "Permissions", "System", "App data"]
        return List {
            Section {
                HStack(spacing: 16) {
                    summary(count: check.passCount, label: "working", color: Theme.accent, icon: "checkmark.circle.fill")
                    if check.warnCount > 0 {
                        summary(count: check.warnCount, label: "needs attention", color: .orange, icon: "exclamationmark.circle.fill")
                    }
                    if check.failCount > 0 {
                        summary(count: check.failCount, label: "broken", color: .red, icon: "xmark.circle.fill")
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
                if check.failCount == 0 && check.warnCount == 0 {
                    Text("Every tool Cleaner depends on responded correctly.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(order, id: \.self) { category in
                if let items = grouped[category] {
                    Section(category) {
                        ForEach(items) { row($0) }
                    }
                }
            }
        }
    }

    private func summary(count: Int, label: String, color: Color, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(color)
            Text("\(count)").font(.title3.weight(.semibold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ result: CheckResult) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(for: result.status))
                .foregroundStyle(color(for: result.status))
            VStack(alignment: .leading, spacing: 2) {
                Text(result.name).font(.subheadline.weight(.medium))
                Text(result.detail)
                    .font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
        }
        .padding(.vertical, 1)
    }

    private func icon(for status: CheckResult.Status) -> String {
        switch status {
        case .pass: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.circle.fill"
        case .fail: return "xmark.circle.fill"
        }
    }

    private func color(for status: CheckResult.Status) -> Color {
        switch status {
        case .pass: return Theme.accent
        case .warn: return .orange
        case .fail: return .red
        }
    }
}
