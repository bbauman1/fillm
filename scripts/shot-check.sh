#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/shot-check.txt"
rm -f "$OUT"
open -g -n -W build/Fillm.app --args --shot-check "$OUT"
cat "$OUT"
! grep -q FAIL "$OUT"
