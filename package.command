#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
bash build.command --no-launch --universal
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
mkdir -p dist
DIST="$PWD/dist"
TMP="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/image"
ditto "Order Up.app" "$TMP/image/Order Up.app"
ln -s /Applications "$TMP/image/Applications"
hdiutil create -volname "Order Up" -srcfolder "$TMP/image" -ov -format UDZO "$TMP/OrderUp-${VERSION}-macOS.dmg"
hdiutil verify "$TMP/OrderUp-${VERSION}-macOS.dmg"
mv -f "$TMP/OrderUp-${VERSION}-macOS.dmg" "$DIST/"
(cd "$DIST" && shasum -a 256 "OrderUp-${VERSION}-macOS.dmg" > "OrderUp-${VERSION}-macOS.dmg.sha256")
echo "Packaged: $DIST/OrderUp-${VERSION}-macOS.dmg"
echo "This is an ad-hoc-signed, unnotarized build; Gatekeeper may block it on other Macs."
