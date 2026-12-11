# PwareCleaner

PwareCleaner — fork de Pearcleaner (https://github.com/alienator88/Pearcleaner) par alienator88, sous licence Apache 2.0 avec Commons Clause (voir [LICENSE.md](LICENSE.md)).

<p align="center">
   <img src="PwareCleaner%20Resources/icon.svg" align="center" width="160" height="160" alt="PwareCleaner icon" />
</p>

A free, source-available Mac app cleaner. PwareCleaner is a personal fork that keeps the original app working on current macOS releases, with updated dependencies and security fixes. All credit for the original app goes to its author, alienator88 (Alin Lupascu).

The app was first called AppleCleaner (former name). It was renamed PwareCleaner, with a new icon, because Apple's [guidelines for using its trademarks](https://www.apple.com/legal/intellectual-property/guidelinesfor3rdparties.html) do not allow a variation of an Apple trademark in a product name, nor an image of a real apple. At its first launch, PwareCleaner takes over the settings and the delete history of AppleCleaner (former name).

### What changed in this fork
- Builds with current Xcode on macOS 27, dependencies updated and pinned (AlinFoundation is vendored in `Packages/AlinFoundation`).
- Signing uses your own team, configured locally (see *Building from source*).
- The privileged helper only accepts connections from this app (code signing requirement with bundle identifier and team).
- The in-app updater verifies the downloaded app's signature (same bundle identifier and team) before replacing anything, and refuses downgrades.
- Leftovers found in personal folders (Documents, Desktop, home folder…) are listed with a warning but never selected automatically.

### Table of Contents:
[Features](#features) | [Screenshots](#screenshots) | [Requirements](#requirements) | [Building from source](#building-from-source) | [Issues](#issues) | [Translations](#translations) | [License](#license) | [Thanks](#thanks)

## Features
### Core
- **App Uninstall • Orphaned File Search • Development Environment Manager • File Search • Homebrew Manager • App Lipo • PKG Manager • Plugin Manager • Services Manager • Apps Updater** 
- Drag/drop apps, CLI support, and deep link automation ([original guide](https://github.com/alienator88/Pearcleaner/wiki/Deep-Link-Guide); in PwareCleaner the URL scheme is `pwarecleaner://`)
- List or Grid view with badges for web/iOS apps
- Finder Extension for right-click uninstall
- PwareCleaner self-uninstall and other options

### Utilities
- Prune unused app translations, keeping only preferred languages
- Strip unneeded architectures from universal apps without requirement of lipo binary from xcode tools
- **Sentinel Monitor**: Automatic cleanup when apps hit Trash (~2MB RAM)
- Export app bundles and file lists
- Basic Steam games support

### Customization
- Theme system with custom colors
- Include/exclude directories for searching
- Adjustable search sensitivity

## Screenshots

These screenshots come from the original app, Pearcleaner. PwareCleaner keeps the same interface, with its own name and icon.

<img src="https://github.com/user-attachments/assets/5095d30c-3665-4b24-bf00-756baac59026" align="left" width="400" />
<img src="https://github.com/user-attachments/assets/e9841914-613e-4206-b0bd-07963bf27507" align="center" width="400" />
<p></p>
<img src="https://github.com/user-attachments/assets/c35258c2-2886-412c-a4c4-3c5e343e7a2c" align="left" width="400" />
<img src="https://github.com/user-attachments/assets/e6253ce4-b1e4-4851-a2c2-46b1f1e128cb" align="center" width="400" />


## Requirements
> [!NOTE]
> - Full Disk permission to search for files
> - Privileged Helper to perform actions on system folders

| macOS Version | Codename | Status |
|---------------|----------|--------|
| 13.x and earlier | Ventura | Not supported |
| 14.x          | Sonoma   | Minimum version of the build, not tested with this fork |
| 15.x          | Sequoia  | Not tested with this fork |
| 26.x          | Tahoe    | Not tested with this fork |
| 27.x          | Golden Gate | ✅ Tested on 27.3 |

> The app is built for macOS 14.0 or later. This fork has only been run on macOS 27.3.

## Building from source
1. Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` (ignored by git) and set `DEVELOPMENT_TEAM` to your own Apple team ID.
2. Open `PwareCleaner.xcodeproj` and build the `PwareCleaner Debug` scheme.
3. Enable the privileged helper and Sentinel from the app's Settings, then allow PwareCleaner in System Settings > General > Login Items & Extensions.

## Issues
Please report problems with this fork [here](https://github.com/nicolasdevineau/PwareCleaner/issues). This is a personal project maintained on a best-effort basis.

## Translations
Translations come from the original project's contributors. See the original discussion: https://github.com/alienator88/Pearcleaner/discussions/137

## License
> [!IMPORTANT]
> PwareCleaner, like the original project, is licensed under Apache 2.0 with [Commons Clause](https://commonsclause.com/). You can use, modify and share the source, but any form of monetization of the app or of modified versions is prohibited. See [LICENSE.md](LICENSE.md).

### Changes made in this fork
Each source file of Pearcleaner changed by this fork carries the line "Modified in the PwareCleaner fork of Pearcleaner". Files that cannot hold a comment (the Xcode project and schemes, property lists, entitlements, string catalogs, JSON files, this README and the issue templates) were changed too. For any file, `git log -- <file>` shows what changed since the fork.

## Thanks
- [alienator88](https://github.com/alienator88) for creating the original app, [Pearcleaner](https://github.com/alienator88/Pearcleaner). You can support the original author through [GitHub Sponsors](https://github.com/sponsors/alienator88).
- The original project thanks [Freemacsoft's AppCleaner](https://freemacsoft.net/appcleaner/) and [Sun Knudsen's app-cleaner script](https://github.com/sunknudsen/guides/tree/main/archive/how-to-clean-uninstall-macos-apps-using-appcleaner-open-source-alternative) for the inspiration.
