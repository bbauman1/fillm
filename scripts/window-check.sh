#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/window-check"
APP="$PWD/build/check/Fillm Check.app"
[ -f "$OUT/backdrop-light.png" ] && [ -f "$OUT/backdrop-dark.png" ] || { echo "Put backdrop-light.png and backdrop-dark.png into $OUT first."; exit 1; }
INSTALL=0 ./scripts/build-app.sh >/dev/null
find "$OUT" -name 'final-*' -delete
rm -rf "$PWD/build/check" "$OUT/window-check.txt"
mkdir -p "$PWD/build/check"
cp -R build/Fillm.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.fillm.check" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
defaults write app.fillm.check migrated -bool YES
open -g -n -W "$APP" --args --window-check "$OUT" "$@"
defaults delete app.fillm.check 2>/dev/null || true
cat "$OUT/window-check.txt"
! grep -q FAIL "$OUT/window-check.txt"
