#!/bin/bash
# Packs build/Android Photo Import.app into build/AndroidPhotoImport-<version>.dmg
# (drag-to-Applications layout). With SIGN_IDENTITY set it signs the .dmg too.
# Notarizing is done by the release workflow (.github/workflows/release.yml) or by hand:
#   xcrun notarytool submit build/*.dmg --keychain-profile PROFILE --wait && xcrun stapler staple build/*.dmg
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${VERSION:-0.1.0}"
APP="build/Android Photo Import.app"
DMG="build/AndroidPhotoImport-$VERSION.dmg"
[ -d "$APP" ] || { echo "Run scripts/build-app.sh first." >&2; exit 1; }

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Android Photo Import" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
if [ -n "${SIGN_IDENTITY:-}" ]; then codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG"; fi
echo "Built $DMG"
