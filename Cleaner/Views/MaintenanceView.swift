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
                        Text("Fixes the sluggishness cleaning can't — stale caches macOS won't rebuild on its own. Each runs on demand; most ask for your password.")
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
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(task.title).font(.headline)
                        if task.needsAdmin {
                            Text("Admin")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(task.detail).font(.caption).foregroundStyle(.secondary)
                    if let result = task.lastResult {
                        Text(result)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(result == "Done." ? Theme.accent : .orange)
                    }
                }
                Spacer()
                Button(task.running ? "Running…" : "Run") {
                    Task { await service.run(task) }
                }
                .buttonStyle(.bordered)
                .disabled(task.running)
            }
        }
    }
}
#endif
