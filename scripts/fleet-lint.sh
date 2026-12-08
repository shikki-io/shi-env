#!/bin/bash
# The fleet's shared rules over this repository: new findings fail, the committed baseline holds the old ones.
# Usage: scripts/fleet-lint.sh [swift files...]   (no argument: the whole repository, for CI)
# Synced from obyw-one/shi-archi lint/ — never edit the copy.
set -euo pipefail
# A git hook exports GIT_DIR, which would make the current folder look like the repository root.
unset GIT_DIR GIT_WORK_TREE
cd "$(git rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "$0")/.." && pwd))"
command -v swiftlint >/dev/null 2>&1 || { echo "fleet-lint: swiftlint is not installed (brew install swiftlint)" >&2; exit 2; }
for f in .swiftlint-base.yml .swiftlint-base-baseline.json; do
  [ -f "$f" ] || { echo "fleet-lint: $f is missing — this repository is not wired" >&2; exit 2; }
done
files=()
for f in "$@"; do case "$f" in *.swift) [ -f "$f" ] && files+=("$f") ;; esac; done
[ $# -gt 0 ] && [ ${#files[@]} -eq 0 ] && exit 0
# No argument lints every Swift file, the same set the baseline was written over, and prints how many were read.
quiet=(--quiet)
[ ${#files[@]} -eq 0 ] && files=(.) && quiet=()
exec swiftlint lint --strict ${quiet[@]+"${quiet[@]}"} --no-cache --force-exclude \
  --config .swiftlint-base.yml --baseline .swiftlint-base-baseline.json "${files[@]}"
