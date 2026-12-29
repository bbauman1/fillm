#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/long-check.txt"
rm -f "$OUT"
open -g -n -W build/Fillm.app --args --long-check "$OUT"
cat "$OUT"
grep -q '^ok   24 hours of silence' "$OUT"
if grep -q '^FAIL' "$OUT"; then exit 1; fi
