#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/films"
APP="$PWD/build/check/Fillm Check.app"
INSTALL=0 ./scripts/build-app.sh >/dev/null
rm -rf "$PWD/build/check"
mkdir -p "$PWD/build/check" "$OUT"
cp -R build/Fillm.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.fillm.check" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" 2>/dev/null
defaults write app.fillm.check migrated -bool YES
open -g -n -W "$APP" --args --films "$OUT" "$@"
defaults delete app.fillm.check 2>/dev/null || true
ls "$OUT"
