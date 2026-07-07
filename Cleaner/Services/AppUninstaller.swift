#if os(macOS)
import Foundation
import AppKit

struct InstalledApp: Identifiable {
    let url: URL
    let name: String
    let bundleID: String
    let executableName: String
    let version: String?
    var bundleBytes: Int64
    var id: URL { url }
}

struct AppRemnant: Identifiable {
    let url: URL
    /// What this is — "Caches", "Preferences", "Launch agent"…
    let kind: String
    let bytes: Int64
    /// Lives outside the user's home; removal needs the admin prompt.
    let requiresAdmin: Bool
    /// launchd plists are booted out before removal.
    let isLaunchItem: Bool
    var id: URL { url }
}

/// Finds every trace an app leaves on the system — the AppCleaner problem —
/// and removes the app plus its remnants. User-level files go to the Trash;
/// system-level leftovers are removed through one admin prompt.
@MainActor
@Observable
final class AppUninstaller {
    var apps: [InstalledApp] = []
    var scanningApps = false
    var remnants: [AppRemnant] = []
    var scanningRemnants = false
    var uninstalling = false
    var lastError: String?
    var lastMessage: String?

    /// Directories user-level remnants must live under to be deletable —
    /// a wrong match outside these can never be touched.
    nonisolated private static let userRemnantRoot = "Library/"
    /// System locations remnants may be removed from with admin rights.
    nonisolated private static let adminRemnantRoots = [
        "/Library/Application Support/",
        "/Library/LaunchAgents/",
        "/Library/LaunchDaemons/",
        "/Library/Preferences/",
        "/var/db/receipts/",
    ]

    func scanApps() async {
        guard !scanningApps else { return }
        scanningApps = true
        lastError = nil

        let found = await Task.detached(priority: .userInitiated) {
            Self.listApps()
        }.value
        apps = found
        scanningApps = false
    }

    func scanRemnants(for app: InstalledApp) async {
        guard !scanningRemnants else { return }
        scanningRemnants = true
        remnants = []
        let found = await Task.detached(priority: .userInitiated) {
            Self.findRemnants(for: app)
        }.value
        remnants = found
        scanningRemnants = false
    }

