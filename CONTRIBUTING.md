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
- Pull requests with a tidy history are merged with a merge commit, so every
  commit stays as written; pull requests with a messy history are squashed
  into one commit.
- A release is a pull request from `develop` to `main`, a tag on `main`, a
  signed and notarized `.dmg` on the
  [Releases](https://github.com/cremenescu/mRemoteNXT/releases) page and an
  update offered in the app through Sparkle.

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
6. Run the app locally and make sure your change actually works in the
   bundle (not just in unit tests). A change to the RDP or VNC engine should
   also pass the engine tests:
   `xcodebuild test -project mRemoteNXT.xcodeproj -scheme EngineTests`.
7. Open the PR against `develop` with a short description of what changed,
   why, and how you tested it.

I review PRs personally and won't always be fast. If a PR sits for more
than a couple of weeks, ping me on the PR or by email
(`razvan@cremenescu.ro`).

## Translating

Adding a language is one folder and no code.

1. Copy `App/Resources/en.lproj/Localizable.strings` to
   `App/Resources/<code>.lproj/Localizable.strings`, where `<code>` is the
   two-letter language code (`tr`, `de`, `es`).
2. Translate the values on the right of each `=`. Leave the keys alone.
3. Open a pull request against `develop`.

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
