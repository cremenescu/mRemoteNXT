# Writing code with AI

An AI coding tool can write a good part of a change to mRemoteNXT. It cannot run the app on
your Mac, connect to your servers or see that a dialog now says the wrong thing, and it is
confidently wrong often enough that everything it writes has to be checked. This page is how
to use one so that the pull request is ready for review. The short version is in
[CONTRIBUTING.md](../CONTRIBUTING.md#pull-requests-written-with-ai-tools).

## Before the tool writes anything

- **Start it with the project's context.** Many tools read [`AGENTS.md`](../AGENTS.md), at the
  root of the repository, by themselves; if yours does not, point it there. It has the layout,
  the commands and the rules, and links to CONTRIBUTING.md and [Development](Development.md).
- **Ask for one change.** Branch from `develop`, name the branch the way CONTRIBUTING.md says,
  and keep the pull request to that one fix or feature.
- **Say what must not change:** the files outside the change, behaviour nobody asked to change,
  and the `confCons.xml` format, which has to stay readable by mRemoteNG on Windows.

## What to check in what it writes

- **APIs that exist.** Check every call against Apple's documentation for macOS 26, and against
  FreeRDP and LibVNCClient at the versions the project builds with
  (`build/homebrew-versions.txt`, `Vendor/libvncclient`). Tools mix up versions and invent
  methods.
- **Errors handled, not hidden.** Look for `try?` and empty `catch` blocks that swallow
  failures, for force unwraps, and for timing problems covered up with `asyncAfter` or `sleep`
  instead of fixed.
- **Secrets kept secret.** Passwords, usernames and host names stay out of logs and `print`.
  Code that touches passwords, the `confCons.xml` encryption, the Keychain, 1Password or
  certificate checks gets a slow read: a tool will gladly accept every certificate to make a
  connection work.
- **Nothing extra.** No new dependency, entitlement or `Info.plist` key the change does not
  need, no code that repeats something the project already has, no reformatting or renames
  outside the change.
- **Comments that explain the code.** In English, saying what the code does and why, not what
  was changed ("fixed the bug", "updated as requested").
- **Strings through `t("Key")`.** New user-visible text goes into
  `App/Resources/en.lproj/Localizable.strings`, and the other languages fall back to English.
  The reasons the engines can name (`RDP.Reason.*`, `VNC.Reason.*`) are the exception:
  `ReasonKeyTests` fails unless each one has its text in every language.
- **Generated and vendored files left alone.** The Xcode project is generated from
  `project.yml` and stays out of git, apart from `Package.resolved`. If `xcodegen generate`
  changes a tracked file you did not mean to change, such as `App/Info.plist`, leave it out of
  the commit and say so in the pull request. `Vendor/libvncclient` is upstream's code, with only
  the changes listed at the top of its `include/rfb/rfbconfig.h`.
- **Tests that test something.** When the tool writes a test for a fix, undo the fix and check
  that the test fails. A test that passes either way proves nothing.
- **A license you can vouch for.** mRemoteNXT is GPL-2.0-or-later. Code a tool reproduces from
  somewhere else has to be compatible with it, and you are the one vouching for that.

## Translations

- A machine translation needs a read by someone who speaks the language before the pull request
  is opened.
- Names of macOS settings, panes and menus take Apple's own wording in that language, as it
  appears on Apple's support pages, not a translation of the English name.
- Check plural forms against every number the interface can show (1, 2, 5, 21 and so on), and
  the format specifiers with `scripts/check-translations.py`.

## Before you open the pull request

1. Build from a clean checkout of your branch: `xcodegen generate`, then the build in
   [BUILD.md](../BUILD.md).
2. Run the app on a real Mac with macOS 26 and try the change the way it will be used, with the
   cases around it: no saved password, a wrong one, a server that does not answer, a long name,
   light and dark mode, another language if the change has text.
3. If the change touches RDP, VNC, SSH, Telnet, SFTP or HTTP, test it against a real server of
   that kind and name it in the pull request: the Windows Server version, the VNC server, the
   OpenSSH version.
4. Run the checks from [CONTRIBUTING.md](../CONTRIBUTING.md#checks-on-every-pull-request) that
   the change touches.
5. Read the whole diff yourself, file by file (`git diff develop...`), and take out what you
   cannot explain.
6. Write the description yourself: what changed for the person using the app, why, and how you
   tested it, with the macOS version and the Mac.

## During review

- Answer review comments yourself, after checking what they point at. A comment pasted into the
  tool and its answer pasted back unread costs you a round trip and me a second review.
- Test again before every push that changes code.
