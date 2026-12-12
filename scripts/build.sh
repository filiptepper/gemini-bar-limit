#!/bin/bash
# Builds dist/GeminiBarLimit.app (universal: arm64 + x86_64). Needs Xcode Command Line Tools (build-time only).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
BUNDLE_ID="dev.local.geminibarlimit"
APP="dist/GeminiBarLimit.app"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for ARCH in arm64 x86_64; do
  xcrun swiftc -swift-version 5 -parse-as-library -O \
    -target "$ARCH-apple-macos13.0" \
    App/*.swift -o "$TMP/GeminiBarLimit-$ARCH"
done
lipo -create "$TMP"/GeminiBarLimit-arm64 "$TMP"/GeminiBarLimit-x86_64 -output "$APP/Contents/MacOS/GeminiBarLimit"

# App icon: assets/AppIcon.png (1024x1024) -> AppIcon.icns
ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for SZ in 16 32 128 256 512; do
  sips -z $SZ $SZ assets/AppIcon.png --out "$ICONSET/icon_${SZ}x${SZ}.png" >/dev/null
  sips -z $((SZ*2)) $((SZ*2)) assets/AppIcon.png --out "$ICONSET/icon_${SZ}x${SZ}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleExecutable</key><string>GeminiBarLimit</string>
<key>CFBundleName</key><string>GeminiBarLimit</string>
<key>CFBundleDisplayName</key><string>GeminiBarLimit</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>MIT License. Unofficial; not affiliated with Google.</string>
</dict></plist>
PLIST

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
if [ "$CODESIGN_IDENTITY" = "-" ]; then
  # Ad-hoc signature only (local dev / PR CI).
  codesign --force --sign - "$APP"
else
  codesign --force --deep --options runtime --timestamp --sign "$CODESIGN_IDENTITY" "$APP"
  codesign --verify --deep --strict "$APP"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null
echo "Built $APP (v$VERSION)"
lipo -info "$APP/Contents/MacOS/GeminiBarLimit"
