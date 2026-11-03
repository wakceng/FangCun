#!/bin/bash
set -euo pipefail
FANGCUN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FANGCUN_DESTINATION=/Applications/FangCun.app
if [[ ! -f "$FANGCUN_ROOT/build/app-path.txt" ]]; then
    echo 'Run bash scripts/build-app.sh before installing.' >&2
    exit 1
fi
IFS= read -r FANGCUN_SOURCE < "$FANGCUN_ROOT/build/app-path.txt"
if [[ "$FANGCUN_SOURCE" != /* || ! -d "$FANGCUN_SOURCE" ]]; then
    echo 'The saved build path is unavailable. Rebuild FangCun first.' >&2
    exit 1
fi
FANGCUN_SOURCE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_SOURCE/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$FANGCUN_SOURCE_ID" != app.fangcun.mac || ! -x "$FANGCUN_SOURCE/Contents/MacOS/FangCun" ]]; then
    echo 'Refusing to install a bundle that is not FangCun.' >&2
    exit 1
fi
codesign --verify --strict "$FANGCUN_SOURCE"
if [[ -e "$FANGCUN_DESTINATION" || -L "$FANGCUN_DESTINATION" ]]; then
    if [[ -L "$FANGCUN_DESTINATION" || ! -d "$FANGCUN_DESTINATION" ]]; then
        echo 'Refusing to replace an unexpected file or alias at /Applications/FangCun.app.' >&2
        exit 1
    fi
    FANGCUN_INSTALLED_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_DESTINATION/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$FANGCUN_INSTALLED_ID" != app.fangcun.mac ]]; then
        echo 'Refusing to replace an unrelated application at /Applications/FangCun.app.' >&2
        exit 1
    fi
    FANGCUN_OLD_SIGNATURE="$(codesign -d --verbose=2 "$FANGCUN_DESTINATION" 2>&1 || true)"
    FANGCUN_NEW_SIGNATURE="$(codesign -d --verbose=2 "$FANGCUN_SOURCE" 2>&1 || true)"
    if [[ "$FANGCUN_OLD_SIGNATURE" == *Authority=* && "$FANGCUN_OLD_SIGNATURE" != *Signature=adhoc* && "$FANGCUN_NEW_SIGNATURE" == *Signature=adhoc* ]]; then
        echo 'Installed FangCun uses a certificate identity; refusing an ad-hoc signing downgrade. Rebuild with FANGCUN_SIGN_IDENTITY.' >&2
        exit 1
    fi
    if pgrep -f '^/Applications/FangCun[.]app/Contents/MacOS/FangCun([[:space:]]|$)' >/dev/null; then
        echo 'Quit the installed FangCun before updating it. This installer does not stop applications.' >&2
        exit 1
    fi
fi

FANGCUN_STAGE="$(mktemp -d /Applications/.FangCun-install.XXXXXX)"
FANGCUN_BACKUP=""
FANGCUN_NEW_INSTALLED=0
FANGCUN_INSTALL_COMPLETED=0
cleanup() {
    FANGCUN_EXIT_STATUS=$?
    if [[ "$FANGCUN_INSTALL_COMPLETED" == 0 ]]; then
        if [[ "$FANGCUN_NEW_INSTALLED" == 1 ]]; then rm -rf "$FANGCUN_DESTINATION"; fi
        if [[ -n "$FANGCUN_BACKUP" && -d "$FANGCUN_BACKUP/FangCun.app" && ! -e "$FANGCUN_DESTINATION" ]]; then
            mv "$FANGCUN_BACKUP/FangCun.app" "$FANGCUN_DESTINATION"
        fi
    fi
    rm -rf "$FANGCUN_STAGE"
    exit "$FANGCUN_EXIT_STATUS"
}
trap cleanup EXIT
ditto "$FANGCUN_SOURCE" "$FANGCUN_STAGE/FangCun.app"
codesign --verify --strict "$FANGCUN_STAGE/FangCun.app"
if [[ -d "$FANGCUN_DESTINATION" ]]; then
    FANGCUN_BACKUP_ROOT="$HOME/Library/Application Support/FangCun/Backups.noindex"
    mkdir -p "$FANGCUN_BACKUP_ROOT"
    FANGCUN_BACKUP="$(mktemp -d "$FANGCUN_BACKUP_ROOT/$(date +%Y%m%d-%H%M%S).XXXXXX")"
    mv "$FANGCUN_DESTINATION" "$FANGCUN_BACKUP/FangCun.app"
fi
mv "$FANGCUN_STAGE/FangCun.app" "$FANGCUN_DESTINATION"
FANGCUN_NEW_INSTALLED=1
codesign --verify --strict "$FANGCUN_DESTINATION"
FANGCUN_INSTALL_COMPLETED=1
echo "Installed $FANGCUN_DESTINATION"
if [[ -n "$FANGCUN_BACKUP" ]]; then echo "Previous version retained at $FANGCUN_BACKUP/FangCun.app"; fi
echo 'Launch with: bash scripts/run-app.sh'
