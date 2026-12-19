#!/bin/bash
# Builds "Android Photo Import.app" into ./build (universal: Apple Silicon + Intel).
#
#   scripts/build-app.sh                 # ad-hoc signed, runs on this Mac
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" scripts/build-app.sh   # release signing 
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="Android Photo Import"
BUNDLE_ID="com.pingponghero.android-photo-import"     # change if you publish under another identity
VERSION="${VERSION:-0.1.0}"
APP="build/$NAME.app"

swift build -c release --arch arm64 --arch x86_64 --product AndroidPhotoImport
# Ask SwiftPM where it put the binary (the folder differs between toolchain versions).
BIN="$(swift build -c release --arch arm64 --arch x86_64 --product AndroidPhotoImport --show-bin-path | tail -1)/AndroidPhotoImport"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AndroidPhotoImport"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>AndroidPhotoImport</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSRemovableVolumesUsageDescription</key>
  <string>Android Photo Import copies a second backup of your photos to your external drive.</string>
</dict></plist>
PLIST

# "-" = ad-hoc signature (fine for running locally). Release builds pass a Developer ID
# identity and hardened runtime instead.
IDENTITY="${SIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ]; then
  codesign --force --options runtime --sign - "$APP"
else
  # Developer ID: hardened runtime + secure timestamp, both required for notarization.
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"
echo "Built $APP"
lipo -archs "$APP/Contents/MacOS/AndroidPhotoImport"
