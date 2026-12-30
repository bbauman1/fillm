#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
OUT="$PWD/build/prompt-check.txt"
rm -f "$OUT"
build/Fillm.app/Contents/MacOS/Fillm --prompt-check "$OUT" -promptStyle smart -fullSizePictures NO
cat "$OUT"
grep -q '^ok   missing pictures prevent' "$OUT"
if grep -q '^FAIL' "$OUT"; then exit 1; fi
