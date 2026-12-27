#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/style-check.txt"
rm -f "$OUT"
open -g -n -W build/Fillm.app --args --style-check "$OUT" "$@"
cat "$OUT"
! grep -q FAIL "$OUT"
