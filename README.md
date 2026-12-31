# mRemoteNXT

> Romanian: see [README.ro.md](README.ro.md)

[![Downloads](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=downloads&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases)
[![Latest release](https://img.shields.io/github/v/release/cremenescu/mRemoteNXT?label=latest&color=blue)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Downloads of latest](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/latest/total?label=downloads%40latest&color=44cc11)](https://github.com/cremenescu/mRemoteNXT/releases/latest)
[![Stars](https://img.shields.io/github/stars/cremenescu/mRemoteNXT?label=stars&color=yellow)](https://github.com/cremenescu/mRemoteNXT/stargazers)
[![Forks](https://img.shields.io/github/forks/cremenescu/mRemoteNXT?label=forks&color=lightgrey)](https://github.com/cremenescu/mRemoteNXT/forks)
[![License](https://img.shields.io/badge/license-GPL--2.0--or--later-orange)](LICENSE)
[![Reddit](https://img.shields.io/badge/reddit-r%2FmRemoteNXT-ff4500)](https://www.reddit.com/r/mRemoteNXT/)

Native macOS multi-protocol remote connection client (SSH, RDP, VNC,
Telnet, SFTP, HTTP/HTTPS) with direct import of `confCons.xml` files from
**mRemoteNG**.

Written as a native Mac alternative for people who use mRemoteNG on
Windows and don't want to give up the connection tree, encrypted passwords
and the tabs+panels layout.

> Status: **beta**. Used daily against ~700 real connections, but some
> features are missing and exotic configurations can hit bugs. See
> [Coming from mRemoteNG](docs/Coming-from-mRemoteNG.md).
>
> **1.0 is on its way**: 0.99.0-beta is out, and a release candidate comes
> next. The plan, the timeline and how to help are in
> [The road to mRemoteNXT 1.0](https://github.com/cremenescu/mRemoteNXT/discussions/56).
>
> **What 1.0 promises**: from then on, an update never costs you your data.
> mRemoteNXT reads and writes `confCons.xml` without losing anything, and your
> connections and settings carry over every update with no steps by hand. A
> change that breaks this would be 2.0.

## Screenshots

![Main window: the connection tree on the left, an SSH session in a tab](examples/screenshots/screenshot-hero.png)

<details>
<summary>More screenshots</summary>

![Empty workspace placeholder when no connection is open](examples/screenshots/screenshot-main.png)

![Settings, the Appearance page: font size, row height, tab previews, the menu bar in full screen](examples/screenshots/screenshot-settings.png)

</details>

The data shown is the demo file at
[`examples/demo-config.xml`](examples/demo-config.xml) — IANA documentation
ranges, no real hosts.

## Downloads

<!-- downloads:start -->

| Version | Released | Downloads |
|---|---|---|
| **v0.99.0-beta** (latest) | 2026-12-31 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.99.0-beta/total?label=v0.99.0&color=44cc11) |
| v0.10.0-beta | 2026-12-04 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.10.0-beta/total?label=v0.10.0&color=44cc11) |
| v0.9.1-beta | 2026-11-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.1-beta/total?label=v0.9.1&color=44cc11) |
| v0.9.0-beta | 2026-11-24 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.9.0-beta/total?label=v0.9.0&color=44cc11) |
| v0.8.15-alpha | 2026-10-25 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.15-alpha/total?label=v0.8.15&color=44cc11) |
| v0.8.14-alpha | 2026-10-07 | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/v0.8.14-alpha/total?label=v0.8.14&color=44cc11) |
| **All releases** | | ![](https://img.shields.io/github/downloads/cremenescu/mRemoteNXT/total?label=total&color=44cc11) |

<!-- downloads:end -->

## Documentation

The full guide is in [`docs/`](docs/Home.md), also shown in the
[Wiki](https://github.com/cremenescu/mRemoteNXT/wiki): every protocol, the
connection editor, credentials and 1Password, settings, shortcuts,
troubleshooting, what differs from mRemoteNG, and how the code is laid out.

In short: it opens `confCons.xml` as it is (schemas 2.6 to 2.9, with the
folder tree, inheritance, panels and encrypted passwords) and saves it back
the way mRemoteNG writes it, so the same file works on Windows and on the
Mac. SSH, Telnet and SFTP run in tabs, RDP on FreeRDP, VNC on LibVNCClient,
web interfaces in WebKit. The interface is in English, Czech, French, Polish,
Brazilian Portuguese, Romanian and Turkish.

## Installation

Requires macOS 26 (Tahoe) or newer on Apple silicon.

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

> [!IMPORTANT]
> **Using an AI tool? Test the change before you open a pull request.** Build the app, run it
> on a real Mac, try the change the way it will be used, and read every line the tool wrote.
> I use mRemoteNXT in production every day, and since May 2026 it has taken me about 115 hours,
> about 35 of them testing each build on my own Macs against real servers. A pull request
> nobody ran wastes CI time, tokens and compute, and hours of my own checking. The rules are
> in [CONTRIBUTING.md](CONTRIBUTING.md#pull-requests-written-with-ai-tools), the longer guide
> in [Writing code with AI](docs/Writing-Code-with-AI.md).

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

- [@mazycz](https://github.com/mazycz) — Czech localization, checking the
  certificates of RDP servers, reconnecting a tab when its server is back,
  Quick Connect, switching to a connection's open tab, what each Command key
  does in RDP, RDP function and navigation keys sent by position, connection
  icons drawn sharp at every size, and fixes for several `.rdp` files opened
  in a row, the reason shown when a server restarts, and Option+arrow in the
  terminal.
- [@LeMarchini](https://github.com/LeMarchini) — Brazilian Portuguese localization.
- [@emircankavas](https://github.com/emircankavas) — Turkish localization, and
  the two keyboard reports behind 0.8.6 and 0.8.9 that fixed Option/AltGr
  input for every layout, not only Turkish.
- [@vurmil](https://github.com/vurmil) — Polish localization, duplicate
  connection/folder action, the empty-sidebar context-menu fix, and the
  classic tree guide lines + active-connection badge.

Pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
