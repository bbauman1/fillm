#!/bin/bash
# Checks that setup comes back on the same page, however Fillm was quit. Uses a copy of the app with its
# own ID and settings, and an invisible window, so your Fillm, its permissions and your screen are left alone.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${BUILD:-1}" = 0 ] || INSTALL=0 ./scripts/build-app.sh >/dev/null 2>&1
ID=app.fillm.reopencheck
DIR="$PWD/build/reopen-check"; APP="$DIR/Fillm Reopen Check.app"; BIN="$APP/Contents/MacOS/Fillm"
rm -rf "$DIR"; mkdir -p "$DIR"
cp -R build/Fillm.app "$APP"
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $ID" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
xcrun swiftc -o "$DIR/quit" scripts/quit-app.swift
xcrun swiftc -o "$DIR/windows" - <<'S'
import AppKit
let pid = NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[1]).first?.processIdentifier ?? -1
let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let setup = all.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowIsOnscreen as String] as? Bool == true
    && (($0[kCGWindowBounds as String] as? [String: Any])?["Height"] as? Int) == 560 }
print(setup.count)
S
cleanup() { pkill -9 -f "$BIN" 2>/dev/null || true; defaults delete $ID 2>/dev/null || true; rm -rf "$DIR"; }
trap cleanup EXIT
FAILED=0
expect() { # what, windows, page, done
  local got="$("$DIR/windows" $ID) window, page $(defaults read $ID setupStep 2>/dev/null || echo -), done $(defaults read $ID setupDone 2>/dev/null || echo -)"
  if [ "$got" = "$2 window, page $3, done $4" ]; then echo "ok   $1"; else echo "FAIL $1: $got"; FAILED=1; fi
}
start() { open -g -a "$APP"; sleep 3; }
gone() { for _ in $(seq 50); do pgrep -f "$BIN" >/dev/null || return 0; sleep 0.1; done; echo "FAIL it didn't quit"; FAILED=1; }

defaults delete $ID 2>/dev/null || true
defaults write $ID migrated -bool true; defaults write $ID invisibleForCheck -bool true; defaults write $ID appleSpeechOnly -bool true
start; expect "the first time, setup opens on the first page" 1 0 0
"$DIR/quit" $ID; gone
defaults write $ID setupStep -int 2; defaults write $ID setupDone -bool false
start; expect "setup opens on the saved page" 1 2 0
"$DIR/quit" $ID; gone; expect "a quit event, like Quit & Reopen, doesn't finish setup" 0 2 0
start; expect "and it comes back on that page" 1 2 0
pkill -TERM -f "$BIN"; gone
start; expect "also after being terminated" 1 2 0
pkill -9 -f "$BIN"; gone
start; expect "also after a crash" 1 2 0
"$DIR/quit" $ID; gone
defaults write $ID setupDone -bool true; defaults write $ID setupStep -int 0
start; expect "once it's done, it stays away" 0 0 1
exit $FAILED
