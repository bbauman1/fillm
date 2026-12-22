#!/bin/bash
# Draws rough shapes with made-up mouse events. Opens no window, and leaves your settings, input and clipboard alone.
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/draw-check.txt"
rm -f "$OUT"
open -g -n -W build/Fillm.app --args --draw-check "$OUT"
cat "$OUT"
! grep -q FAIL "$OUT"
