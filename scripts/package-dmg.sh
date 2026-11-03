#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
source "$FANGCUN_ROOT/scripts/signing.sh"
export CONFIGURATION="${CONFIGURATION:-release}"
export FANGCUN_DISTRIBUTION="${FANGCUN_DISTRIBUTION:-local}"
fangcun_prepare_signing "$CONFIGURATION"
if [[ "$FANGCUN_DISTRIBUTION" == developer-id && -z "${FANGCUN_NOTARY_PROFILE:-}" ]]; then
    echo 'Developer ID packaging requires FANGCUN_NOTARY_PROFILE naming an existing keychain profile.' >&2
    echo 'No build or upload has started. See docs/distribution.md.' >&2
    exit 1
fi
# Packaging must not replace the development launcher's saved application path.
FANGCUN_BUILD_STAGE_ONLY=1 bash "$FANGCUN_ROOT/scripts/build-app.sh"
IFS= read -r APP < "$FANGCUN_ROOT/build/staged-app-path.txt"
if [[ "$FANGCUN_DISTRIBUTION" == developer-id ]]; then
    # Staple the app before making the image, so a copied app also carries its
    # ticket offline. Notarizing only the outer DMG cannot staple the inner app.
    bash "$FANGCUN_ROOT/scripts/notarize.sh" "$APP"
fi
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
STAGING="$(mktemp -d "${TMPDIR:-/private/tmp}/FangCun-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
FANGCUN_IMAGE_CONTENTS="$STAGING/contents"
mkdir "$FANGCUN_IMAGE_CONTENTS"
ditto "$APP" "$FANGCUN_IMAGE_CONTENTS/FangCun.app"
codesign --verify --strict "$FANGCUN_IMAGE_CONTENTS/FangCun.app"
ln -s /Applications "$FANGCUN_IMAGE_CONTENTS/Applications"
mkdir -p "$FANGCUN_ROOT/dist"
FANGCUN_DMG_NAME="FangCun-$VERSION-dev-arm64.dmg"
FANGCUN_VOLUME='方寸 FangCun · 开发预览'
if [[ "$FANGCUN_DISTRIBUTION" == developer-id ]]; then
    FANGCUN_DMG_NAME="FangCun-$VERSION-arm64.dmg"
    FANGCUN_VOLUME='方寸 FangCun'
fi
# Publish only after every required verification succeeds. A failed submission
# leaves no new apparently releasable file in dist/.
FANGCUN_PENDING_DMG="$STAGING/$FANGCUN_DMG_NAME"
hdiutil create -volname "$FANGCUN_VOLUME" -srcfolder "$FANGCUN_IMAGE_CONTENTS" -format UDZO "$FANGCUN_PENDING_DMG"
hdiutil verify "$FANGCUN_PENDING_DMG"
if [[ "$FANGCUN_DISTRIBUTION" == developer-id ]]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$FANGCUN_PENDING_DMG"
    fangcun_verify_developer_id_signature "$FANGCUN_PENDING_DMG" 0
    bash "$FANGCUN_ROOT/scripts/notarize.sh" "$FANGCUN_PENDING_DMG"
fi
DMG="$FANGCUN_ROOT/dist/$FANGCUN_DMG_NAME"
(cd "$STAGING" && shasum -a 256 "$FANGCUN_DMG_NAME" > "$FANGCUN_DMG_NAME.sha256")
mv "$FANGCUN_PENDING_DMG" "$DMG"
mv "$STAGING/$FANGCUN_DMG_NAME.sha256" "$DMG.sha256"
if [[ "$FANGCUN_DISTRIBUTION" == developer-id ]]; then
    echo "Created Developer ID signed and notarized image: $DMG"
else
    echo "Created development preview: $DMG"
    echo 'This image is not notarized; macOS may require Open Anyway. See docs/distribution.md.'
fi
