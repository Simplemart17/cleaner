#if os(macOS)
import SwiftUI

struct MaintenanceView: View {
    @Environment(MaintenanceService.self) private var service

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        Eyebrow(text: "Maintenance")
                        Text("Fixes the sluggishness cleaning can't — stale caches macOS won't rebuild on its own. Each runs on demand; those marked Admin ask for your password.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(service.tasks) { task in
                    row(task)
                }
            }
            .padding()
        }
        .navigationTitle("Maintenance")
    }

    private func row(_ task: MaintenanceTask) -> some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: task.icon)
                    .font(.title3)
                    .foregroundStyle(task.isAvailable ? Theme.accent : Color.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.title).font(.headline)
                        if task.needsAdmin && task.isAvailable {
                            Text("Admin")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(task.detail).font(.caption).foregroundStyle(.secondary)
                    if let reason = task.unavailableReason {
                        Label(reason, systemImage: "slash.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if task.running, let expectation = task.expectation {
                        Text(expectation)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    switch task.outcome {
                    case .success(let message):
                        Label(message, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Theme.accent)
                    case .failure(let message):
                        // The tool's own words, not a generic "Failed."
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                    case nil:
                        EmptyView()
                    }
                }
                Spacer()
                if task.running {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Run") {
                        Task { await service.run(task) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!task.isAvailable)
                }
            }
            .opacity(task.isAvailable ? 1 : 0.6)
        }
    }
}
#endif
