#!/bin/bash
# Tests the clipboard's secret detector (SecretText.swift with the
# SecretNet network) on its own, also off the Mac: Foundation only, with
# Accelerate where there is one. Exits 1 if a case is wrong.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cp scripts/test-secret-text.swift "$out/main.swift"
cp Resources/SecretNet.bin "$out/SecretNet.bin"
swiftc -O -module-name SecretTest Sources/Eddeh/Tools/Clipboard/SecretText.swift \
  Sources/Eddeh/Tools/Clipboard/SecretNet.swift "$out/main.swift" -o "$out/test"
"$out/test"
