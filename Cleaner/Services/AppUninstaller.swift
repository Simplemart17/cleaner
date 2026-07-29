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

/// Leftover data whose owning app is no longer installed anywhere.
struct OrphanRemnant: Identifiable {
    let url: URL
    /// The reverse-DNS identifier the folder/file is named after.
    let bundleID: String
    let kind: String
    let bytes: Int64
    let lastUsed: Date
    var id: URL { url }

    var ageDescription: String {
        let days = Int(Date().timeIntervalSince(lastUsed) / 86400)
        if days < 1 { return "modified today" }
        if days < 30 { return "\(days) day\(days == 1 ? "" : "s") old" }
        if days < 365 { return "\(days / 30) month\(days / 30 == 1 ? "" : "s") old" }
        let years = days / 365
        return "\(years) year\(years == 1 ? "" : "s") old"
    }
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

    /// Reverse pass: leftovers from apps that are already gone.
    var orphans: [OrphanRemnant] = []
    var scanningOrphans = false
    var orphanBytes: Int64 { orphans.map(\.bytes).reduce(0, +) }

    /// Directories user-level remnants must live under to be deletable —
    /// a wrong match outside these can never be touched.
    nonisolated private static let userRemnantRoot = "Library/"
    /// System locations remnants may be removed from with admin rights.
    nonisolated private static let adminRemnantRoots = [
        "/Library/Application Support/",
        "/Library/LaunchAgents/",
        "/Library/LaunchDaemons/",
        "/Library/PrivilegedHelperTools/",
        "/Library/Preferences/",
        "/var/db/receipts/",
    ]

