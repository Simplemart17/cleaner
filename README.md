# Cleaner

A personal SwiftUI app for Mac, iPhone, and iPad that finds and removes what wastes storage, and shows what makes the system slow.

One shared codebase, two targets:

| | iPhone / iPad | Mac |
|---|---|---|
| Storage overview + **where-did-my-space-go** category breakdown | ✅ | ✅ |
| **Smart Scan** — one click runs every safe cleaner, one combined total | — | ✅ |
| Duplicate & similar photos, **duplicate videos**, **blurry-photo detection**, screenshots, large videos | ✅ | ✅ |
| Duplicate files by content (SHA-256), **across multiple folders / whole home** | ✅ | ✅ |
| Large-file finder | ✅ | ✅ |
| Storage Map — zoomable treemap of any folder, every file drawn to scale | — | ✅ |
| Caches, logs, Xcode junk, old device backups, Trash | — | ✅ |
| System Data breakdown — TM local snapshots, container/Electron caches, temp, unified logs, VM images | — | ✅ |
| App uninstaller — removes an app plus every remnant (containers, prefs, caches, launch items, receipts) | — | ✅ |
| **Leftover finder** — data from apps you already deleted (reverse uninstall) | — | ✅ |
| **Video compression** — shrink big videos instead of deleting them | ✅ | ✅ |
| **Storage trend** — how fast you're filling up and roughly when you run out | ✅ | ✅ |
| **Menu-bar readout** — free space and memory pressure at a glance | — | ✅ |
| **Scheduled scans + low-storage alerts** | — | ✅ |
| **Diagnostics** — runs every system tool and reports what actually happened | ✅ | ✅ |
| Developer caches (npm, Gradle, Maven, cargo, Go, CocoaPods, Homebrew…) | — | ✅ |
| Startup items — launchd agents/daemons **+ modern SMAppService/BTM login items**, non-destructive enable/disable | — | ✅ |
| **Maintenance** — flush DNS, rebuild Launch Services, reindex Spotlight, run periodic scripts | — | ✅ |
| Live memory pressure, swap, CPU load, heaviest processes, **quit/force-quit a process** | — | ✅ |
| Free inactive memory (`purge`, asks for admin password) | — | ✅ |
| **Protected-items ignore list** every cleaner respects | ✅ | ✅ |
| **Persisted cleanup history with one-click Put Back (undo)** | ✅ | ✅ |
| Session-wide "Reclaimed" ticker | ✅ | ✅ |

## Building

Requires Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
xcodegen generate        # regenerates Cleaner.xcodeproj from project.yml
open Cleaner.xcodeproj
```

- **Mac**: run the `Cleaner-macOS` scheme. The target is intentionally *not* sandboxed so it can measure and clean `~/Library`, audit launch items, and list processes.
- **iPhone/iPad**: run the `Cleaner-iOS` scheme in the simulator, or select your team in Signing & Capabilities to install on a device.

The `.xcodeproj` is generated — edit `project.yml`, not the project file.

## Why iOS has no RAM/system cleaner

The iOS sandbox is enforced by the operating system, not by App Store review — even a personally sideloaded app cannot read other apps' files or free their memory. iOS suspends background apps and reclaims RAM automatically, so on iPhone/iPad the real wins are storage: duplicate photos, screenshots, large videos, and duplicate files, which this app covers. The deep system tools (caches, startup items, processes, purge) are macOS-only because that's where they can genuinely work.

## Safety model

- Photo deletions go through the Photos framework → **Recently Deleted** (recoverable ~30 days).
- File and cache deletions go to the **Trash** whenever the location supports it.
- Emptying the Trash is the only permanent delete, and is labeled as such.
- Duplicate groups always keep one copy unselected ("Best" / "Oldest").
- Disabling a startup item moves its plist to the Trash — put it back to undo.
