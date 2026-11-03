#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
source "$FANGCUN_ROOT/scripts/signing.sh"
CONFIGURATION="${CONFIGURATION:-release}"
if [[ "$CONFIGURATION" != release && "$CONFIGURATION" != debug ]]; then
    echo 'CONFIGURATION must be release or debug.' >&2
    exit 2
fi
fangcun_prepare_signing "$CONFIGURATION"
INSTALLED_APP=/Applications/FangCun.app
if [[ -d "$INSTALLED_APP" && "$SIGN_IDENTITY" == - ]]; then
    INSTALLED_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALLED_APP/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$INSTALLED_BUNDLE_ID" == app.fangcun.mac ]]; then
        INSTALLED_SIGNATURE="$(codesign -d --verbose=2 "$INSTALLED_APP" 2>&1 || true)"
        if [[ "$INSTALLED_SIGNATURE" == *Authority=* && "$INSTALLED_SIGNATURE" != *Signature=adhoc* ]]; then
            echo 'Installed FangCun uses a certificate identity. Set FANGCUN_SIGN_IDENTITY to that identity; refusing an ad-hoc signing downgrade.' >&2
            exit 1
        fi
    fi
fi
for FANGCUN_ICON_RESOURCE in FangCun.icns MenuBarIcon.pdf; do
    if [[ ! -f "$FANGCUN_ROOT/Resources/$FANGCUN_ICON_RESOURCE" ]]; then
        echo "Missing icon resource: Resources/$FANGCUN_ICON_RESOURCE" >&2
        exit 1
    fi
done
xcrun swift build "${FANGCUN_SWIFT_FLAGS[@]}" --configuration "$CONFIGURATION" --arch arm64 --product FangCun
xcrun swift build "${FANGCUN_SWIFT_FLAGS[@]}" --configuration "$CONFIGURATION" --arch arm64 --product FangCunFanHelper
BIN_DIR="$(xcrun swift build "${FANGCUN_SWIFT_FLAGS[@]}" --configuration "$CONFIGURATION" --arch arm64 --show-bin-path)"
# File Provider can asynchronously add FinderInfo to .app directories in
# iCloud Drive, invalidating codesign. Keep the real bundle outside cloud sync.
PROJECT_ID="$(printf '%s' "$FANGCUN_ROOT" | shasum -a 256 | cut -c 1-12)"
APP_TEMP_ROOT="${TMPDIR:-/private/tmp}"
APP_ROOT="$(mktemp -d "${APP_TEMP_ROOT%/}/.FangCun-build-$UID-$PROJECT_ID.XXXXXX")"
APP="$APP_ROOT/FangCun.app"
BUILD_COMPLETED=0
trap 'if [[ "$BUILD_COMPLETED" == 0 ]]; then rm -rf "$APP_ROOT"; fi' EXIT
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mkdir -p "$APP/Contents/Library/HelperTools"
COPYFILE_DISABLE=1 cp "$BIN_DIR/FangCun" "$APP/Contents/MacOS/FangCun"
COPYFILE_DISABLE=1 cp "$BIN_DIR/FangCunFanHelper" "$APP/Contents/Library/HelperTools/FangCunFanHelper"
COPYFILE_DISABLE=1 cp "$FANGCUN_ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
for FANGCUN_ICON_RESOURCE in FangCun.icns MenuBarIcon.pdf; do
    COPYFILE_DISABLE=1 cp "$FANGCUN_ROOT/Resources/$FANGCUN_ICON_RESOURCE" "$APP/Contents/Resources/$FANGCUN_ICON_RESOURCE"
done
for FANGCUN_LICENSE_RESOURCE in LICENSE THIRD_PARTY_NOTICES.md; do
    COPYFILE_DISABLE=1 cp "$FANGCUN_ROOT/$FANGCUN_LICENSE_RESOURCE" "$APP/Contents/Resources/$FANGCUN_LICENSE_RESOURCE"
done
/usr/libexec/PlistBuddy -c 'Set :CFBundleExecutable FangCun' "$APP/Contents/Info.plist"
codesign "${FANGCUN_CODESIGN_OPTIONS[@]}" --identifier app.fangcun.mac.fan-helper "$APP/Contents/Library/HelperTools/FangCunFanHelper"
FANGCUN_HELPER_HASH="$(codesign -d --verbose=4 "$APP/Contents/Library/HelperTools/FangCunFanHelper" 2>&1 | sed -n 's/^CDHash=//p')"
if [[ ! "$FANGCUN_HELPER_HASH" =~ ^[[:xdigit:]]{40}$ ]]; then
    echo 'Cannot verify the bundled fan helper code hash.' >&2
    exit 1
fi
/usr/libexec/PlistBuddy -c "Add :FangCunFanHelperCDHash string $FANGCUN_HELPER_HASH" "$APP/Contents/Info.plist"
codesign "${FANGCUN_CODESIGN_OPTIONS[@]}" "$APP"
codesign --verify --strict "$APP"
if [[ "$FANGCUN_DISTRIBUTION" == developer-id ]]; then
    fangcun_verify_distribution_app "$APP"
fi
mkdir -p "$FANGCUN_ROOT/build"
APP_PATH_FILE="$FANGCUN_ROOT/build/app-path.txt"
if [[ "${FANGCUN_BUILD_STAGE_ONLY:-0}" == 1 ]]; then
    APP_PATH_FILE="$FANGCUN_ROOT/build/staged-app-path.txt"
fi
APP_PATH_TEMP="$(mktemp "$FANGCUN_ROOT/build/.app-path.XXXXXX")"
printf '%s\n' "$APP" > "$APP_PATH_TEMP"
mv "$APP_PATH_TEMP" "$APP_PATH_FILE"
# Remove only our legacy alias; never delete a real application directory here.
if [[ -L "$FANGCUN_ROOT/build/FangCun.app" ]]; then
    rm "$FANGCUN_ROOT/build/FangCun.app"
fi
BUILD_COMPLETED=1
echo "Built $APP"
echo "Build path saved in $APP_PATH_FILE"
if [[ "${FANGCUN_BUILD_STAGE_ONLY:-0}" != 1 ]]; then
    echo 'Launch the latest build with: bash scripts/run-app.sh'
fi
