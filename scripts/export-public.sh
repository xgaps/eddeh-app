#!/bin/bash
# Copies the files that belong in the public repository (xgaps/eddeh-app)
# into a folder, then checks the copy for private details.
#
#   ./scripts/export-public.sh <folder>
#
# The public repository is a copy of this one without its history and
# without the private notes (CLAUDE.md) and the screenshots taken on the
# maintainer's Mac (docs/). Only the paths in KEEP are copied.
set -euo pipefail

OUT="${1:?usage: export-public.sh <folder>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

KEEP=(
  .gitignore
  Package.swift
  README.md
  LICENSE
  CONTRIBUTING.md
  THIRD_PARTY_NOTICES.md
  wrangler.jsonc
  Resources
  Sources
  scripts
  server
  site
  docs/screenshots/download-audio-done.png
  docs/readme
)

mkdir -p "$OUT"
for path in "${KEEP[@]}"; do
  if [ ! -e "$path" ]; then
    echo "missing: $path" >&2
    exit 1
  fi
  # Tracked files only, so nothing ignored or untracked comes along.
  git ls-files -z -- "$path" | while IFS= read -r -d '' f; do
    mkdir -p "$OUT/$(dirname "$f")"
    cp -p "$f" "$OUT/$f"
  done
done

# Private details that must never be in the public copy.
PATTERNS='ahmed\.janim|aquabyte|ahmed_janim|yahoo\.com|hotmail|nader@|BABYSNAPS|43P664Y7X9|JWJ5URER2S|/Users/ahmed|Ahmed Janim|BEGIN [A-Z ]*PRIVATE KEY|ghp_[A-Za-z0-9]{20}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9]{20}'
if grep -rIlE --exclude=export-public.sh "$PATTERNS" "$OUT"; then
  echo "private details found in the files above: not exported" >&2
  exit 1
fi
if find "$OUT" -name 'CLAUDE.md' -o -name '*.mobileprovision' -o -name '*.provisionprofile' -o -name '*.p12' | grep -q .; then
  echo "a private file was copied" >&2
  exit 1
fi
echo "exported $(find "$OUT" -type f | wc -l | tr -d ' ') files to $OUT"
