#!/bin/bash
# Builds Eddeh.app from the Swift package.
#   ./scripts/build-app.sh          release build into build/Eddeh.app
#   ./scripts/build-app.sh --open   build, quit any running copy, install to /Applications and launch
#
# Signing, the first that applies:
#   1. SIGN_IDENTITY="Developer ID Application: ..." ./scripts/build-app.sh
#   2. The developer team, when its signing files are on this Mac in
#      ~/Library/Application Support/Eddeh/Signing (left there on 2026-12-07 by
#      make-camera-profiles.sh, which went to Camlight with the Mirror and the camera
#      extension): the Apple Development certificate the profile names. The maintainer's Mac
#      signs this way, and his permissions are tied to it, so it stays.
#   3. The first "Apple Development" identity in your keychain.
#   4. A self-signed "Eddeh Local Signing" certificate (made once by make-signing-cert.sh),
#      so macOS keeps the Screen Recording permission across rebuilds.
#   5. Ad hoc; macOS may ask for the permission again after every rebuild.
# macOS ties permissions to the signature: moving from one of these to another means
# allowing Screen Recording, Accessibility and the rest once more.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
BIN_DIR=$(swift build -c release --show-bin-path)

APP=build/Eddeh.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Eddeh" "$APP/Contents/MacOS/Eddeh"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/SecretNet.bin Resources/THIRD-PARTY-NOTICES.txt "$APP/Contents/Resources/"

LOCAL_IDENTITY="Eddeh Local Signing"
has_local_identity() {
  # Not -v: the self-signed certificate isn't trusted, but codesign can use it.
  security find-identity -p codesigning 2>/dev/null | grep -q "\"$LOCAL_IDENTITY\""
}

# The developer team's signing files.
SIGNING="$HOME/Library/Application Support/Eddeh/Signing"

# Prints the keychain identity (its SHA-1) of a certificate the app's profile names.
team_identity() {
  local plist expires cert hash i=0
  [ -f "$SIGNING/app.provisionprofile" ] && [ -f "$SIGNING/app.entitlements" ] \
    && [ -f "$SIGNING/team" ] || return 1
  plist=$(mktemp)
  security cms -D -i "$SIGNING/app.provisionprofile" > "$plist" 2>/dev/null || { rm -f "$plist"; return 1; }
  expires=$(plutil -extract ExpirationDate raw -o - "$plist" 2>/dev/null || true)
  if [ -n "$expires" ] && [[ "$expires" < "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]]; then
    echo "warning: the team's signing profile expired on $expires (make a new one with Xcode, or remove the Signing folder to sign another way)." >&2
    rm -f "$plist"
    return 1
  fi
  while cert=$(plutil -extract "DeveloperCertificates.$i" raw -o - "$plist" 2>/dev/null); do
    hash=$(printf %s "$cert" | base64 -d | shasum -a 1 | awk '{print toupper($1)}')
    if security find-identity -v -p codesigning 2>/dev/null | grep -q "$hash"; then
      rm -f "$plist"
      echo "$hash"
      return 0
    fi
    i=$((i + 1))
  done
  rm -f "$plist"
  return 1
}

IDENTITY="${SIGN_IDENTITY:-}"
TEAM=""
if [ -z "$IDENTITY" ] && TEAM_HASH=$(team_identity); then
  IDENTITY="$TEAM_HASH"
  TEAM=$(tr -d '[:space:]' < "$SIGNING/team")
fi
if [ -z "$IDENTITY" ]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
fi
if [ -z "$IDENTITY" ]; then
  has_local_identity || ./scripts/make-signing-cert.sh || true
  has_local_identity && IDENTITY="$LOCAL_IDENTITY"
fi

if [ -n "$TEAM" ]; then
  # Signed by the team, exactly as since 2026-12-07 (same certificate,
  # profile and entitlements), so macOS keeps Eddeh's permissions. Eddeh
  # carries no camera extension any more: that is Camlight's.
  echo "Signing with the developer team $TEAM ($IDENTITY)"
  TMP=build/signing-tmp
  rm -rf "$TMP"
  mkdir -p "$TMP"
  # Eddeh's own entitlements, plus what the team's profile adds (who the app is).
  cp Resources/Eddeh.entitlements "$TMP/app.entitlements"
  cp "$SIGNING/app.entitlements" "$TMP/team-app.entitlements"
  /usr/libexec/PlistBuddy -c "Merge $TMP/team-app.entitlements" "$TMP/app.entitlements" >/dev/null 2>&1 || true
  cp "$SIGNING/app.provisionprofile" "$APP/Contents/embedded.provisionprofile"
  codesign --force --options runtime --entitlements "$TMP/app.entitlements" \
    --identifier app.eddeh.mac --sign "$IDENTITY" "$APP"
  codesign --verify --deep --strict "$APP"
elif [ -n "$IDENTITY" ]; then
  echo "Signing with: $IDENTITY"
  codesign --force --deep --options runtime --entitlements Resources/Eddeh.entitlements \
    --identifier app.eddeh.mac --sign "$IDENTITY" "$APP"
else
  echo "warning: no signing identity, signing ad hoc. Screen Recording will be asked again after every rebuild." >&2
  codesign --force --sign - "$APP"
fi

echo "Built $APP"

if [ "${1:-}" = "--open" ]; then
  # Run from /Applications: tools that find apps through Spotlight (like
  # Claude's computer use) don't see build/. Same signature, same permissions.
  pkill -x Eddeh 2>/dev/null || true
  sleep 0.3
  rm -rf /Applications/Eddeh.app
  ditto "$APP" /Applications/Eddeh.app
  open /Applications/Eddeh.app
fi
