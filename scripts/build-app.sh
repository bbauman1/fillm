#!/bin/bash
# Builds Fillm.app and installs it to /Applications, like the DMG does.
# Signs with your Apple Development identity if you have one, so macOS keeps
# the Screen Recording permission across rebuilds. Otherwise signs ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Fillm"

APP="build/Fillm.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Fillm"
# Without what's only for debugging, which has the paths of this Mac's folders in it.
strip -S -x "$APP/Contents/MacOS/Fillm"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# Updates. Its XPC services are only for sandboxed apps, and the headers only for building.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
ditto "$(dirname "$BIN")/Sparkle.framework" "$SPARKLE"
for part in XPCServices Headers PrivateHeaders Modules; do rm -rf "$SPARKLE/$part" "$SPARKLE/Versions/B/$part"; done
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/Acknowledgements.txt "$APP/Contents/Resources/Acknowledgements.txt"

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}"
# Only releases update themselves. Another build would be replaced by one with a different signature,
# and lose its permissions.
case "$IDENTITY" in "Developer ID"*) ;; *) /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$APP/Contents/Info.plist" ;; esac
# From the inside out, as each signature covers what's in it. Only Fillm itself gets the entitlements.
sign() {
  for part in "$SPARKLE/Versions/B/Autoupdate" "$SPARKLE/Versions/B/Updater.app" "$SPARKLE"; do codesign --force "$@" "$part"; done
  codesign --force "$@" --entitlements Resources/Fillm.entitlements "$APP"
}
if [ -n "$IDENTITY" ]; then
  echo "Signing with: $IDENTITY"
  # Apple only notarizes apps with a timestamp.
  case "$IDENTITY" in "Developer ID"*) STAMP=--timestamp ;; *) STAMP=--timestamp=none ;; esac
  sign --options runtime $STAMP --sign "$IDENTITY"
else
  echo "No signing identity found; signing ad hoc (Screen Recording permission may be asked again after each rebuild)."
  sign --sign -
fi

if [ "${INSTALL:-1}" = "1" ]; then
  DEST="/Applications/Fillm.app"
  OLD="$HOME/Applications/Fillm.app" # where it went until 0.1.1
  if [ ! -w /Applications ]; then
    echo "This account can't write to /Applications, so nothing was installed. The app is in $APP."
    exit 1
  fi
  # A recording or voice note has a folder from the start, and its text only once it's finished.
  if pgrep -xq Fillm && [ "${FORCE:-0}" != "1" ]; then
    for folder in $(find "$HOME/Library/Caches/Fillm" -maxdepth 1 \( -name 'feedback-*' -o -name 'voice-*' \) -mmin -120 2>/dev/null); do
      if ! ls "$folder"/*-transcript*.md >/dev/null 2>&1 && ! ls "$folder"/voice-*.json >/dev/null 2>&1; then
        echo "A recording is running (${folder##*/}), so nothing was installed. Stop it first, or use FORCE=1."
        exit 1
      fi
    done
  fi
  pkill -x Fillm 2>/dev/null || true
  # Two copies would be confusing, in Spotlight and in System Settings.
  [ ! -d "$OLD" ] || mv "$OLD" "$HOME/.Trash/Fillm $(date +%Y-%m-%d-%H%M%S).app"
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  # Right after quitting, macOS may refuse to open it for a moment.
  for _ in 1 2 3 4 5; do open "$DEST" 2>/dev/null && break; sleep 1; done
  echo "Installed to $DEST"
fi
