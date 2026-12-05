#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
#
# Runs the clang static analyzer over the C and Objective-C of the app and of the engine
# tests (xcodebuild analyze) and fails on any finding outside Vendor/. LibVNCClient's
# findings are upstream's, in code kept as it was released, and are only listed.
#
# Usage: scripts/check-analyzer.sh [derived-data-dir]   (after `xcodegen generate`)

set -euo pipefail
cd "$(dirname "$0")/.."
DERIVED="${1:-.build-analyze}"
LOGS="$(mktemp -d)"
trap 'rm -rf "$LOGS"' EXIT

for scheme in mRemoteNXT EngineTests; do
  if ! xcodebuild analyze -project mRemoteNXT.xcodeproj -scheme "$scheme" -configuration Debug \
      -derivedDataPath "$DERIVED" -onlyUsePackageVersionsFromResolvedFile \
      -skipPackagePluginValidation -skipMacroValidation > "$LOGS/$scheme.log" 2>&1; then
    tail -40 "$LOGS/$scheme.log"
    echo "xcodebuild analyze failed for $scheme"
    exit 1
  fi
done

# A finding ends with the checker that raised it ("[core.DivideZero]"); a compiler warning
# ends with its flag ("[-Wunused-variable]") and is not counted here.
grep -hE '^/.+:[0-9]+:[0-9]+: warning: .*\[[A-Za-z]+(\.[A-Za-z]+)+\]$' "$LOGS"/*.log |
  sed "s#^$PWD/##" | sort -u > "$LOGS/findings.txt" || true
ours="$(grep -v '^Vendor/' "$LOGS/findings.txt" || true)"
upstream="$(grep '^Vendor/' "$LOGS/findings.txt" || true)"

if [ -n "$upstream" ]; then
  echo "In Vendor/ (upstream code, not counted):"
  echo "$upstream"
fi
if [ -n "$ours" ]; then
  echo "Analyzer findings:"
  while IFS=: read -r file line column message; do
    message="${message# warning: }"
    if [ -n "${GITHUB_ACTIONS:-}" ]; then
      echo "::error file=$file,line=$line,col=$column::$message"
    else
      echo "$file:$line:$column: $message"
    fi
  done <<< "$ours"
  exit 1
fi
echo "Analyzer: no findings outside Vendor/"
