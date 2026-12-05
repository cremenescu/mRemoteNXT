#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
# mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
"""Checks the app's translations against English (App/Resources/en.lproj).

Fails when a Localizable.strings file does not parse, repeats a key, has a key English no
longer has, or uses other format specifiers than the English string: a %d where English
has %@ reads the wrong argument and can crash the app. Keys a translation lacks are only
counted, since the app shows the English string for them.

Usage: scripts/check-translations.py   (macOS: parses with plutil, as the app does)
"""
import collections
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = ROOT / "App" / "Resources"
TABLE = "Localizable.strings"

# printf-style specifiers as NSString reads them: optional position (%2$@), flags, width,
# precision, length, conversion. No space flag, so "50% done" is not read as "% d".
SPECIFIER = re.compile(
    r"%(?:(\d+)\$)?[-+0#']*(?:\d+|\*)?(?:\.(?:\d+|\*))?(hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGaAcCsSp%])"
)
KEY = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=', re.MULTILINE)
# The external tools' macros (%Username%, %Domain%...) are text the app replaces itself
# (AppModel.substituteMacros), never format arguments, and a translation may put them in
# any order. Left in, %U and %D would read as specifiers.
MACRO = re.compile(r"%(?:Host|Hostname|Username|User|Port|Password|Domain|Name|Description)%")
ANNOTATE = os.environ.get("GITHUB_ACTIONS") == "true"


def load(path):
    """The table as a dict, or None and the parser's complaint."""
    result = subprocess.run(
        ["plutil", "-convert", "json", "-o", "-", str(path)], capture_output=True, text=True
    )
    if result.returncode != 0:
        return None, (result.stderr or result.stdout).strip()
    return json.loads(result.stdout), None


def specifiers(text):
    """The specifiers a string consumes, by argument position."""
    found, sequential = [], 0
    for match in SPECIFIER.finditer(MACRO.sub("", text)):
        position, length, conversion = match.groups()
        if conversion == "%":
            continue
        sequential += 1
        found.append((int(position) if position else sequential, (length or "") + conversion))
    return sorted(found)


def shown(found):
    return " ".join(f"{index}:%{conversion}" for index, conversion in found) or "none"


def main():
    errors = []

    def error(path, message):
        errors.append((path.relative_to(ROOT), message))

    tables = {}
    for path in sorted(RESOURCES.glob(f"*.lproj/{TABLE}")):
        language = path.parent.stem
        strings, problem = load(path)
        if problem:
            error(path, f"does not parse: {problem}")
            continue
        counts = collections.Counter(KEY.findall(path.read_text(encoding="utf-8")))
        for key in sorted(k for k, n in counts.items() if n > 1):
            error(path, f'"{key}" appears {counts[key]} times')
        tables[language] = (path, strings)

    if "en" not in tables:
        print(f"No English table at {RESOURCES / 'en.lproj' / TABLE}", file=sys.stderr)
        return 1
    _, english = tables["en"]
    print(f"en: {len(english)} strings")

    for language, (path, strings) in sorted(tables.items()):
        if language == "en":
            continue
        for key in sorted(set(strings) - set(english)):
            error(path, f'"{key}" is not in the English table')
        for key in sorted(set(strings) & set(english)):
            theirs, ours = specifiers(strings[key]), specifiers(english[key])
            if theirs != ours:
                error(path, f'"{key}": specifiers {shown(theirs)}, English has {shown(ours)}')
        missing = len(set(english) - set(strings))
        print(f"{language}: {len(strings)} strings, {missing} shown in English")

    for path, message in errors:
        print(f"::error file={path}::{message}" if ANNOTATE else f"{path}: {message}")
    if errors:
        print(f"{len(errors)} problem(s) in the translations")
        return 1
    print("Translations OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
