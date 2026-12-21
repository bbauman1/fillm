#!/bin/bash
# Checks setup and draws its pages into build/setup-check. Nothing shows on the screen.
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/setup-check"
rm -rf "$OUT"
open -g -n -W build/Fillm.app --args --setup-check "$OUT"
cat "$OUT/setup-check.txt"
! grep -q FAIL "$OUT/setup-check.txt"
