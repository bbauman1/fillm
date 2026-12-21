#!/bin/bash
# Checks what happens when permissions are off. Runs a copy with another ID and made-up
# permissions, so it changes no settings and macOS is never asked for anything.
# The recording bar shows up on screen a few times.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/permission-check"
APP="$OUT/Fillm Check.app"
INSTALL=0 ./scripts/build-app.sh >/dev/null
rm -rf "$PWD/build/permission-check"
mkdir -p "$OUT"
cp -R build/Fillm.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.fillm.check" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
defaults write app.fillm.check migrated -bool YES
open -g -n -W "$APP" --args --permission-check "$OUT"
defaults delete app.fillm.check 2>/dev/null || true
cat "$OUT/permission-check.txt"
