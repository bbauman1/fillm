#!/bin/bash
# Puts the DMG that ./scripts/release.sh made on GitHub for anyone to download.
#
#   ./scripts/publish.sh            publishes build/Fillm-<version>.dmg as release v<version>
#   DRY_RUN=1 ./scripts/publish.sh  does every check, and publishes nothing
#
# This link always gives the newest version:
#   https://github.com/bbauman1/fillm/releases/latest/download/Fillm.dmg
# It works because the file is called Fillm.dmg in every release. Don't put the version in that name.
#
# Every release also has an appcast.xml, which tells the Fillm that people already have about it.
# It's signed with the private key that belongs to SUPublicEDKey in Info.plist. That's in this Mac's keychain, under
# "app.fillm.mac". Without it no update can go out, so keep a copy somewhere safe:
#   .build/artifacts/sparkle/Sparkle/bin/generate_keys --account app.fillm.mac -x <file>
#
# What's new comes from docs/release-notes/<version>.md.
#
# Releases go to the public repo, which also has the code.
# Needs a signed-in `gh` (GitHub CLI).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${RELEASE_REPO:-bbauman1/fillm}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
DMG="build/Fillm-$VERSION.dmg"
LATEST="https://github.com/$REPO/releases/latest/download"
LINK="$LATEST/Fillm.dmg"
NOTES="docs/release-notes/$VERSION.md"
SPARKLE=.build/artifacts/sparkle/Sparkle/bin
KEY=app.fillm.mac

if [ ! -f "$DMG" ]; then
  echo "There's no $DMG. Run ./scripts/release.sh first."
  exit 1
fi
# Only a DMG that Apple has checked goes out. Anything else shows people a warning when they open it.
if ! xcrun stapler validate "$DMG" >/dev/null 2>&1 ||
   ! spctl -a -t open --context context:primary-signature "$DMG" 2>/dev/null; then
  echo "$DMG isn't notarized, so it wasn't published. Run ./scripts/release.sh without DRAFT or NOTARIZE=0."
  exit 1
fi
# Listing fails when GitHub can't be reached, so that isn't mistaken for "no such release".
TAGS="$(gh release list --repo "$REPO" --limit 1000 --json tagName --jq '.[].tagName')"
if grep -qxF "$TAG" <<<"$TAGS"; then
  echo "$TAG is already published. Raise CFBundleShortVersionString in Resources/Info.plist, then run ./scripts/release.sh."
  exit 1
fi
if [ ! -s "$NOTES" ]; then
  echo "Write what's new in $NOTES first. People see it on GitHub and when they look for updates."
  exit 1
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
mkdir "$STAGE/files"
cp "$DMG" "$STAGE/files/Fillm.dmg"
cp "$NOTES" "$STAGE/files/Fillm.md" # found by its name
"$SPARKLE/generate_appcast" --account "$KEY" --embed-release-notes --maximum-deltas 0 \
  --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" --link "https://github.com/$REPO" "$STAGE/files"
APPCAST="$STAGE/files/appcast.xml"
build_of() { sed -n 's/.*<sparkle:version>\([0-9]*\)<.*/\1/p' "$1" | head -1; }
# An app that doesn't trust the signature would never update again.
APP_KEY="$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' build/Fillm.app/Contents/Info.plist)"
if [ "$("$SPARKLE/generate_keys" --account "$KEY" -p)" != "$APP_KEY" ] || ! "$SPARKLE/sign_update" --account "$KEY" --verify "$APPCAST" ||
   ! grep -q 'sparkle:edSignature="' "$APPCAST"; then
  echo "The update isn't signed with the key that Fillm trusts, so nothing was published."
  exit 1
fi
# Fillm compares CFBundleVersion, not the version that people see. The first release with updates has nothing to compare to.
STATUS="$(curl -sSL -o "$STAGE/published.xml" -w '%{http_code}' "$LATEST/appcast.xml")"
case "$STATUS" in
  200) OLD="$(build_of "$STAGE/published.xml")" ;;
  404) OLD=1 ;;
  *) echo "Couldn't look up the published version (HTTP $STATUS), so nothing was published."; exit 1 ;;
esac
if [ "$(build_of "$APPCAST")" -le "$OLD" ]; then
  echo "CFBundleVersion in Resources/Info.plist has to be higher than $OLD. Raise it, then run ./scripts/release.sh."
  exit 1
fi
if [ "${DRY_RUN:-0}" = "1" ]; then
  cp "$APPCAST" build/appcast.xml
  echo "Ready to publish $DMG to $REPO as $TAG, with build/appcast.xml. Nothing was published."
  exit 0
fi
gh release create "$TAG" "$STAGE/files/Fillm.dmg" "$APPCAST" --repo "$REPO" --title "Fillm $VERSION" --notes-file "$NOTES" --latest

# Download it the way anyone else would, without signing in, and compare.
curl -fsSL --retry 5 --retry-all-errors -o "$STAGE/downloaded.dmg" "$LINK"
if ! cmp -s "$DMG" "$STAGE/downloaded.dmg"; then
  echo "Published $TAG, but $LINK gives a different file. Look at https://github.com/$REPO/releases"
  exit 1
fi
curl -fsSL --retry 5 --retry-all-errors -o "$STAGE/downloaded.xml" "$LATEST/appcast.xml"
if ! cmp -s "$APPCAST" "$STAGE/downloaded.xml"; then
  echo "Published $TAG, but $LATEST/appcast.xml gives a different file, so nobody gets the update yet."
  exit 1
fi
echo "Published $TAG. Link to share: $LINK"
