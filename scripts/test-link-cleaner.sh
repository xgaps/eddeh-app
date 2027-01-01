#!/bin/bash
# Tests the link cleaner (Sources/Eddeh/Tools/Clipboard/LinkCleaner.swift)
# on its own, also off the Mac: Foundation only. Exits 1 if a case is wrong.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cp scripts/test-link-cleaner.swift "$out/main.swift"
swiftc -O -module-name LinkTest Sources/Eddeh/Tools/Clipboard/LinkCleaner.swift "$out/main.swift" -o "$out/test"
"$out/test"
