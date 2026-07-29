import Foundation

/// A point-in-time snapshot of the boot volume's storage.
struct StorageSnapshot: Equatable {
    var total: Int64
    var available: Int64

    var used: Int64 { max(0, total - available) }
    var fractionUsed: Double { total > 0 ? Double(used) / Double(total) : 0 }
    var fractionAvailable: Double { total > 0 ? Double(available) / Double(total) : 0 }

    static func current() -> StorageSnapshot? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? home.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity else { return nil }
        // "Important usage" capacity includes space the system can reclaim
        // (purgeable files), which matches what Settings/Finder report.
        let available = values.volumeAvailableCapacityForImportantUsage
            ?? Int64(values.volumeAvailableCapacity ?? 0)
        return StorageSnapshot(total: Int64(total), available: available)
    }
}
