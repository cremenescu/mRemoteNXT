# Contributing to mRemoteNXT

Thanks for your interest! mRemoteNXT is a beta-stage native macOS
client for `confCons.xml` files from mRemoteNG. Help is welcome.

## Reporting bugs

Open a GitHub issue using the **Bug report** template. The most useful
thing you can include is:

- the macOS version (Apple menu > About This Mac);
- the mRemoteNXT version (Help > About mRemoteNXT);
- whether you launched from the `.dmg` or built from source;
- the exact steps to reproduce;
- the actual vs expected behaviour.

If the bug is a **crash**, attach the crash report from
`~/Library/Logs/DiagnosticReports/mRemoteNXT_*.ips`.

For security issues, do **not** open a public issue. See
[SECURITY.md](SECURITY.md).

## Suggesting a feature

Use the **Feature request** template. Be concrete about the problem
you're trying to solve — that's more useful than just a wish-list item.

## How changes land

- `develop` is the default branch, where work happens. `main` holds exactly
  the latest release.
- Every change reaches `develop` through a pull request, the maintainer's own
  included. Neither branch takes direct pushes, force pushes or deletions.
- A pull request is built and tested before it is merged. Changes to how the
  app connects or looks (RDP, VNC, SSH, the interface) are also tried in the
  app first; tests, CI and documentation go in once the checks pass.
- The checks on a pull request start when the maintainer adds the `run-ci`
  label, usually right before the merge, and start again at every new commit
  while the label is there. Until then the pull request cannot be merged.
- A pull request is merged only when it is up to date with `develop` and every
  check below passes on it.
- Pull requests with a tidy history are merged with a merge commit, so every
  commit stays as written; pull requests with a messy history are squashed
  into one commit.
