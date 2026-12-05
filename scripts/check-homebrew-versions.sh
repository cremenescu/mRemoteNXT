#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
#
# Compares build/homebrew-versions.txt with the versions Homebrew offers today, read from
# its public formula API (formulae.brew.sh), and names each package Homebrew has moved
# past. Exits 0 unless --strict is given; with it a newer version fails the run, which is
# how the weekly CI run says an update is waiting.
#
# Usage: scripts/check-homebrew-versions.sh [--strict]

set -euo pipefail
cd "$(dirname "$0")/.."

strict=0
[ "${1:-}" = "--strict" ] && strict=1

behind=0
while read -r name pinned _; do
  case "$name" in "" | "#"*) continue ;; esac
  # The JSON is fetched first and handed to Python as an argument: a curl piped straight
  # into an interpreter reads, to OpenSSF Scorecard, as downloaded code being run.
  formula="$(curl -fsSL --retry 3 "https://formulae.brew.sh/api/formula/${name}.json")"
  current="$(python3 -I -c 'import json, sys; print(json.loads(sys.argv[1])["versions"]["stable"])' "$formula")"
  if [ "$current" = "$pinned" ]; then
    echo "$name $pinned: current"
  else
    behind=1
    message="$name: Homebrew has $current, this tree is built and tested with $pinned"
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
      echo "::warning title=Homebrew update::$message"
    else
      echo "$message"
    fi
  fi
done < build/homebrew-versions.txt

if [ "$behind" = 1 ] && [ "$strict" = 1 ]; then
  exit 1
fi
exit 0
