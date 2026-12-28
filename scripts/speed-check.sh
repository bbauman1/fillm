#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
INSTALL=0 ./scripts/build-app.sh >/dev/null
DIR="$PWD/build/speed-check"
OUT="$DIR/speed-check.txt"
rm -rf "$DIR"
mkdir -p "$DIR"
say -o "$DIR/short.aiff" "Can you move the meeting to three thirty tomorrow?"
say -o "$DIR/medium.aiff" "Hey, so I was looking at the settings page and I think the save button should be on the right side. Also, the spacing between the two sections looks a bit off, can you make it sixteen points instead of twelve? Thanks."
say -o "$DIR/long.aiff" "Okay, so here is what I want to change in the onboarding flow. First, the welcome screen should not ask for the microphone right away, because people have no idea yet why the app needs it. Second, move the shortcut picker to the second page and show the default shortcut in a big key cap, so that it is obvious what to press. Third, when the model is still downloading, show how many megabytes are left and roughly how long it will take, instead of only a spinner. And finally, after the last page, open the menu bar popover once so people can see where the app lives."
open -g -n -W build/Fillm.app --args --speed-check "$OUT" "$@" "$DIR"/*.aiff
cat "$OUT"
