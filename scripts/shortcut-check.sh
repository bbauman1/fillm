#!/bin/bash
# Checks the shortcuts with made-up key events. Opens no window, and leaves your settings, input and clipboard alone.
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/shortcut-check.txt"
rm -f "$OUT"
open -g -n -W build/Fillm.app --args --shortcut-check "$OUT"
cat "$OUT"
! grep -q FAIL "$OUT"
