#!/bin/bash
# Checks recording while the speech model is still being downloaded, and with Apple's missing.
# Runs a copy with another ID, invisible windows and its own clipboard. Needs the model on this Mac:
# the last part downloads a piece of it again, into build/.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/build/waiting-check"
APP="$OUT/Fillm Check.app"
MODEL="$HOME/Library/Application Support/Fillm/Models/cohere-transcribe-2.0-nano"
INSTALL=0 ./scripts/build-app.sh >/dev/null
rm -rf "$PWD/build/waiting-check"
mkdir -p "$OUT"
cp -R build/Fillm.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.fillm.check" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
say -o "$OUT/voice.aiff" "Please make the lemonade button bigger and move it to the left."
if [ -d "$MODEL" ]; then
  cp -cR "$MODEL" "$OUT/model"
  # The largest file, as if it was two thirds done.
  BIG="$(find "$OUT/model" -type f -exec stat -f '%z %N' {} + | sort -rn | head -1 | cut -d' ' -f2-)"
  mv "$BIG" "$BIG.partial"
  truncate -s $(( $(stat -f %z "$BIG.partial") * 2 / 3 )) "$BIG.partial"
fi
defaults write app.fillm.check migrated -bool YES
defaults write app.fillm.check invisibleForCheck -bool YES
open -g -n -W "$APP" --args --waiting-check "$OUT" "$OUT/voice.aiff" lemonade
defaults delete app.fillm.check 2>/dev/null || true
rm -rf "$OUT/model"
cat "$OUT/waiting-check.txt"
! grep -q FAIL "$OUT/waiting-check.txt"
