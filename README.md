# mRemoteNXT

> Romanian: see [README.ro.md](README.ro.md)

[![Downloads](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=downloads&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases)
[![Latest release](https://img.shields.io/github/v/release/cremenescu/mRemoteNXT?label=latest&color=blue)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Downloads of latest](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/latest/total?label=downloads%40latest&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Stars](https://img.shields.io/github/stars/cremenescu/mRemoteNXT?label=stars&color=yellow)](https://github.com/cremenescu/mRemoteNXT/stargazers)
[![Forks](https://img.shields.io/github/forks/cremenescu/mRemoteNXT?label=forks&color=lightgrey)](https://github.com/cremenescu/mRemoteNXT/forks)
[![License](https://img.shields.io/badge/license-GPL--2.0--or--later-orange)](LICENSE)

Native macOS multi-protocol remote connection client (SSH, RDP, Telnet,
SFTP, HTTP/HTTPS) with direct import of `confCons.xml` files from
**mRemoteNG**.

Written as a native Mac alternative for people who use mRemoteNG on
Windows and don't want to give up the connection tree, encrypted passwords
and the tabs+panels layout.

> Status: **beta**. Used daily against ~700 real connections, but some
> features are missing and exotic configurations can hit bugs. See
> [Known limitations](#known-limitations).

## Screenshots

![Main view — connection tree with an SSH tab open](examples/screenshots/screenshot-hero.png)

<details>
<summary>More screenshots</summary>

![Empty workspace placeholder when no connection is open](examples/screenshots/screenshot-main.png)

![Settings — Appearance pane (UI font size, terminal theme, row height, toggles)](examples/screenshots/screenshot-settings.png)

</details>

The data shown is the demo file at
[`examples/demo-config.xml`](examples/demo-config.xml) — IANA documentation
ranges, no real hosts.

## Downloads

<!-- downloads:start -->

| Version | Released | Downloads |
|---|---|---|
| **v0.10.0-beta** (latest) | 2026-12-04 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.10.0-beta/total?label=v0.10.0&color=44cc11) |
| v0.9.1-beta | 2026-11-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.1-beta/total?label=v0.9.1&color=44cc11) |
| v0.9.0-beta | 2026-11-24 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.0-beta/total?label=v0.9.0&color=44cc11) |
| v0.8.15-alpha | 2026-10-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.15-alpha/total?label=v0.8.15&color=44cc11) |
| v0.8.14-alpha | 2026-10-07 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.14-alpha/total?label=v0.8.14&color=44cc11) |
| v0.8.13-alpha | 2026-09-11 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.13-alpha/total?label=v0.8.13&color=44cc11) |
| **All releases** | | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=total&color=44cc11) |

<!-- downloads:end -->

## Features

- **Direct `confCons.xml` import** (schemas 2.6 to 2.9, with mRemoteNG's default
  passphrase or a custom one, files encrypted as a whole included; saved back the way the
  same mRemoteNG version writes them). Crypto validated byte-exact against real files
  (PBKDF2-HMAC-SHA1 + AES-256-GCM).
- **Connection tree** with folders, attribute inheritance, drag&drop reorder,
  original mRemoteNG icons, guide lines.
- **Panels** — group connections into top-level tabs like on Windows.
- **Search / filter** by name, host, protocol, description.
- **SSH** + **Telnet** embedded in tabs (PTY over system `ssh`/`telnet`
  via SwiftTerm). PuTTY-style copy-on-select + right-click paste. Jump hosts:
  reach a server through another SSH connection in the tree (`ssh -J`).
- **SFTP** in terminal (right-click an SSH connection → "Transfer files").
- **RDP** embedded via **FreeRDP** (GFX/disp/cliprdr channels wired by hand,
  live resize, correct DPI scaling on Retina, Ctrl+Alt+Del via menu or
  Ctrl+Option+Delete). Files copied in either direction between the Finder and
  Explorer, the Mac keyboard layout announced to Windows, Remote Desktop Gateway
  from mRemoteNG's own per-connection settings, and full screen that gives the
  session the whole screen.
- **`.rdp` files**: File › Import RDP Files adds them to the tree; opened from
  the Finder or as an `rdp://` link, they connect straight away.
- **VNC** embedded via **LibVNCClient**: the VNC password, Apple's sign-in toward a
  Mac's Screen Sharing, UltraVNC's Windows logon (MS-Logon), and VeNCrypt TLS. Scaling
  and view-only come from the file and can be changed for the session from the tab
  menu; text copied on the Mac reaches the remote computer, and the other way round.
- **HTTP / HTTPS** embedded in `WKWebView` with auto-fill of username +
  password from the tree (handy for router / iLO / switch web UIs).
- **External Tools** with macros (`%Host% %Username% %Port% %Password%
  %Domain% %Name%`) — executed in a terminal tab.
- **Credentials from 1Password**, with mRemoteNG's own attributes: a connection,
  a folder or a Remote Desktop Gateway names an item (`op://vault/item`), and the
  1Password command line tool reads it when the connection opens. Nothing read is
  kept or written to the file. SSH keys work through the 1Password agent. Needs
  [`op`](https://developer.1password.com/docs/cli/get-started/) and "Integrate
  with 1Password CLI" turned on in 1Password.
- **Connection editor** laid out like System Settings: General, Connection and
  Credentials, then the protocol's own pages (RDP display, local resources and
  gateway, VNC display), and Advanced with a search. A field that comes from a
  folder ends in a chain and names the folder; a folder holds the defaults its
  connections start from. Plus a panel under the tree with host / user /
  password, click-to-copy and the same chains.
- **Auto-backup on save** to `backups/confCons-<timestamp>.xml` on every
  write (your original file is never lost).
- **Terminal themes** (Default, Solarized, Dracula, etc.), live-adjustable
  font size, zoom Cmd+/Cmd-.
- **Interface in English, French, Polish, Brazilian Portuguese, Romanian and
  Turkish**, switchable in Settings without a restart (or following the system
  language).

### Copying files from Windows to the Mac

Files copied in Explorer paste into the Finder with ⌘V; nothing is transferred
until you paste, and a window shows the progress. They reach the Finder through
a macOS file provider, which macOS keeps switched off until you allow it once:
**System Settings › General › Login Items & Extensions › File Providers ›
mRemoteNXT**. The first copy that finds it off says so:

<img src="examples/screenshots/file-provider-prompt.png" width="279" alt="The prompt shown when the file provider is switched off, with a button that opens System Settings">

## Known limitations

- 1Password settings in a schema 2.6 file: mRemoteNG 1.76 does not know them and drops
  them when it saves.
- Schema 2.5 and older (mRemoteNG before 1.76): their legacy encryption is not read, so
  saved passwords and whole-file encryption from those files do not open.
- `Panel` inheritance across multiple levels — partial.
- RDP: sound redirect; drive redirection is one shared folder rather than
  whole drives.
- VNC: a connection set to go through a proxy is not opened (the tab says why); the
  clipboard carries text only; QEMU's anonymous TLS needs a `dh-params.pem` in its
  credentials folder.
- External applications (`IntApp` nodes) run their External Tool in a terminal tab; a
  graphical program opens in its own window rather than docked into the tab.
- Quick Connect (URL `ssh://user@host:port`) from CLI.

## System requirements

- macOS 14 (Sonoma) or newer.
- Xcode 16+ (with Metal Toolchain — see [BUILD.md](BUILD.md)).
- Homebrew with `freerdp` (3.x) and `xcodegen`.

## Installation

### Option A: pre-built `.dmg` (recommended)

Download the latest `mRemoteNXT-vX.Y.Z-beta.dmg` from
[Releases](https://github.com/cremenescu/mRemoteNXT/releases),
open it, drag the app to the Applications shortcut, then open it.

The app is **signed with a Developer ID and notarized by Apple**, so it
opens with no Gatekeeper warning and no `xattr` workaround. No Homebrew
install required — FreeRDP and friends are bundled inside the app.

### Option B: build from source

See [BUILD.md](BUILD.md). Requires Xcode, Homebrew, `freerdp`,
`xcodegen`. Run `./build/package.sh` to produce your own `.dmg`.

## Contributing

Bug reports, translations and pull requests are welcome; [CONTRIBUTING.md](CONTRIBUTING.md)
has the details. Work happens on `develop`, the default branch, and every change reaches
it through a pull request, the maintainer's own included. `main` holds exactly the latest
release: at release time `develop` goes into it through a pull request, and the release is
tagged there.

## License

**GPL-2.0-or-later**. See [LICENSE](LICENSE).

The bundled icon set is taken from the official
[mRemoteNG](https://github.com/mRemoteNG/mRemoteNG) project (GPL-2.0),
which is why this project is under the same license. The code and the
`confCons.xml` format were re-implemented independently (not a port of
their code) from observation of real files produced by mRemoteNG.

## Credits / dependencies

- [mRemoteNG](https://github.com/mRemoteNG/mRemoteNG) — `confCons.xml`
  format and icon set (GPL-2.0).
- [FreeRDP](https://github.com/FreeRDP/FreeRDP) — RDP client library
  (Apache-2.0).
- [LibVNCServer](https://github.com/LibVNC/libvncserver) — its VNC client
  library, LibVNCClient (GPL-2.0-or-later).
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) — terminal
  emulator (MIT).
- Apple SwiftUI / AppKit / WebKit / CryptoKit / CommonCrypto.

## Impostor repositories

The only official mRemoteNXT repository is
**<https://github.com/cremenescu/mRemoteNXT>**. Releases (`.dmg`) are
published only there.

Any other repository on GitHub using the name "mRemoteNXT" is unaffiliated
and may be malicious. The project is **Swift only** — if a repo claiming to
be mRemoteNXT contains Lua, Python, JavaScript or pre-built executables,
do not clone it and do not run anything from it.

## Disclaimer

This project is not affiliated with, endorsed by, or warranted by the
mRemoteNG team. "mRemoteNG" is used only as a format-compatibility
reference.

## Author

Razvan Cremenescu — <https://github.com/cremenescu>

## Contributors

Thanks to everyone who has contributed to mRemoteNXT:

- [@LeMarchini](https://github.com/LeMarchini) — Brazilian Portuguese localization.
- [@emircankavas](https://github.com/emircankavas) — Turkish localization, and
  the two keyboard reports behind 0.8.6 and 0.8.9 that fixed Option/AltGr
  input for every layout, not only Turkish.
- [@vurmil](https://github.com/vurmil) — Polish localization, duplicate
  connection/folder action, the empty-sidebar context-menu fix, and the
  classic tree guide lines + active-connection badge.

Pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
