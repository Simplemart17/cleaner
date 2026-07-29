import Foundation

/// Small persisted preferences owned by the app shell.
///
/// Deliberately NOT `@AppStorage`. SwiftUI writes back to a `MenuBarExtra`'s
/// `isInserted` binding on every status-item update; with `@AppStorage`
/// behind it, each write posts `UserDefaults.didChangeNotification`, which
/// invalidates the `App` body, which rebuilds the scene list, which updates
/// the status item again — an infinite loop that pins a core at 100%.
/// Persisting here, and only when the value genuinely changes, breaks it.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    private enum Keys {
        static let menuBarEnabled = "cleaner.menuBarEnabled"
    }

    var menuBarEnabled: Bool {
        didSet {
            guard menuBarEnabled != oldValue else { return }
            UserDefaults.standard.set(menuBarEnabled, forKey: Keys.menuBarEnabled)
        }
    }

    private init() {
        menuBarEnabled = UserDefaults.standard
            .object(forKey: Keys.menuBarEnabled) as? Bool ?? true
    }
}
