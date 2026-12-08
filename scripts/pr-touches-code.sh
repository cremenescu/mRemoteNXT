#!/usr/bin/env bash
# Says whether a pull request changes anything the builds, tests and CodeQL look at.
# Reads changed paths, one per line, on stdin; prints code=true or code=false, the form
# $GITHUB_OUTPUT takes. A path that matches none of the patterns below counts as code,
# so a new kind of file runs everything until it is listed here.
set -euo pipefail

code=false
while IFS= read -r path; do
  [ -n "$path" ] || continue
  case "$path" in
    # The two workflows that run the builds: a change to them has to run them.
    .github/workflows/ci.yml|.github/workflows/codeql.yml) code=true ;;
    *.md|docs/*|examples/screenshots/*|LICENSE*|.github/*) ;;
    *) code=true ;;
  esac
done
echo "code=$code"
