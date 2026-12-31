# Installation

## Requirements

macOS 26 (Tahoe) or newer, on a Mac with Apple silicon. The app is built for Apple silicon only.

## From the release

1. Download the latest `mRemoteNXT-vX.Y.Z-beta.dmg` from [Releases](https://github.com/cremenescu/mRemoteNXT/releases).
2. Open it and drag mRemoteNXT onto the Applications shortcut.
3. Open mRemoteNXT from Applications.

The app is signed with a Developer ID and notarized by Apple, so it opens without a Gatekeeper warning. FreeRDP, OpenSSL and the other libraries it needs are inside the app: nothing has to be installed with Homebrew.

Releases are published only on [github.com/cremenescu/mRemoteNXT](https://github.com/cremenescu/mRemoteNXT). A repository elsewhere that calls itself mRemoteNXT is not this project.

## Updates

mRemoteNXT updates itself through Sparkle. It checks once a day on its own, and **mRemoteNXT › Check for Updates…** checks right away. An update is signed, and Sparkle refuses one whose signature does not match.

The first time a new version runs, it opens its release notes (**What's new**). That can be turned off in [Settings](Settings.md).

From 1.0 on, an update never costs you your data. mRemoteNXT reads and writes `confCons.xml` without losing anything, and your connections and settings carry over every update with no steps by hand. A change that breaks this would be 2.0.

## From source

See [BUILD.md](../BUILD.md). You need Xcode, Homebrew, `freerdp` and `xcodegen`.

## Removing it

Quit the app and move it from Applications to the Bin. Your configuration files are wherever you saved them, and the app's preferences are in `~/Library/Preferences/ro.cremenescu.mRemoteNXT.plist`. The diagnostic logs, if you turned them on, are in `~/Library/Logs/mRemoteNXT/`.
