import Foundation

struct StorageSample: Codable, Identifiable {
    var date: Date
    var available: Int64
    var total: Int64
    var id: Date { date }
}

/// Records free space over time so the app can say "you're losing 2 GB a day,
/// full in about three weeks" instead of only showing today's number.
@MainActor
@Observable
final class StorageTrend {
    static let shared = StorageTrend()

    private(set) var samples: [StorageSample] = []
    private let fileURL: URL
    /// One sample per this interval; more often is noise.
    private let minimumInterval: TimeInterval = 6 * 3600

    private init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Cleaner", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appending(path: "storage-trend.json")
        load()
    }

    /// Call on launch and periodically; self-throttles.
    func recordIfDue() {
        guard let snapshot = StorageSnapshot.current() else { return }
        if let last = samples.last, Date().timeIntervalSince(last.date) < minimumInterval {
            return
        }
        samples.append(StorageSample(
            date: .now, available: snapshot.available, total: snapshot.total
        ))
        // Keep about a year of history.
        if samples.count > 1500 { samples = Array(samples.suffix(1500)) }
        save()
    }

    /// Bytes lost per day over the recent window (positive = filling up).
    /// nil when there isn't enough spread to be meaningful.
    var bytesLostPerDay: Double? {
        let window = samples.filter { $0.date > Date().addingTimeInterval(-30 * 86400) }
        guard window.count >= 3,
              let first = window.first, let last = window.last else { return nil }
        let days = last.date.timeIntervalSince(first.date) / 86400
        guard days >= 1 else { return nil }
        let delta = Double(first.available - last.available)
        // Ignore noise below ~50 MB/day in either direction.
        guard abs(delta / days) > 50_000_000 else { return nil }
        return delta / days
    }

    /// Estimated days until the disk is full, if the trend holds.
    var daysUntilFull: Int? {
        guard let rate = bytesLostPerDay, rate > 0,
              let current = samples.last?.available else { return nil }
        let days = Double(current) / rate
        guard days.isFinite, days > 0, days < 3650 else { return nil }
        return Int(days.rounded())
    }

    /// Short human summary, or nil when there isn't enough data yet.
    var summary: String? {
        guard let rate = bytesLostPerDay else { return nil }
        if rate > 0 {
            let perDay = Format.bytes(Int64(rate))
            if let days = daysUntilFull {
                return "Losing about \(perDay) a day — full in roughly \(days) day\(days == 1 ? "" : "s") at this rate."
            }
            return "Losing about \(perDay) a day."
        } else {
            return "Gaining about \(Format.bytes(Int64(-rate))) a day — you're winning."
        }
    }

    /// Normalized points (0…1) for the sparkline, oldest first.
    func sparkline(days: Int = 30) -> [Double] {
        let window = samples.filter { $0.date > Date().addingTimeInterval(-Double(days) * 86400) }
        guard window.count >= 2 else { return [] }
        let values = window.map { Double($0.available) }
        guard let low = values.min(), let high = values.max(), high > low else {
            return values.map { _ in 0.5 }
        }
        return values.map { ($0 - low) / (high - low) }
    }

    func clear() {
        samples = []
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder.trendISO.decode([StorageSample].self, from: data)
        else { return }
        samples = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder.trendISO.encode(samples) else { return }
        let url = fileURL
        Task.detached(priority: .utility) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

private extension JSONEncoder {
    static let trendISO: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
    }()
}

private extension JSONDecoder {
    static let trendISO: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()
}
