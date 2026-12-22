#!/bin/bash
# Makes build/Fillm-<version>.dmg to send to people.
#
#   ./scripts/release.sh             builds, signs, has Apple check it (notarize), verifies
#   NOTARIZE=0 ./scripts/release.sh  signed the same way, but nothing is sent to Apple, to try on this Mac
#   DRAFT=1 ./scripts/release.sh     the same DMG signed for this Mac only, to look at
#
# Needs, once:
#   1. A "Developer ID Application" certificate (G2). Only the team's Account Holder can make it.
#      Make a key and a signing request:
#        mkdir -p build/signing && openssl req -new -newkey rsa:2048 -nodes -keyout build/signing/devid.key \
#          -out build/signing/Fillm.certSigningRequest -subj "/CN=Developer ID"
#      upload build/signing/Fillm.certSigningRequest at
#      https://developer.apple.com/account/resources/certificates/add
#      then run ./scripts/import-certificate.sh <the downloaded .cer>
#   2. A signed-in `asc` (App Store Connect CLI), or a notarytool profile:
#      xcrun notarytool store-credentials FillmNotary
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${NOTARY_PROFILE:-FillmNotary}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)"
DMG="build/Fillm-$VERSION.dmg"

if [ "${DRAFT:-0}" = "1" ]; then
  DMG="build/Fillm-$VERSION-draft.dmg"
  IDENTITY=""
else
  IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
  if [ -z "$IDENTITY" ]; then
    echo "No \"Developer ID Application\" certificate found. The top of this script says how to make one."
    echo "To only see the DMG, run: DRAFT=1 $0"
    exit 1
  fi
  if [ "${NOTARIZE:-1}" = "0" ]; then
    DMG="build/Fillm-$VERSION-not-notarized.dmg"
  elif xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    NOTARY=notarytool
  elif command -v asc >/dev/null && asc notarization list >/dev/null 2>&1; then
    NOTARY=asc
  else
    echo "Can't sign in to Apple's notary service. The top of this script says how."
    exit 1
  fi
fi

INSTALL=0 SIGN_IDENTITY="$IDENTITY" ./scripts/build-app.sh
APP="build/Fillm.app"
codesign --verify --deep --strict --verbose=1 "$APP"
if grep -rqaF -e "/Users/" -e "$(id -un)" "$APP"; then
  echo "The app has paths of this Mac's folders in it, so no DMG was made."
  exit 1
fi
# To make sense of crash reports, as the app itself comes without it.
mkdir -p build/symbols
cp "$(swift build -c release --show-bin-path)/Fillm" "build/symbols/Fillm-$VERSION-$(git rev-parse --short HEAD)"

# Two small packages that write the Finder window's layout. They stay in build/.
if [ ! -x build/dmg-venv/bin/python ]; then
  python3 -m venv build/dmg-venv
  build/dmg-venv/bin/pip install -q ds_store==1.3.1 mac_alias==2.2.2
fi

STAGE="$(mktemp -d)"; MOUNT=""
trap '[ -z "$MOUNT" ] || hdiutil detach -quiet "$MOUNT" || true; rm -rf "$STAGE"' EXIT
mkdir "$STAGE/files"
cp -R "$APP" "$STAGE/files/"
ln -s /Applications "$STAGE/files/Applications"
mkdir "$STAGE/files/.background"
cp Resources/dmg-background.tiff "$STAGE/files/.background/background.tiff"
cp Resources/AppIcon.icns "$STAGE/files/.VolumeIcon.icns"
hdiutil create -quiet -volname "Fillm" -srcfolder "$STAGE/files" -fs HFS+ -format UDRW "$STAGE/rw.dmg"
MOUNT="$(hdiutil attach -nobrowse -noautoopen "$STAGE/rw.dmg" | awk -F'\t' '/\/Volumes\// {print $NF}')"
build/dmg-venv/bin/python scripts/dmg_layout.py "$MOUNT" "Fillm.app"
xcrun SetFile -a C "$MOUNT" 2>/dev/null || true # use the volume's own icon
sync
hdiutil detach -quiet "$MOUNT"; MOUNT=""
rm -f "$DMG"
hdiutil convert -quiet "$STAGE/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG"

if [ "${DRAFT:-0}" = "1" ]; then
  echo "Made $DMG ($(du -h "$DMG" | cut -f1)). It isn't notarized, so don't send it to anyone."
  exit 0
fi

codesign --force --timestamp --sign "$IDENTITY" "$DMG"
if [ "${NOTARIZE:-1}" = "0" ]; then
  codesign --verify "$DMG"
  echo "Made $DMG ($(du -h "$DMG" | cut -f1)). Apple hasn't checked it, so don't send it to anyone."
  exit 0
fi
if [ "$NOTARY" = asc ]; then
  asc notarization submit --file "$DMG" --wait --output table
else
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
fi
# Fails if Apple turned it down. `asc notarization log --id <id>` says why.
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl -a -vvv -t open --context context:primary-signature "$DMG"
MOUNT="$(hdiutil attach -readonly -nobrowse -noautoopen "$DMG" | awk -F'\t' '/\/Volumes\// {print $NF}')"
spctl -a -vvv "$MOUNT/Fillm.app"
echo "Ready to send: $DMG ($(du -h "$DMG" | cut -f1))"
echo "To put it on GitHub for anyone to download: ./scripts/publish.sh"
