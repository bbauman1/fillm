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
# Releases go to the public repo, which also has the code.
# Needs a signed-in `gh` (GitHub CLI).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${RELEASE_REPO:-bbauman1/fillm}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
TAG="v$VERSION"
DMG="build/Fillm-$VERSION.dmg"
LINK="https://github.com/$REPO/releases/latest/download/Fillm.dmg"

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
if [ "${DRY_RUN:-0}" = "1" ]; then
  echo "Ready to publish $DMG to $REPO as $TAG. Nothing was published."
  exit 0
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp "$DMG" "$STAGE/Fillm.dmg"
gh release create "$TAG" "$STAGE/Fillm.dmg" --repo "$REPO" --title "Fillm $VERSION" --notes "Fillm $VERSION for Mac." --latest

# Download it the way anyone else would, without signing in, and compare.
curl -fsSL --retry 5 --retry-all-errors -o "$STAGE/downloaded.dmg" "$LINK"
if ! cmp -s "$DMG" "$STAGE/downloaded.dmg"; then
  echo "Published $TAG, but $LINK gives a different file. Look at https://github.com/$REPO/releases"
  exit 1
fi
echo "Published $TAG. Link to share: $LINK"