- A release is a pull request from `develop` to `main`, a tag on `main`, a
  signed and notarized `.dmg` on the
  [Releases](https://github.com/cremenescu/mRemoteNXT/releases) page and an
  update offered in the app through Sparkle.
- The documentation lives in `docs/` and changes through pull requests like the
  code. Before a release it is brought up to date with what the release
  changes. After a merge into `develop` a workflow copies it to the
  [Wiki](https://github.com/cremenescu/mRemoteNXT/wiki), which is only a mirror:
  edit `docs/`, not the Wiki.

## Sending a pull request

1. Build the project locally first — see [BUILD.md](BUILD.md).
2. Branch from `develop`, and name the branch after the change:
   `fix/<area>-<what>`, `feat/…`, `docs/…`, `test/…`, `ci/…` or `deps/…`,
   for example `fix/rdp-no-password`.
3. Keep the change focused: one feature or fix per PR. Easier to review,
   easier to revert if something breaks.
4. Commit messages: a subject that names the area and says what the change
   does, then a body that says why. Examples from `git log`:
   - `RDP sound: keep the queue fed, so sound plays past the first pause`
   - `VNC engine: certificates checked by IP address too, and TLS failures without log noise`
   - `README: credentials from 1Password`
5. Follow the existing code conventions:
   - Identifiers in English, comments in English.
   - SPDX license header at the top of every new source file:
     `// SPDX-License-Identifier: GPL-2.0-or-later`
   - 4-space indent, no tabs.
   - User-visible strings must go through `t("Key")` and be added to
     `App/Resources/en.lproj/Localizable.strings`. English is the source of
     truth; the other languages fall back to it for any key they are missing,
     so adding a key does not break them.
6. New functionality comes with tests, and a fix with one that fails without
   it: in `Tests/MRNGCoreTests` for what needs no window, in
   `Tests/EngineTests` for RDP and VNC sessions. What can only be seen in the
   app, such as a window or a menu, is tried there, and the pull request says
   how.
7. Run the app locally and make sure your change actually works in the
   bundle (not just in unit tests). Then run the checks below that your
   change touches: a change to the RDP or VNC engine should pass the engine
   tests, with and without Address Sanitizer.
8. Open the PR against `develop` with a short description of what changed,
   why, and how you tested it.

I review PRs personally and won't always be fast. If a PR sits for more
than a couple of weeks, ping me on the PR or by email
(`razvan@cremenescu.ro`).

## Pull requests written with AI tools

You can use AI tools to write a contribution. What I ask is that the result is tested as hard
as code written by hand, and before the pull request is opened. The tool can write the code,
but it cannot run mRemoteNXT on your Mac, connect to your servers or notice that a dialog now
says the wrong thing.

- Build the app and run it on a real Mac with macOS 26 ([BUILD.md](BUILD.md)). Try the change
  the way it will be used, and where it touches RDP, VNC, SSH, Telnet, SFTP or HTTP, against a
  real server of that kind.
- Run the [checks](#checks-on-every-pull-request) that the change touches on your own Mac. CI
  is the second look, not the first.
- Read every line of the diff and be ready to explain it. A line you cannot explain comes out.
- Keep the diff to the change: no reformatting, no renames, no files the tool touched on the
  way.
- Write the pull request description yourself, with how you tested it: the macOS version, the
  Mac, the servers and the steps.

I ask for this because of what an untested pull request costs. Each one runs the checks below,
most of them on my own Mac, then I review it and try it on my Macs against real servers, because
I use mRemoteNXT in production every day. Since May 2026 the project has taken about 115 hours
of my time, about 35 of them testing builds on real machines. A pull request that nobody ran
before opening it wastes CI time, tokens and compute, and hours of mine spent finding what one
test run would have shown.

[Writing code with AI](docs/Writing-Code-with-AI.md) is the longer guide: what to give the
tool, what to check in what it writes, and how to test before you open the pull request.
[`AGENTS.md`](AGENTS.md) is the context to start the tool with.

## Checks on every pull request

These run on every pull request once it has the `run-ci` label, and again on
`develop` and `main` after a merge.

Those that need macOS run on the maintainer's Mac, because GitHub's macOS
runners came late or not at all. A GitHub App, Mac Checks, shows them on the
pull request under the names below, with the steps, the end of the log of the
one that failed and a note on each line where something was found. After a
merge the same App puts them on the new commit: when its files are exactly
those that were checked in the pull request, with the results from there, and
otherwise after another run. Homebrew versions, Documentation links and
Workflow lint run on GitHub. The CI and CodeQL workflows, which run the macOS
checks on GitHub's own machines, are started by hand before a release.

Code from a fork runs on that Mac only after the maintainer has read what it
changes, and every new commit has to be read again. Until then the label
starts only the three checks on GitHub.

A pull request that changes only documentation (Markdown, `docs/`,
screenshots, the license) or files under `.github` other than the CI and
CodeQL workflows skips the checks that build, which then show as skipped and
count as passed; `scripts/pr-touches-code.sh` decides.

- **Build and test** builds the app, then runs the engine tests (RDP and VNC
  sessions against servers started inside the test process) and the core
  tests. Before building, it fails if `xcodegen generate` changed a file in
  git: it writes `App/Info.plist`, `FileProvider/Info.plist` and
  `FileProvider/RemoteClipboard.entitlements` from `project.yml`, so a change
  to `project.yml` comes with the files it regenerates.
- **Clang analyzer** runs the static analyzer over the C and Objective-C and
  fails on any finding outside `Vendor/`. LibVNCClient, in `Vendor/`, is
  upstream's code with few changes, so its findings are only listed.
- **Engine tests under Address Sanitizer** runs the engine tests again, built
  with ASan.
- **Engine tests under Thread Sanitizer** runs them once more, built with
  TSan, which fails on memory that a session's thread and the main thread
  touch without a lock or an atomic between them.
- **Translations** checks every `Localizable.strings` against English: it has
  to parse, repeat no key, have no key English lacks and keep the format
  specifiers of the English string.
- **Homebrew versions** compares FreeRDP, OpenSSL and jpeg-turbo with the
  versions in `build/homebrew-versions.txt`. A newer one in Homebrew is a
  warning on a pull request, not a failure.
- **Documentation links** checks that every link between the Markdown files
  finds its file, and every link to a heading its heading. It does not go
  online, so links to websites are not followed.
- **Workflow lint** checks the GitHub Actions workflows with actionlint, which
  also runs shellcheck over their scripts, and with zizmor, which looks for
  security problems in them and in the Dependabot settings.
- **CodeQL** looks for security problems, in two jobs: **Analyze C** over the
  RDP and VNC engines and LibVNCClient, **Analyze Swift** over the app. On a
  pull request they fail on a new security alert rated high or critical, and
  on any new alert of severity error. After a merge, the results go to
  the repository's Security tab.

The same checks locally, after `xcodegen generate`:

```bash
git status --short   # nothing: generating the project changed no file in git
xcodebuild test -project mRemoteNXT.xcodeproj -scheme EngineTests -derivedDataPath .build-tests
swift test
scripts/check-analyzer.sh
xcodebuild test -project mRemoteNXT.xcodeproj -scheme EngineTests -derivedDataPath .build-asan -enableAddressSanitizer YES
xcodebuild test -project mRemoteNXT.xcodeproj -scheme EngineTests -derivedDataPath .build-tsan -enableThreadSanitizer YES
scripts/check-translations.py
```

Documentation links and Workflow lint use tools from Homebrew
(`brew install lychee actionlint zizmor`):

```bash
lychee --offline --include-fragments './**/*.md'
actionlint
zizmor .
```

The three checks on GitHub also run on `develop` every Monday. When Homebrew has
moved past the versions in `build/homebrew-versions.txt`, that is a warning there
too; the update comes as a `deps/` pull request before the next release. Once a
week the maintainer's Mac also builds and tests `main`, the code of the latest
release, with the Homebrew packages and the Xcode it has by then.

### Dependencies

SwiftTerm and Sparkle are pinned in
`mRemoteNXT.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
the one file of the generated Xcode project kept in git, so every build gets
the same versions. FreeRDP, OpenSSL and jpeg-turbo come from Homebrew, and
`build/homebrew-versions.txt` names the versions the tree is built and tested
with. An update is a pull request of its own (`deps/…`), with the same checks:
Renovate opens them for SwiftTerm and Sparkle, Dependabot for the GitHub
Actions.

LibVNCClient is a copy in `Vendor/`, which none of them watches: a security fix
made in [LibVNCServer](https://github.com/LibVNC/libvncserver/security/advisories)
is brought over by hand, marked with its commit and, where a server can be made to
send the bad data, with an engine test that fails without it.

## Translating

Adding a language is one folder and no code.

1. Copy `App/Resources/en.lproj/Localizable.strings` to
   `App/Resources/<code>.lproj/Localizable.strings`, where `<code>` is the
   two-letter language code (`tr`, `de`, `es`).
2. Translate the values on the right of each `=`. Leave the keys alone.
3. Run `scripts/check-translations.py`. It is the check the pull request
   will run, and it names every key and format specifier that does not
   match English.
4. Open a pull request against `develop`.

That is the whole procedure. The app discovers the languages in its bundle at
runtime, so the new one appears in Settings by itself, listed under its own
name — no enum to extend, no list to update, no `Info.plist` entry.

Two things to be careful with:

- **Format specifiers must survive.** `%@`, `%d` and the numbered forms
  (`%1$d`, `%3$@`) have to appear in the translation exactly as they do in
  English, in the same order where the number matters. A missing or reordered
  specifier is a crash at runtime, not a wrong label.
- **Macro names are not words.** In `Settings.ToolsMacros` and
  `Settings.ToolCommandPlaceholder`, `%Host%`, `%Username%`, `%Port%`,
  `%Password%`, `%Domain%` and `%Name%` are literal tokens the app substitutes.
  Translate the sentence around them, never them.

A partial translation is welcome. Every key you have not reached shows the
English text, so there is no need to finish all of it before opening a PR.

## License

By contributing, you agree that your contribution is released under the
project's license, [GPL-2.0-or-later](LICENSE).
