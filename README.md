# Cleaner

A personal SwiftUI app for Mac, iPhone, and iPad that finds and removes what wastes storage, and shows what makes the system slow.

One shared codebase, two targets:

| | iPhone / iPad | Mac |
|---|---|---|
| Storage overview + recommendations | ✅ | ✅ |
| Duplicate & similar photos (perceptual hash), screenshots, large videos | ✅ | ✅ |
| Duplicate files by content (SHA-256, any folder) | ✅ | ✅ |
| Large-file finder | ✅ | ✅ |
| Storage Map — zoomable treemap of any folder, every file drawn to scale | — | ✅ |
| Caches, logs, Xcode junk, old device backups, Trash | — | ✅ |
| System Data breakdown — TM local snapshots, container/Electron caches, temp, unified logs, VM images | — | ✅ |
| App uninstaller — removes an app plus every remnant (containers, prefs, caches, launch items, receipts) | — | ✅ |
| Startup items audit (launch agents/daemons) + disable | — | ✅ |
| Live memory pressure, swap, CPU load, heaviest processes | — | ✅ |
| Free inactive memory (`purge`, asks for admin password) | — | ✅ |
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
