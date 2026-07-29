import Foundation
import UserNotifications

/// Automatic upkeep: a periodic Smart Scan and a heads-up when the disk gets
/// tight. Deliberately conservative — it scans and tells you, and only cleans
/// on its own if you explicitly turn that on.
@MainActor
@Observable
final class ScheduleService {
    enum Frequency: String, CaseIterable, Identifiable {
        case off, daily, weekly
        var id: String { rawValue }

        var title: String {
            switch self {
            case .off: return "Off"
            case .daily: return "Daily"
            case .weekly: return "Weekly"
            }
        }

        var interval: TimeInterval? {
            switch self {
            case .off: return nil
            case .daily: return 24 * 3600
            case .weekly: return 7 * 24 * 3600
            }
        }
    }

    var frequency: Frequency {
        didSet { defaults.set(frequency.rawValue, forKey: Keys.frequency) }
    }
    /// When on, a scheduled run also cleans the safe categories. Off by
    /// default: automatic deletion should be a deliberate choice.
    var autoClean: Bool {
        didSet { defaults.set(autoClean, forKey: Keys.autoClean) }
    }
    /// Warn when free space drops below this fraction of the disk.
    var lowStorageThreshold: Double {
        didSet { defaults.set(lowStorageThreshold, forKey: Keys.lowThreshold) }
    }
    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Keys.notifications) }
    }

    private(set) var lastRun: Date? {
        didSet { defaults.set(lastRun, forKey: Keys.lastRun) }
    }
    private(set) var lastRunSummary: String? {
        didSet { defaults.set(lastRunSummary, forKey: Keys.lastSummary) }
    }
    var notificationsAuthorized = false

    private let defaults = UserDefaults.standard
    private var lastLowStorageWarning: Date?

    private enum Keys {
        static let frequency = "cleaner.schedule.frequency"
        static let autoClean = "cleaner.schedule.autoClean"
        static let lowThreshold = "cleaner.schedule.lowThreshold"
        static let notifications = "cleaner.schedule.notifications"
        static let lastRun = "cleaner.schedule.lastRun"
        static let lastSummary = "cleaner.schedule.lastSummary"
    }

    init() {
        frequency = Frequency(rawValue: defaults.string(forKey: Keys.frequency) ?? "off") ?? .off
        autoClean = defaults.bool(forKey: Keys.autoClean)
        let threshold = defaults.double(forKey: Keys.lowThreshold)
        lowStorageThreshold = threshold > 0 ? threshold : 0.10
        notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? true
        lastRun = defaults.object(forKey: Keys.lastRun) as? Date
        lastRunSummary = defaults.string(forKey: Keys.lastSummary)
    }

    var nextRunDescription: String {
        guard let interval = frequency.interval else { return "Automatic scans are off." }
        guard let lastRun else { return "Runs the next time Cleaner is open." }
        let due = lastRun.addingTimeInterval(interval)
        if due <= Date() { return "Due now." }
        return "Next run \(due.formatted(.relative(presentation: .named)))."
    }

    var isDue: Bool {
        guard let interval = frequency.interval else { return false }
        guard let lastRun else { return true }
        return Date().timeIntervalSince(lastRun) >= interval
    }

    func requestNotificationAuthorization() async {
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound])
            notificationsAuthorized = granted
        } catch {
            // Unsigned/ad-hoc builds can be refused by the system; the rest of
            // the feature still works, it just can't post banners.
            notificationsAuthorized = false
        }
    }

    func notify(title: String, body: String) async {
        guard notificationsEnabled, notificationsAuthorized else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Posts at most one low-storage warning per day.
    func checkLowStorage() async {
        guard notificationsEnabled, let snapshot = StorageSnapshot.current() else { return }
        guard snapshot.fractionAvailable < lowStorageThreshold else { return }
        if let last = lastLowStorageWarning, Date().timeIntervalSince(last) < 24 * 3600 { return }
        lastLowStorageWarning = .now
        var body = "Only \(Format.bytes(snapshot.available)) free (\(Format.percent(snapshot.fractionAvailable)) of the disk)."
        if let days = StorageTrend.shared.daysUntilFull {
            body += " At the current rate you'll run out in about \(days) days."
        }
        await notify(title: "Storage is running low", body: body)
    }

    func recordRun(summary: String) {
        lastRun = .now
        lastRunSummary = summary
    }
}
