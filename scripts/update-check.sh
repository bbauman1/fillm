#!/bin/bash
# Checks that an old version of Fillm finds, checks and installs a new one, and refuses one with a wrong signature.
# Runs copies with another ID, an invisible window, a feed on this Mac and a key that's made for this and thrown away.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${BUILD:-1}" = 0 ] || INSTALL=0 ./scripts/build-app.sh >/dev/null
ID=app.fillm.updatecheck PORT="${PORT:-$((20000 + RANDOM % 20000))}"
DIR="$PWD/build/update-check"; APP="$DIR/Fillm Update Check.app"; BIN="$APP/Contents/MacOS/Fillm"
TOOLS=.build/artifacts/sparkle/Sparkle/bin
rm -rf "$DIR"; mkdir -p "$DIR/feed" "$DIR/new"
xcrun swiftc -o "$DIR/quit" scripts/quit-app.swift
make_key() { xcrun swift -e 'import CryptoKit; let k = Curve25519.Signing.PrivateKey(); print(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())'; }
read -r SECRET PUBLIC <<<"$(make_key)"
read -r WRONG _ <<<"$(make_key)"

SERVER=""
cleanup() {
  [ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null || true
  pkill -9 -f "$BIN" 2>/dev/null || true
  defaults delete $ID 2>/dev/null || true
  rm -rf "$DIR" "$HOME/Library/Caches/$ID"
}
trap cleanup EXIT
FAILED=0
result() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1: $2, not $3"; FAILED=1; fi; }

copy() { # where, version
  local plist="$1/Contents/Info.plist"
  rm -rf "$1"; ditto build/Fillm.app "$1"
  /usr/libexec/PlistBuddy -c "Delete :SUFeedURL" "$plist" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" -c "Set :CFBundleVersion $2" -c "Set :CFBundleShortVersionString 0.0.$2" \
    -c "Set :SUPublicEDKey $PUBLIC" -c "Add :SUFeedURL string http://127.0.0.1:$PORT/appcast.xml" \
    -c "Add :NSAppTransportSecurity dict" -c "Add :NSAppTransportSecurity:NSAllowsArbitraryLoads bool true" "$plist"
  # All of it, as Sparkle's installer only talks to an app that's signed by the same team as itself.
  local part sparkle="$1/Contents/Frameworks/Sparkle.framework"
  for part in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle" "$1"; do codesign --force --sign - "$part" 2>/dev/null; done
}
version() { /usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist" 2>/dev/null || echo none; }
offer() { # private key
  rm -rf "$DIR/feed"; mkdir "$DIR/feed"
  ditto -c -k --keepParent "$DIR/new/$(basename "$APP")" "$DIR/feed/Fillm.zip"
  echo "- Something new" >"$DIR/feed/Fillm.md"
  echo "$1" | "$TOOLS/generate_appcast" --ed-key-file - --embed-release-notes --download-url-prefix "http://127.0.0.1:$PORT/" "$DIR/feed" >/dev/null 2>&1 || true
  [ -f "$DIR/feed/appcast.xml" ] || { echo "FAIL there's no appcast"; exit 1; }
}
start() {
  defaults delete $ID 2>/dev/null || true
  rm -rf "$HOME/Library/Caches/$ID"
  for key in migrated invisibleForCheck appleSpeechOnly setupDone; do defaults write $ID $key -bool true; done
  copy "$APP" 1
  open -g -a "$APP"
}
wait_for() { for _ in $(seq "$1"); do ! "${@:2}" || return 0; sleep 1; done; return 1; }
is_ready() { defaults read $ID updateForCheck >/dev/null 2>&1; }
is_new() { [ "$(version)" = 2 ]; }

copy "$DIR/new/$(basename "$APP")" 2
serve() {
  [ -z "$SERVER" ] || kill "$SERVER" 2>/dev/null || true
  python3 -u -m http.server "$PORT" --bind 127.0.0.1 --directory "$DIR/feed" >"$DIR/server.log" 2>&1 &
  SERVER=$!
  sleep 1
}

offer "$SECRET"; serve
start
wait_for 60 is_ready || true
result "it's downloaded and offered in the menu" "$(defaults read $ID updateForCheck 2>/dev/null || echo nothing)" "Restart to Update to 0.0.2"
result "nothing changes until it quits" "$(version)" 1
"$DIR/quit" $ID || true
wait_for 30 is_new || true
result "it's installed after quitting" "$(version)" 2
result "the new one is signed properly" "$(codesign --verify --deep --strict "$APP" 2>&1 && echo yes)" yes

offer "$WRONG"; serve
start
wait_for 20 is_ready || true
result "one with the wrong signature isn't offered" "$(defaults read $ID updateForCheck 2>/dev/null || echo nothing)" nothing
result "but it was looked for" "$(grep -c 'GET /appcast.xml' "$DIR/server.log" | sed 's/^[1-9].*/yes/')" yes
"$DIR/quit" $ID || true
sleep 5
result "and isn't installed" "$(version)" 1
exit $FAILED
