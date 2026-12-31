<!--
Thanks for the PR! Open it against `develop`, the default branch.
Delete sections that don't apply.
-->

## What changed and why

<!-- One short paragraph. What problem does this solve? -->

## Type of change

- [ ] Bug fix (non-breaking change that fixes an issue)
- [ ] New feature (non-breaking change that adds functionality)
- [ ] Breaking change (would cause existing behaviour to change)
- [ ] Build / packaging / docs only (no runtime code change)

## How I tested

<!-- Did you actually run the app and try it? Don't just say "looks good".
     If the change touches RDP/SSH/etc, list the protocols/hosts you tested
     against and the macOS version. -->

- macOS version:
- Mac (model and chip):
- Tested protocols / scenarios:
- Steps to verify:

## Screenshots

<!-- For UI changes, before/after screenshots are very helpful. -->

## Checklist

- [ ] Commit subjects name the area and say what the change does (`RDP: …`, `VNC engine: …`), as in CONTRIBUTING.md.
- [ ] New source files have the SPDX header (`// SPDX-License-Identifier: GPL-2.0-or-later`).
- [ ] Comments in code are in English.
- [ ] Any new user-visible string goes through `t("Key")` and is added to `App/Resources/en.lproj/Localizable.strings` (the other languages fall back to English).
- [ ] I ran `xcodegen generate && xcodebuild ... build` locally and the app launches.
- [ ] I tried the change in the built app on a real Mac, not only in unit tests or CI.
- [ ] If an AI tool wrote any of this, I read every line and can explain it, as [Writing code with AI](https://github.com/cremenescu/mRemoteNXT/blob/develop/docs/Writing-Code-with-AI.md) asks.
- [ ] A change to the RDP or VNC engine passes `xcodebuild test -scheme EngineTests`.
- [ ] If this changes the `.dmg`, I rebuilt it with `./build/package.sh` and verified no `/opt/homebrew/` leaks.

## Related issues

<!-- Closes #123 / Refs #456 -->
