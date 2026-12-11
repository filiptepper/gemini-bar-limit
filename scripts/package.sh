#!/bin/bash
# Packages dist/GeminiBarLimit.app into dist/GeminiBarLimit-<version>-macOS.zip plus a .sha256 file.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
[ -d dist/GeminiBarLimit.app ] || ./scripts/build.sh
ZIP="GeminiBarLimit-$VERSION-macOS.zip"
rm -f "dist/$ZIP" "dist/$ZIP.sha256" "dist/GeminiBarLimit-macOS.zip"

# ditto preserves code signatures and macOS bundle metadata
ditto -c -k --keepParent dist/GeminiBarLimit.app "dist/$ZIP"
(cd dist && shasum -a 256 "$ZIP" > "$ZIP.sha256" && cat "$ZIP.sha256")
cp "dist/$ZIP" dist/GeminiBarLimit-macOS.zip
