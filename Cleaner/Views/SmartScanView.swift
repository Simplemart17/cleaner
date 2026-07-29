#if os(macOS)
import SwiftUI

/// One-click orchestration over the safe cleaners, with a single combined
/// reclaimable total and a clean-all action — the answer to "just optimize it."
struct SmartScanView: View {
    @Environment(CacheScanner.self) private var cacheScanner
    @Environment(SystemDataScanner.self) private var systemData

    @State private var phase: Phase = .idle
    @State private var includeTrash = false
    @State private var confirming = false
    @State private var resultMessage: String?

    enum Phase { case idle, scanning, done, cleaning }

    /// Only genuinely safe, auto-rebuildable targets — never photos, files,
    /// snapshots, or anything requiring judgement.
    private var cacheItems: [CacheEntry] {
        // Only content that regenerates on its own. Device backups and Xcode
        // archives live in cache locations but are irreplaceable, so they're
        // never part of a one-click clean.
        cacheScanner.entries.filter { $0.autoCleanSafe || (includeTrash && $0.permanentDelete) }
    }

    /// Items deliberately left out of the one-click clean, so the user can
    /// see they exist rather than wonder why the total looks small.
    private var withheldItems: [CacheEntry] {
        cacheScanner.entries.filter { !$0.autoCleanSafe && !$0.permanentDelete }
    }
    private var systemItems: [SystemDataEntry] {
        // Only app-managed caches that apps rebuild on demand. Deliberately
        // EXCLUDES var/folders "Temporary files": clearing those under a
        // running app can drop live sockets/lockfiles, so they stay a
        // reviewed, manual action in the System Data section.
        systemData.entries.filter {
            $0.cleanable && (
                $0.category == "App container caches"
                    || $0.category == "App Support caches"
            )
        }
    }
    private var reclaimable: Int64 {
        cacheItems.map(\.bytes).reduce(0, +) + systemItems.map(\.bytes).reduce(0, +)
    }

    var body: some View {
        Group {
            switch phase {
            case .idle:
                EmptyState(
                    icon: "sparkles",
                    title: "Smart Scan",
                    message: "Runs every safe cleaner at once — app caches, logs, developer caches, temporary files, and system junk — and shows one number you can reclaim in a single click. Nothing here touches your photos, files, or documents."
                ) {
                    ScanButton(title: "Run Smart Scan", systemImage: "sparkles") {
                        Task { await scan() }
                    }
                }
            case .scanning:
                VStack(spacing: 14) {
                    ProgressView()
                    Text("Scanning caches, system data, and junk…")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .done, .cleaning:
                results
            }
        }
        .navigationTitle("Smart Scan")
        .confirmationDialog("Clean \(cacheItems.count + systemItems.count) items?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Clean — free \(Format.bytes(reclaimable))", role: .destructive) {
                Task { await cleanAll() }
            }
        } message: {
            Text("Caches and temporary files are rebuilt automatically by their apps. \(includeTrash ? "The Trash will be emptied permanently." : "The Trash is left untouched.")")
        }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Eyebrow(text: "Reclaimable now")
                        MetricText(value: Format.bytes(reclaimable))
                        Text("\(cacheItems.count + systemItems.count) safe items across caches, developer junk, temporary files, and system data.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let resultMessage {
                            Label(resultMessage, systemImage: "checkmark.circle.fill")
                                .font(.subheadline).foregroundStyle(Theme.accent)
                        }
                        Toggle("Also empty the Trash (permanent)", isOn: $includeTrash)
                            .font(.caption)
                            .padding(.top, 4)
                        HStack {
                            Button("Rescan") { Task { await scan() } }
                            Spacer()
                            Button(role: .destructive) {
                                confirming = true
                            } label: {
                                Text(phase == .cleaning ? "Cleaning…" : "Clean All Safe Items")
                                    .font(.headline)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.accent)
                            .disabled(phase == .cleaning || reclaimable == 0)
                        }
                    }
                }
                sourceCard("App & system caches", cacheItems.filter { !$0.permanentDelete }.count, cacheItems.filter { !$0.permanentDelete }.map(\.bytes).reduce(0,+))
                sourceCard("System data (app containers)", systemItems.count, systemItems.map(\.bytes).reduce(0,+))
                if !withheldItems.isEmpty {
                    Card {
                        VStack(alignment: .leading, spacing: 6) {
                            Eyebrow(text: "Left alone on purpose")
                            Text("\(Format.bytes(withheldItems.map(\.bytes).reduce(0, +))) in \(withheldItems.count) item\(withheldItems.count == 1 ? "" : "s") — device backups and Xcode archives can't be regenerated, so Smart Scan never removes them. Open Caches & Junk to review them yourself.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("For photos, files, large files, and app uninstalls, use their dedicated sections — those need your review and aren't touched here.")
                    .font(.caption).foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
            }
            .padding()
        }
    }

    private func sourceCard(_ title: String, _ count: Int, _ bytes: Int64) -> some View {
        Card {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.medium))
                    Text("\(count) items").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(Format.bytes(bytes)).font(.headline).monospacedDigit()
            }
        }
    }

    private func scan() async {
        phase = .scanning
        resultMessage = nil
        async let a: Void = cacheScanner.scan()
        async let b: Void = systemData.scan()
        _ = await (a, b)
        phase = .done
    }

    private func cleanAll() async {
        phase = .cleaning
        var freed: Int64 = 0
        if let f = await cacheScanner.clean(cacheItems) { freed += f }
        if let f = await systemData.clean(systemItems) { freed += f }
        CleanupLedger.shared.record(freed: freed)
        resultMessage = "Freed \(Format.bytes(freed))."
        phase = .done
    }
}
#endif
