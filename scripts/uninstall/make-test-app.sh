#!/bin/bash
# Makes a made-up app with made-up leftovers in the home folder, for
# trying Storage's Uninstall without touching a real app
# (AppUninstall.swift; the debug hooks `uninstall run` and `uninstall
# undo` work only on bundle ids that start with app.eddeh.test.).
# It only creates files, and prints every path it made, so they can be
# moved to the Trash by hand after the test.
#
# What should go: the app, Application Support/Eddeh Uninstall Test (by
# name), Caches/app.eddeh.test.uninstall, its Preferences plist, its
# ByHost plist, Saved Application State, HTTPStorages, a LaunchAgent that
# isn't loaded, a crash report. What should show unticked:
# ~/.eddehuninstalltest. What must stay: everything of the second app,
# "Eddeh Uninstall Test Helper" (app.eddeh.test.uninstall.helper), whose
# id starts with the first app's.
set -euo pipefail

NAME="Eddeh Uninstall Test"
ID="app.eddeh.test.uninstall"
HELPER="Eddeh Uninstall Test Helper"
HELPER_ID="$ID.helper"
APPS="$HOME/Applications"
L="$HOME/Library"

leftovers=(
  "$L/Application Support/$NAME"
  "$L/Caches/$ID"
  "$L/Preferences/$ID.plist"
  "$L/Preferences/ByHost/$ID.00000000-0000-0000-0000-000000000000.plist"
  "$L/Saved Application State/$ID.savedState"
  "$L/HTTPStorages/$ID"
  "$L/LaunchAgents/$ID.agent.plist"
  "$L/Logs/DiagnosticReports/EddehUninstallTest_2026-12-28-120000_Mac.ips"
  "$HOME/.eddehuninstalltest"
)
keep=(
  "$L/Caches/$HELPER_ID"
  "$L/Preferences/$HELPER_ID.plist"
  "$L/Application Support/$HELPER"
)

for path in "$APPS/$NAME.app" "$APPS/$HELPER.app" "${leftovers[@]}" "${keep[@]}"; do
  if [[ -e "$path" ]]; then
    echo "already there, stopping: $path" >&2
    exit 1
  fi
done

plist() { # path id name executable
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>$3</string>
<key>CFBundleExecutable</key><string>$4</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
</dict></plist>
PLIST
}

app() { # name id executable
  local path="$APPS/$1.app"
  mkdir -p "$path/Contents/MacOS"
  plist "$path/Contents/Info.plist" "$2" "$1" "$3"
  printf '#!/bin/sh\nexit 0\n' > "$path/Contents/MacOS/$3"
  chmod +x "$path/Contents/MacOS/$3"
  echo "$path"
}

app "$NAME" "$ID" "EddehUninstallTest"
app "$HELPER" "$HELPER_ID" "EddehUninstallTestHelper"

for path in "${leftovers[@]}" "${keep[@]}"; do
  case "$path" in
    *.plist|*.ips) mkdir -p "$(dirname "$path")"; printf 'test\n' > "$path" ;;
    *) mkdir -p "$path"; head -c 200000 /dev/zero > "$path/data" ;;
  esac
  echo "$path"
done