    func runningApplication(bundleID: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }
    }

    /// Returns bytes freed, or nil if another uninstall is running.
    func uninstall(app: InstalledApp, remnants selection: [AppRemnant]) async -> Int64? {
        guard !uninstalling else { return nil }
        if let running = runningApplication(bundleID: app.bundleID) {
            lastError = "\(app.name) is still running — quit it first (\(running.processIdentifier))."
            return 0
        }
        uninstalling = true
        defer { uninstalling = false }

        let outcome = await Task.detached(priority: .userInitiated) {
            Self.performUninstall(app: app, remnants: selection)
        }.value

        if !outcome.failures.isEmpty {
            lastError = "Couldn't remove: \(outcome.failures.prefix(4).joined(separator: ", "))"
                + (outcome.failures.count > 4 ? " and \(outcome.failures.count - 4) more" : "")
        }
        if outcome.removedApp {
            apps.removeAll { $0.id == app.id }
            lastMessage = "\(app.name) uninstalled — freed \(Format.bytes(outcome.freed))."
        }
        remnants = []
        return outcome.freed
    }

    // MARK: - Discovery (runs off the main actor)

    nonisolated private static func listApps() -> [InstalledApp] {
        let fm = FileManager.default
        var candidates: [URL] = []
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            fm.homeDirectoryForCurrentUser.appending(path: "Applications"),
        ]
        for root in roots {
            let children = (try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            candidates += children.filter { $0.pathExtension == "app" }
        }

        let ownBundleID = Bundle.main.bundleIdentifier ?? ""
        var apps: [InstalledApp] = []
        for url in candidates {
            guard let bundle = Bundle(url: url),
                  let bundleID = bundle.bundleIdentifier else { continue }
            // Apple's own apps are SIP-protected and shouldn't be offered.
            guard !bundleID.hasPrefix("com.apple.") else { continue }
            guard bundleID != ownBundleID else { continue }
            let info = bundle.infoDictionary ?? [:]
            let name = (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? url.deletingPathExtension().lastPathComponent
            apps.append(InstalledApp(
                url: url,
                name: name,
                bundleID: bundleID,
                executableName: (info["CFBundleExecutable"] as? String) ?? name,
                version: info["CFBundleShortVersionString"] as? String,
                bundleBytes: 0
            ))
        }

        // Bundle sizes in parallel — a full tree walk per app.
        let lock = NSLock()
        var sizes = [Int: Int64](minimumCapacity: apps.count)
        DispatchQueue.concurrentPerform(iterations: apps.count) { index in
            let size = CacheScanner.directorySize(apps[index].url)
            lock.lock()
            sizes[index] = size
            lock.unlock()
        }
        for (index, size) in sizes {
            apps[index].bundleBytes = size
        }
        return apps.sorted { $0.bundleBytes > $1.bundleBytes }
    }

    nonisolated private static func findRemnants(for app: InstalledApp) -> [AppRemnant] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let bundleID = app.bundleID
        var results: [AppRemnant] = []
        var seen = Set<URL>()

        func add(_ url: URL, kind: String, admin: Bool = false, launchItem: Bool = false) {
            let standardized = url.standardizedFileURL
            guard !seen.contains(standardized),
                  fm.fileExists(atPath: standardized.path) else { return }
            seen.insert(standardized)
            results.append(AppRemnant(
                url: standardized,
                kind: kind,
                bytes: CacheScanner.directorySize(standardized),
                requiresAdmin: admin,
                isLaunchItem: launchItem
            ))
        }

        /// Name matches a remnant when it IS the bundle ID, extends it
        /// ("com.foo.app.helper"), or is one of its file forms.
        func matchesBundleID(_ name: String) -> Bool {
            name == bundleID
                || name.hasPrefix(bundleID + ".")
                || name.hasPrefix(bundleID + "-")
        }
        /// Exact app-name folder match, guarded against short generic names.
        func matchesAppName(_ name: String) -> Bool {
            app.name.count >= 4 && name.caseInsensitiveCompare(app.name) == .orderedSame
        }

        // Fixed, bundle-ID-exact locations.
        add(home.appending(path: "Library/Containers/\(bundleID)"), kind: "App container")
        add(home.appending(path: "Library/Saved Application State/\(bundleID).savedState"), kind: "Saved state")
        add(home.appending(path: "Library/Application Scripts/\(bundleID)"), kind: "App scripts")
        add(home.appending(path: "Library/Cookies/\(bundleID).binarycookies"), kind: "Cookies")
        add(home.appending(path: "Library/HTTPStorages/\(bundleID)"), kind: "HTTP storage")
        add(home.appending(path: "Library/WebKit/\(bundleID)"), kind: "WebKit data")

        // Folders matched by bundle ID or exact app name.
        let matchedDirs: [(path: String, kind: String)] = [
            ("Library/Application Support", "App Support"),
            ("Library/Caches", "Caches"),
            ("Library/Logs", "Logs"),
        ]
        for dir in matchedDirs {
            let parent = home.appending(path: dir.path)
            for child in (try? fm.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil
            )) ?? [] {
                let name = child.lastPathComponent
                if matchesBundleID(name) || matchesAppName(name) {
                    add(child, kind: dir.kind)
                }
            }
        }

        // Preferences: <bundleID>.plist and friends, plus ByHost variants.
        for prefDir in ["Library/Preferences", "Library/Preferences/ByHost"] {
            let parent = home.appending(path: prefDir)
            for child in (try? fm.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil
            )) ?? [] where matchesBundleID(child.deletingPathExtension().lastPathComponent) {
                add(child, kind: "Preferences")
            }
        }

        // Group containers carry a team-ID prefix: "TEAMID.com.foo.app" or
        // "TEAMID.appname". Match on the bundle ID, or on the whole suffix
        // after the team ID equaling the app name (e.g. "BQR82RBBHL.slack").
        // Deliberately NOT team-ID-alone: vendors share one team across
        // apps, and Office-wide containers must survive removing just Excel.
        let groupContainers = home.appending(path: "Library/Group Containers")
        for child in (try? fm.contentsOfDirectory(
            at: groupContainers, includingPropertiesForKeys: nil
        )) ?? [] {
            let name = child.lastPathComponent
            let suffix = name.split(separator: ".", maxSplits: 1)
                .dropFirst().first.map(String.init) ?? ""
            if name.contains(bundleID)
                || (app.name.count >= 4 && suffix.caseInsensitiveCompare(app.name) == .orderedSame) {
                add(child, kind: "Group container")
            }
        }

        // User launch agents.
        let userAgents = home.appending(path: "Library/LaunchAgents")
        for child in (try? fm.contentsOfDirectory(
            at: userAgents, includingPropertiesForKeys: nil
        )) ?? [] where matchesBundleID(child.deletingPathExtension().lastPathComponent) {
            add(child, kind: "Launch agent", launchItem: true)
        }

        // Crash reports are named "<Executable>-2026-07-07-….ips".
        let reports = home.appending(path: "Library/Logs/DiagnosticReports")
        for child in (try? fm.contentsOfDirectory(
            at: reports, includingPropertiesForKeys: nil
        )) ?? [] where child.lastPathComponent.hasPrefix(app.executableName + "-") {
            add(child, kind: "Crash reports")
        }

        // System-level leftovers — removed via one admin prompt.
        let systemDirs: [(path: String, kind: String, launch: Bool)] = [
            ("/Library/Application Support", "App Support (system)", false),
            ("/Library/LaunchAgents", "Launch agent (all users)", true),
            ("/Library/LaunchDaemons", "Launch daemon", true),
            ("/Library/Preferences", "Preferences (system)", false),
        ]
        for dir in systemDirs {
            let parent = URL(fileURLWithPath: dir.path)
            for child in (try? fm.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil
            )) ?? [] {
                let name = child.lastPathComponent
                let stem = child.deletingPathExtension().lastPathComponent
                if matchesBundleID(name) || matchesBundleID(stem)
                    || (dir.kind == "App Support (system)" && matchesAppName(name)) {
                    add(child, kind: dir.kind, admin: true, launchItem: dir.launch)
                }
            }
        }
        // Installer receipts.
        let receipts = URL(fileURLWithPath: "/var/db/receipts")
        for child in (try? fm.contentsOfDirectory(
            at: receipts, includingPropertiesForKeys: nil
        )) ?? [] where matchesBundleID(child.deletingPathExtension().lastPathComponent) {
            add(child, kind: "Install receipt", admin: true)
        }

        return results.sorted { $0.bytes > $1.bytes }
    }

    // MARK: - Removal (runs off the main actor)

    private struct UninstallOutcome {
        var freed: Int64 = 0
        var failures: [String] = []
        var removedApp = false
    }

    nonisolated private static func performUninstall(
        app: InstalledApp, remnants: [AppRemnant]
    ) -> UninstallOutcome {
        let fm = FileManager.default
        var outcome = UninstallOutcome()
        let homePrefix = fm.homeDirectoryForCurrentUser
            .appending(path: userRemnantRoot).standardizedFileURL.path + "/"

        // 1. User-level remnants → Trash (launch agents booted out first).
        for remnant in remnants where !remnant.requiresAdmin {
            // Safety rail: a matcher bug must never delete outside ~/Library.
            guard remnant.url.path.hasPrefix(homePrefix) else {
                outcome.failures.append(remnant.url.lastPathComponent)
                continue
            }
            if remnant.isLaunchItem {
                _ = runProcess("/bin/launchctl", ["bootout", "gui/\(getuid())", remnant.url.path])
            }
            do {
                try fm.trashItem(at: remnant.url, resultingItemURL: nil)
                outcome.freed += remnant.bytes
            } catch {
                outcome.failures.append(remnant.url.lastPathComponent)
            }
        }

        // 2. System-level remnants → one combined admin command.
        let adminRemnants = remnants.filter(\.requiresAdmin).filter { remnant in
            adminRemnantRoots.contains { remnant.url.path.hasPrefix($0) }
        }
        if !adminRemnants.isEmpty {
            var commands: [String] = []
            for remnant in adminRemnants where remnant.isLaunchItem {
                commands.append("launchctl bootout system \(AdminShell.quote(remnant.url.path)) || true")
            }
            for remnant in adminRemnants {
                commands.append("rm -rf \(AdminShell.quote(remnant.url.path))")
            }
            if AdminShell.run(commands.joined(separator: "; ")) {
                outcome.freed += adminRemnants.map(\.bytes).reduce(0, +)
            } else {
                outcome.failures.append("system-level items (admin authorization failed)")
            }
        }

        // 3. Flush cached preferences so cfprefsd can't resurrect the plist.
        _ = runProcess("/usr/bin/defaults", ["delete", app.bundleID])

        // 4. The app bundle itself, last — a failure above leaves the app
        // intact and re-scannable.
        do {
            try fm.trashItem(at: app.url, resultingItemURL: nil)
            outcome.freed += app.bundleBytes
            outcome.removedApp = true
        } catch {
            // Root-owned installs can't be trashed; tightly-scoped admin rm.
            if app.url.path.hasPrefix("/Applications/"),
               app.url.pathExtension == "app",
               AdminShell.run("rm -rf \(AdminShell.quote(app.url.path))") {
                outcome.freed += app.bundleBytes
                outcome.removedApp = true
            } else {
                outcome.failures.append(app.name)
            }
        }
        return outcome
    }

    @discardableResult
    nonisolated private static func runProcess(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
#endif
