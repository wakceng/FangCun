#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
bash "$FANGCUN_ROOT/scripts/build-app.sh"
APP="$(cat "$FANGCUN_ROOT/build/app-path.txt")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
STAGING="$(mktemp -d "${TMPDIR:-/private/tmp}/FangCun-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP" "$STAGING/FangCun.app"
codesign --verify --strict "$STAGING/FangCun.app"
ln -s /Applications "$STAGING/Applications"
mkdir -p "$FANGCUN_ROOT/dist"
DMG="$FANGCUN_ROOT/dist/FangCun-$VERSION-dev-arm64.dmg"
hdiutil create -volname '方寸 FangCun · 开发预览' -srcfolder "$STAGING" -format UDZO -ov "$DMG"
hdiutil verify "$DMG"
shasum -a 256 "$DMG" > "$DMG.sha256"
echo "Created development preview: $DMG"
echo 'This image is not notarized; cross-Mac hardware and installation acceptance remains pending.'
