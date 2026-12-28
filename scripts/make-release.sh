#!/bin/bash
# Makes a copy of Eddeh other people can download: build/release/Eddeh-<version>.dmg
#
#   ./scripts/make-release.sh            build, sign with Developer ID, notarize, staple, DMG
#   ./scripts/make-release.sh --no-notarize   the same without Apple's notary (macOS will warn on
#                                         other Macs: for a look only, never to publish)
#
# Needs, on the Mac that runs it:
#   - a "Developer ID Application" certificate in the keychain, or
#     RELEASE_IDENTITY="Developer ID Application: ..." to pick another;
#   - for notarizing, a notarytool profile stored once in the keychain:
#       xcrun notarytool store-credentials eddeh-notary \
#         --apple-id <Apple ID> --team-id <team ID> --password <app-specific password>
#     (NOTARY_PROFILE=<name> to use another name).
#
# The app is signed with Resources/Eddeh.entitlements only: no provisioning profile and no
# get-task-allow, which the notary refuses. It doesn't touch /Applications/Eddeh.app: the
# installed copy keeps its own signature and permissions.
#
# To publish: a GitHub release on xgaps/eddeh-app with the DMG uploaded as Eddeh.dmg (the
# site's Download buttons ask GitHub for the newest release's Eddeh.dmg) and its .sha256.
set -euo pipefail
cd "$(dirname "$0")/.."

NOTARIZE=1
[ "${1:-}" = "--no-notarize" ] && NOTARIZE=0
PROFILE="${NOTARY_PROFILE:-eddeh-notary}"

IDENTITY="${RELEASE_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/Developer ID Application/ {print $2; exit}')
fi
if [ -z "$IDENTITY" ]; then
  echo "error: no Developer ID Application certificate in the keychain." >&2
  exit 1
fi

if [ "$NOTARIZE" = 1 ] && ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "error: no notarytool profile \"$PROFILE\". Store it once with:" >&2
  echo "  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <team ID> --password <app-specific password>" >&2
  echo "or run with --no-notarize for a copy that only you look at." >&2
  exit 1
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" Resources/Info.plist)
OUT=build/release
APP="$OUT/Eddeh.app"
DMG="$OUT/Eddeh-$VERSION.dmg"
STAGE="$OUT/dmg"

echo "Eddeh $VERSION ($BUILD), signed by: $IDENTITY"

swift build -c release
BIN_DIR=$(swift build -c release --show-bin-path)

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Eddeh" "$APP/Contents/MacOS/Eddeh"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/SecretNet.bin Resources/THIRD-PARTY-NOTICES.txt "$APP/Contents/Resources/"

codesign --force --options runtime --timestamp \
  --entitlements Resources/Eddeh.entitlements \
  --identifier app.eddeh.mac --sign "$IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

notarize() {
  # $1: a .zip or .dmg to send to Apple's notary; waits for the answer.
  local out id
  out=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait 2>&1) || true
  echo "$out"
  id=$(echo "$out" | awk '/^  id:/ {print $2; exit}')
  if ! echo "$out" | grep -q "status: Accepted"; then
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
    echo "error: the notary didn't accept $1" >&2
    exit 1
  fi
}

if [ "$NOTARIZE" = 1 ]; then
  # The app first, so its ticket can be stapled to it: it then opens without a
  # network check once copied out of the DMG.
  ditto -c -k --keepParent "$APP" "$OUT/Eddeh-app.zip"
  notarize "$OUT/Eddeh-app.zip"
  rm -f "$OUT/Eddeh-app.zip"
  xcrun stapler staple "$APP"
fi

# The DMG: the app and a link to Applications to drag it onto.
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Eddeh.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Eddeh" -srcfolder "$STAGE" -fs HFS+ -format UDZO \
  -imagekey zlib-level=9 -ov "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

if [ "$NOTARIZE" = 1 ]; then
  notarize "$DMG"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi
spctl --assess --type execute --verbose=2 "$APP" || true

shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "Made $DMG ($(du -h "$DMG" | cut -f1))"
echo "Once this DMG is tested and published as the latest release, run"
echo "python3 scripts/make-site.py and push, so eddeh.app shows the new version."
