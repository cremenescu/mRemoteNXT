# Development

How the code is laid out and how a change is checked. To build, see [BUILD.md](../BUILD.md); for how a change lands, see [CONTRIBUTING.md](../CONTRIBUTING.md). If an AI tool writes part of a change, see [Writing code with AI](Writing-Code-with-AI.md).

## Layout

| Path | What it is |
|---|---|
| `project.yml` | The Xcode project, generated with `xcodegen generate`. The generated project stays out of git, except `Package.resolved`, which pins SwiftTerm and Sparkle. |
| `Sources/MRNGCore` | The Swift package with everything that does not need a window: the `confCons.xml` parser and serializer, the encryption, `.rdp` files, the Royal TS importer, 1Password references, the VNC settings. |
| `Sources/mrngprobe` | A command line tool that reads a `confCons.xml` through the parser and, given a second path, writes it back through the serializer, so the two files can be compared. |
| `App` | The app: SwiftUI and AppKit views, the model behind a window (`AppModel.swift`), settings, sessions, the updater. `LogPrivacy.c` has what the diagnostic logs leave out. |
| `App/RDP` | The RDP engine in C and Objective-C on FreeRDP: `RDPCore.c` holds the session, `RDPSound.c` the sound, `RDPClient.m` the bridge to Swift. |
| `App/VNC` | The VNC engine on LibVNCClient, laid out the same way. |
| `FileProvider` | The `RemoteClipboard` extension, which shows files copied in an RDP session to the Finder. |
| `Vendor/libvncclient` | LibVNCClient 0.9.15 with the security fixes made since, compiled as a static library. Each change is marked `mRemoteNXT:` and listed at the top of `include/rfb/rfbconfig.h`. |
| `Tests/MRNGCoreTests` | Tests of the package, run with `swift test`. |
| `Tests/EngineTests` | Tests of the RDP and VNC engines against servers started inside the test process. |
| `build` | `package.sh`, which builds, signs, notarizes and packs the `.dmg`; the entitlements; `homebrew-versions.txt`. |
| `scripts` | The checks CI runs, and helpers. |
| `examples` | The demo file and the screenshots. |

SSH, Telnet and SFTP have no engine of their own: `App/TerminalView.swift` runs the system's programs in a pseudo-terminal, shown by SwiftTerm.

## Dependencies

- **FreeRDP**, **OpenSSL** and **jpeg-turbo** come from Homebrew; `build/homebrew-versions.txt` names the versions the tree is built and tested with, and `package.sh` copies them into the app.
- **SwiftTerm** and **Sparkle** are Swift packages, pinned in `Package.resolved`. Renovate opens a pull request when either has a new version.
- **LibVNCClient** is in `Vendor/`.

## Tests

| Command | What it checks |
|---|---|
| `swift test` | Parsing and writing `confCons.xml`, encryption, 1Password references, VNC settings, and `MutationTests`, which feeds damaged files to the parsers. |
| `xcodebuild test -project mRemoteNXT.xcodeproj -scheme EngineTests -derivedDataPath .build-tests` | Real RDP and VNC sessions against test servers in the same process. |
| the same with `-enableAddressSanitizer YES` | The engine tests under Address Sanitizer. |
| the same with `-enableThreadSanitizer YES` | The engine tests under Thread Sanitizer. |
| `scripts/check-analyzer.sh` | The Clang static analyzer over the C and Objective-C, failing on findings outside `Vendor/`. |
| `scripts/check-translations.py` | Every `Localizable.strings` against English. |
| `scripts/check-homebrew-versions.sh` | Homebrew's versions against `build/homebrew-versions.txt`. |
| `lychee --offline --include-fragments './**/*.md'` | The links between the Markdown files, and to their headings. |
| `actionlint` and `zizmor .` | The GitHub Actions workflows: syntax, their scripts (through shellcheck), security. |

Every pull request runs all of them, plus CodeQL, and fails if `xcodegen generate` changes a file in git. A change to how the app connects or looks is also tried in the built app before it is merged.

## The configuration format

The app never converts the file. It reads `confCons.xml` into a tree of nodes, keeps every attribute it found, including those it does not use, and writes them back in the order and form of the mRemoteNG version that wrote the file. Run `mrngprobe file.xml out.xml` and compare the two to see what a save would change.

## Translations

User-visible text goes through `t("Key")` and lives in `App/Resources/<language>.lproj/Localizable.strings`. English is the source. Adding a language is a folder and no code; see [CONTRIBUTING.md](../CONTRIBUTING.md#translating).
