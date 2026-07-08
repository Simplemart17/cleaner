import Foundation

/// One item removed during a cleanup, with enough info to put it back if it
/// went to the Trash (originalPath + trashedPath captured at deletion).
struct HistoryItem: Codable, Hashable {
    var originalPath: String
    var trashedPath: String?
    /// Permanent deletions and Photos "Recently Deleted" can't be undone here.
    var permanent: Bool
}

struct CleanupRecord: Codable, Identifiable {
    var id = UUID()
    var date: Date
    /// Which tool ran, e.g. "Duplicate Files", "Caches & Junk".
    var tool: String
    var summary: String
    var freedBytes: Int64
    var items: [HistoryItem]

    /// Undoable when at least one item was trashed (not permanent) and we
    /// captured where it landed.
    var isUndoable: Bool {
        items.contains { !$0.permanent && $0.trashedPath != nil }
    }
}

/// Persisted, cross-session log of everything the app deleted, with per-record
/// "Put Back" for trash-backed items. Answers "what did this app remove, when,
/// and where did it go" — the trust layer for a delete-heavy tool.
@MainActor
@Observable
final class CleanupHistory {
    static let shared = CleanupHistory()

    private(set) var records: [CleanupRecord] = []
    private let fileURL: URL

    private init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Cleaner", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appending(path: "history.json")
        load()
    }

    func record(tool: String, summary: String, freed: Int64, items: [HistoryItem]) {
        let record = CleanupRecord(
            date: .now, tool: tool, summary: summary, freedBytes: freed, items: items
        )
        records.insert(record, at: 0)
        if records.count > 500 { records = Array(records.prefix(500)) }
        save()
    }

    /// Moves trashed items back to their original locations. Returns how many
    /// were restored; updates the record to drop restored items.
    @discardableResult
    func undo(_ record: CleanupRecord) -> Int {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return 0 }
        let fm = FileManager.default
        var restored = 0
        var remaining: [HistoryItem] = []
        for item in records[index].items {
            guard !item.permanent, let trashed = item.trashedPath else {
                remaining.append(item)
                continue
            }
            let from = URL(fileURLWithPath: trashed)
            let to = URL(fileURLWithPath: item.originalPath)
            guard fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) else {
                remaining.append(item)
                continue
            }
            do {
                try fm.createDirectory(
                    at: to.deletingLastPathComponent(), withIntermediateDirectories: true
                )
                try fm.moveItem(at: from, to: to)
                restored += 1
            } catch {
                remaining.append(item)
            }
        }
        if remaining.isEmpty {
            records.remove(at: index)
        } else {
            records[index].items = remaining
        }
        save()
        return restored
    }

    func clear() {
        records = []
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder.iso.decode([CleanupRecord].self, from: data)
        else { return }
        records = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder.iso.encode(records) else { return }
        let url = fileURL
        // Keep the JSON encode on the main actor (records is main-actor
        // state) but push the disk write off it.
        Task.detached(priority: .utility) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

private extension JSONEncoder {
    static let iso: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension JSONDecoder {
    static let iso: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
