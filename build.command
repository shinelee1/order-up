#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
LAUNCH=1
UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --no-launch) LAUNCH=0 ;;
    --universal) UNIVERSAL=1 ;;
    *) echo "Usage: bash build.command [--no-launch] [--universal]" >&2; exit 2 ;;
  esac
done
if [[ "$(uname -s)" != Darwin ]]; then echo "Order Up requires macOS 14 or newer."; exit 1; fi
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Install Apple's Command Line Tools with: xcode-select --install"
  exit 1
fi
VERSION="$(sw_vers -productVersion)"
if [[ "${VERSION%%.*}" -lt 14 ]]; then echo "Order Up requires macOS 14 or newer."; exit 1; fi
mkdir -p .build
TMP="$(mktemp -d "$PWD/.build/compile.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
APP="$PWD/Order Up.app"
STAGE="$TMP/Order Up.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
cp Assets/*.png Assets/AppIcon.icns "$STAGE/Contents/Resources/"
cp Info.plist "$STAGE/Contents/Info.plist"
compile() {
  xcrun --sdk macosx swiftc -swift-version 5 -target "$1-apple-macosx14.0" \
    -O Sources/main.swift -o "$2" \
    -framework AppKit -framework SwiftUI -framework EventKit
}
if [[ "$UNIVERSAL" -eq 1 ]]; then
  compile arm64 "$TMP/OrderUp-arm64"
  compile x86_64 "$TMP/OrderUp-x86_64"
  xcrun lipo -create "$TMP/OrderUp-arm64" "$TMP/OrderUp-x86_64" -output "$STAGE/Contents/MacOS/OrderUp"
  xcrun lipo "$STAGE/Contents/MacOS/OrderUp" -verify_arch arm64 x86_64
else
  compile "$(uname -m)" "$STAGE/Contents/MacOS/OrderUp"
fi
codesign --force --sign - "$STAGE"
codesign --verify --strict "$STAGE"
# Do not replace the previous working build until compilation and signing succeed.
if [[ -e "$APP" ]]; then
  mv "$APP" "$TMP/previous.app"
fi
if ! mv "$STAGE" "$APP"; then
  if [[ -e "$TMP/previous.app" ]]; then mv "$TMP/previous.app" "$APP"; fi
  exit 1
fi
echo "Built $APP"
if [[ "$LAUNCH" -eq 1 ]]; then open "$APP"; fi