    /// Shared vendor folders named like a product — never delete these by
    /// display-name alone; only an exact bundle-ID match is trustworthy.
    nonisolated private static let sharedVendorNames: Set<String> = [
        "google", "microsoft", "adobe", "mozilla", "apple", "logitech",
        "oracle", "amazon", "dropbox", "zoom.us", "crashpad", "app store",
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

    // MARK: - Reverse uninstall (leftovers from deleted apps)

    func scanOrphans() async {
        guard !scanningOrphans else { return }
        scanningOrphans = true
        lastError = nil
        let exclusions = Exclusions.shared.snapshot()

        // Three phases, so NSWorkspace is only ever touched on the main actor
        // and expensive directory sizing only runs for genuine orphans.
        // 1. Enumerate candidates and installed identifiers off the main actor.
        let scan = await Task.detached(priority: .userInitiated) {
            (candidates: Self.orphanCandidates(exclusions: exclusions),
             installed: Self.installedBundleIDs())
        }.value

        // 2. Decide ownership here — Launch Services is the authority, and it
        //    finds apps nested where a directory scan never would.
        let unowned = scan.candidates.filter { candidate in
            !Self.isOwned(candidate.bundleID, installed: scan.installed)
        }

        // 3. Size only what survived.
        let measured = await Task.detached(priority: .userInitiated) {
            Self.measure(unowned)
        }.value

        orphans = measured
        scanningOrphans = false
    }

    /// Launch Services resolves identifiers to apps anywhere on disk —
    /// including bundles nested inside other apps and frameworks, which a
    /// folder scan misses. Must run on the main actor.
    private static func isOwned(_ bundleID: String, installed: Set<String>) -> Bool {
        if installed.contains(bundleID) { return true }
        // Helpers and extensions live under their app's namespace.
        if installed.contains(where: { bundleID.hasPrefix($0 + ".") }) { return true }
        // Anything Apple ships, whether or not it has a visible .app.
        if bundleID == "com.apple" || bundleID.hasPrefix("com.apple.") { return true }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil { return true }
        return false
    }

    /// Moves selected leftovers to the Trash (never permanent) and logs them
    /// so they can be put back from History.
    @discardableResult
    func removeOrphans(_ selection: [OrphanRemnant]) async -> Int64 {
        guard !uninstalling else { return 0 }
        uninstalling = true
        defer { uninstalling = false }

        let outcome = await Task.detached(priority: .userInitiated) {
            () -> (freed: Int64, removed: Set<URL>, items: [HistoryItem], failures: [String]) in
            var freed: Int64 = 0
            var removed = Set<URL>()
            var items: [HistoryItem] = []
            var failures: [String] = []
            for orphan in selection {
                let result = TrashService.trash(orphan.url)
                if result.ok {
                    freed += orphan.bytes
                    removed.insert(orphan.url)
                    items.append(HistoryItem(
                        originalPath: orphan.url.path,
                        trashedPath: result.trashedURL?.path,
                        permanent: result.permanent
                    ))
                } else {
                    failures.append(orphan.url.lastPathComponent)
                }
            }
            return (freed, removed, items, failures)
        }.value

        if !outcome.failures.isEmpty {
            lastError = "Couldn't remove: \(outcome.failures.prefix(3).joined(separator: ", "))"
        }
        if !outcome.items.isEmpty {
            CleanupHistory.shared.record(
                tool: "Leftover Files",
                summary: "Removed \(outcome.items.count) leftovers from uninstalled apps",
                freed: outcome.freed, items: outcome.items
            )
        }
        orphans.removeAll { outcome.removed.contains($0.url) }
        return outcome.freed
    }

    /// Every bundle identifier found by scanning the standard app locations.
    /// Read with PropertyListSerialization (thread-safe) so this can run off
    /// the main actor.
    nonisolated private static func installedBundleIDs() -> Set<String> {
        var ids = Set<String>()
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Applications"),
            URL(fileURLWithPath: "/System/Applications/Utilities"),
            URL(fileURLWithPath: "/System/Library/CoreServices"),
            fm.homeDirectoryForCurrentUser.appending(path: "Applications"),
        ]
        for root in roots {
            let children = (try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            for child in children where child.pathExtension == "app" {
                let plistURL = child.appending(path: "Contents/Info.plist")
                guard let data = try? Data(contentsOf: plistURL),
                      let info = try? PropertyListSerialization.propertyList(
                          from: data, format: nil) as? [String: Any],
                      let id = info["CFBundleIdentifier"] as? String else { continue }
                ids.insert(id)
            }
        }
        return ids
    }

    /// A leftover counts as orphaned only when its name is a well-formed
    /// reverse-DNS bundle ID that no installed app claims — directly or as a
    /// parent namespace. Folders named after a product ("Google", "Code") are
    /// deliberately NOT flagged: they're shared by vendors and frameworks, and
    /// a false positive there costs real user data.
    /// A candidate leftover, before ownership has been decided.
    struct OrphanCandidate {
        let url: URL
        let bundleID: String
        let kind: String
    }

    nonisolated private static func orphanCandidates(
        exclusions: ExclusionSnapshot
    ) -> [OrphanCandidate] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var results: [OrphanCandidate] = []

        func looksLikeBundleID(_ name: String) -> Bool {
            // Reverse-DNS with at least three components, so a product-named
            // folder ("Google") can never qualify.
            guard name.split(separator: ".").count >= 3, !name.hasPrefix(".") else { return false }
            let allowed = CharacterSet(charactersIn:
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
            return name.unicodeScalars.allSatisfy(allowed.contains)
        }

        let locations: [(path: String, kind: String, stripExtension: Bool)] = [
            ("Library/Application Support", "App Support", false),
            ("Library/Caches", "Caches", false),
            ("Library/Containers", "Container", false),
            ("Library/HTTPStorages", "HTTP storage", true),
            ("Library/WebKit", "WebKit data", false),
            ("Library/Saved Application State", "Saved state", true),
            ("Library/Preferences", "Preferences", true),
            ("Library/Application Scripts", "App scripts", false),
            ("Library/Logs", "Logs", false),
        ]

        for location in locations {
            let parent = home.appending(path: location.path)
            let children = (try? fm.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )) ?? []
            for child in children {
                if exclusions.isExcluded(child) { continue }
                let name = location.stripExtension
                    ? child.deletingPathExtension().lastPathComponent
                    : child.lastPathComponent
                guard looksLikeBundleID(name) else { continue }
                results.append(OrphanCandidate(url: child, bundleID: name, kind: location.kind))
            }
        }

        // Launch agents whose program no longer exists are pure dead weight —
        // launchd still tries to start them at every login.
        let agents = home.appending(path: "Library/LaunchAgents")
        for child in (try? fm.contentsOfDirectory(
            at: agents, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? [] where child.pathExtension == "plist" {
            if exclusions.isExcluded(child) { continue }
            guard let data = try? Data(contentsOf: child),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                    as? [String: Any] else { continue }
            let label = (plist["Label"] as? String)
                ?? child.deletingPathExtension().lastPathComponent
            let program = (plist["Program"] as? String)
                ?? (plist["ProgramArguments"] as? [String])?.first
            // Only flag when the executable is genuinely missing. The path
            // must be absolute to conclude anything: a bare command name is
            // resolved elsewhere, so its absence from disk proves nothing.
            guard let program, program.hasPrefix("/"),
                  !fm.fileExists(atPath: program),
                  !label.hasPrefix("com.apple.") else { continue }
            results.append(OrphanCandidate(
                url: child, bundleID: label, kind: "Broken launch agent"
            ))
        }

        return results
    }

    /// Sizes the confirmed orphans. Runs off the main actor — a container can
    /// hold tens of gigabytes and takes real time to walk.
    nonisolated private static func measure(_ candidates: [OrphanCandidate]) -> [OrphanRemnant] {
        var results: [OrphanRemnant] = []
        for candidate in candidates {
            let size = CacheScanner.directorySize(candidate.url)
            // Broken launch agents matter regardless of their trivial size.
            let isLaunchAgent = candidate.kind == "Broken launch agent"
            guard isLaunchAgent || size > 1024 * 1024 else { continue }
            let modified = (try? candidate.url.resourceValues(
                forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            results.append(OrphanRemnant(
                url: candidate.url, bundleID: candidate.bundleID, kind: candidate.kind,
                bytes: max(size, 1), lastUsed: modified
            ))
        }
        return results.sorted { $0.bytes > $1.bytes }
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
            // The bare "com.apple" (no trailing dot) must be excluded too, or
            // its remnant matcher would sweep every com.apple.* system file.
            guard bundleID != "com.apple", !bundleID.hasPrefix("com.apple.") else { continue }
            guard bundleID != ownBundleID else { continue }
            // CFBundleIdentifier is read from the app's Info.plist and is
            // interpolated into filesystem paths, so it's untrusted input.
            // Apple restricts it to alphanumerics, '-', and '.'. Reject
            // anything else — especially "/" and ".." that could traverse out
            // of ~/Library and past the deletion guards.
            let allowed = CharacterSet(charactersIn:
                "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-")
            guard !bundleID.isEmpty,
                  !bundleID.contains(".."),
                  bundleID.unicodeScalars.allSatisfy(allowed.contains) else { continue }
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

        /// True only for the app's own reverse-DNS files: the bundle ID
        /// itself, or a sub-namespace helper on a dot boundary
        /// ("com.foo.app.helper", "com.foo.app.<UUID>.plist"). Deliberately
        /// NOT the "<id>-" form (hyphens belong to *sibling* bundle IDs like
        /// "com.foo.tool-helper") and never an Apple file.
        func matchesBundleID(_ name: String) -> Bool {
            guard name != "com.apple", !name.hasPrefix("com.apple.") else { return false }
            if name == bundleID { return true }
            // Only a specific (3+ component) ID may claim a sub-namespace, so
            // "com" or "com.apple" can't sweep a whole vendor's files.
            guard bundleID.filter({ $0 == "." }).count >= 2 else { return false }
            return name.hasPrefix(bundleID + ".")
        }
        /// bundleID appearing as whole dot-delimited components inside a
        /// team-prefixed group-container name — so "com.foo.app" can't
        /// swallow a sibling "com.foo.application".
        func containsBundleIDComponents(_ name: String) -> Bool {
            guard bundleID.filter({ $0 == "." }).count >= 2 else { return false }
            var start = name.startIndex
            while let r = name.range(of: bundleID, range: start..<name.endIndex) {
                let leftOK = r.lowerBound == name.startIndex
                    || name[name.index(before: r.lowerBound)] == "."
                let rightOK = r.upperBound == name.endIndex
                    || name[r.upperBound] == "." || name[r.upperBound] == "-"
                if leftOK && rightOK { return true }
                start = name.index(after: r.lowerBound)
            }
            return false
        }
        /// Exact app-name folder match for USER-LEVEL (trash, recoverable)
        /// remnants only. Guarded against short generic names and shared
        /// vendor folders. Never used to authorize a root delete.
        func matchesAppName(_ name: String) -> Bool {
            guard app.name.count >= 4,
                  !Self.sharedVendorNames.contains(app.name.lowercased()) else { return false }
            return name.caseInsensitiveCompare(app.name) == .orderedSame
        }

        // Bundle-ID-keyed locations. Scanned as children (not exact paths)
        // so sandboxed apps' per-XPC-service sub-containers
        // ("com.foo.app.QuickLookExtension") are caught too. matchesBundleID
        // handles the .savedState / .binarycookies suffixes via its dot rule.
        let idKeyedDirs: [(path: String, kind: String)] = [
            ("Library/Containers", "App container"),
            ("Library/Saved Application State", "Saved state"),
            ("Library/Application Scripts", "App scripts"),
            ("Library/Cookies", "Cookies"),
            ("Library/HTTPStorages", "HTTP storage"),
            ("Library/WebKit", "WebKit data"),
        ]
        for dir in idKeyedDirs {
            let parent = home.appending(path: dir.path)
            for child in (try? fm.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil
            )) ?? [] where matchesBundleID(child.deletingPathExtension().lastPathComponent)
                || matchesBundleID(child.lastPathComponent) {
                add(child, kind: dir.kind)
            }
        }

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
            if containsBundleIDComponents(name)
                || (app.name.count >= 4
                    && !Self.sharedVendorNames.contains(app.name.lowercased())
                    && suffix.caseInsensitiveCompare(app.name) == .orderedSame) {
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

        // Crash reports are named "<Executable>-2026-07-07-….ips". Skip
        // generic runtime executable names shared across unrelated apps.
        let genericExecutables: Set<String> = [
            "electron", "helper", "renderer", "main", "node", "python",
            "java", "ruby", "perl", "app", "launcher", "updater",
        ]
        if app.executableName.count >= 4,
           !genericExecutables.contains(app.executableName.lowercased()) {
            let reports = home.appending(path: "Library/Logs/DiagnosticReports")
            for child in (try? fm.contentsOfDirectory(
                at: reports, includingPropertiesForKeys: nil
            )) ?? [] where child.lastPathComponent.hasPrefix(app.executableName + "-") {
                add(child, kind: "Crash reports")
            }
        }

        // System-level leftovers — removed permanently via one admin prompt,
        // so matching is bundle-ID-ONLY (a reverse-DNS ownership signal).
        // Display-name matching is never allowed to authorize a root delete.
        let systemDirs: [(path: String, kind: String, launch: Bool)] = [
            ("/Library/Application Support", "App Support (system)", false),
            ("/Library/LaunchAgents", "Launch agent (all users)", true),
            ("/Library/LaunchDaemons", "Launch daemon", true),
            ("/Library/PrivilegedHelperTools", "Privileged helper", false),
            ("/Library/Preferences", "Preferences (system)", false),
        ]
        for dir in systemDirs {
            let parent = URL(fileURLWithPath: dir.path)
            for child in (try? fm.contentsOfDirectory(
                at: parent, includingPropertiesForKeys: nil
            )) ?? [] {
                let name = child.lastPathComponent
                let stem = child.deletingPathExtension().lastPathComponent
                if matchesBundleID(name) || matchesBundleID(stem) {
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
            if AdminShell.run(commands.joined(separator: "; ")).ok {
                // rm -rf can exit 0 while leaving a locked path behind — only
                // credit remnants that are actually gone, and report the rest.
                for remnant in adminRemnants {
                    if fm.fileExists(atPath: remnant.url.path) {
                        outcome.failures.append(remnant.url.lastPathComponent)
                    } else {
                        outcome.freed += remnant.bytes
                    }
                }
            } else {
                outcome.failures.append("system-level items (admin authorization failed)")
            }
        }

        // 3. Flush cached preferences so cfprefsd can't resurrect the plist —
        //    only when the user actually chose to remove Preferences, since
        //    `defaults delete` permanently drops the domain's backing file.
        if remnants.contains(where: { $0.kind == "Preferences" }) {
            _ = runProcess("/usr/bin/defaults", ["delete", app.bundleID])
        }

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
               AdminShell.run("rm -rf \(AdminShell.quote(app.url.path))").ok {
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
        Shell.run(tool, arguments, timeout: 60).ok
    }
}
#endif
