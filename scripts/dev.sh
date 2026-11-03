#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"

# Serialize double-clicks so two builds cannot interrupt each other's handover.
mkdir -p "$FANGCUN_ROOT/build"
FANGCUN_DEV_LOCK="$FANGCUN_ROOT/build/.dev-launch.lock"
if ! mkdir "$FANGCUN_DEV_LOCK" 2>/dev/null; then
    echo 'A FangCun development launch is already in progress.' >&2
    exit 1
fi
trap 'rmdir "$FANGCUN_DEV_LOCK" 2>/dev/null || true' EXIT

FANGCUN_PREVIOUS_APP=''
if [[ -f "$FANGCUN_ROOT/build/app-path.txt" ]]; then
    IFS= read -r FANGCUN_PREVIOUS_APP < "$FANGCUN_ROOT/build/app-path.txt" || true
fi
export CONFIGURATION="${CONFIGURATION:-debug}"
FANGCUN_BUILD_STAGE_ONLY=1 bash "$FANGCUN_ROOT/scripts/build-app.sh"
IFS= read -r FANGCUN_STAGED_APP < "$FANGCUN_ROOT/build/staged-app-path.txt"
if [[ "$FANGCUN_STAGED_APP" != /* || ! -x "$FANGCUN_STAGED_APP/Contents/MacOS/FangCun" ]]; then
    echo 'The new FangCun build is unavailable.' >&2
    exit 1
fi
FANGCUN_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_STAGED_APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$FANGCUN_BUNDLE_ID" != app.fangcun.mac ]]; then
    echo "Refusing to launch an unrelated application at: $FANGCUN_STAGED_APP" >&2
    exit 1
fi
codesign --verify --strict "$FANGCUN_STAGED_APP"

FANGCUN_DEBUG_ROOT="$HOME/Library/Application Support/FangCun/Debug.noindex"
FANGCUN_APP="$FANGCUN_DEBUG_ROOT/FangCun.app"
if [[ -L "$FANGCUN_DEBUG_ROOT" || ( -e "$FANGCUN_DEBUG_ROOT" && ! -d "$FANGCUN_DEBUG_ROOT" ) ||
      -L "$FANGCUN_APP" || ( -e "$FANGCUN_APP" && ! -d "$FANGCUN_APP" ) ]]; then
    echo 'Refusing to replace a symlink or unexpected item at the FangCun debug path.' >&2
    exit 1
fi
if [[ -d "$FANGCUN_APP" ]]; then
    FANGCUN_OLD_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_APP/Contents/Info.plist" 2>/dev/null || true)"
    if [[ "$FANGCUN_OLD_ID" != app.fangcun.mac ]]; then
        echo "Refusing to replace an unrelated application at: $FANGCUN_APP" >&2
        exit 1
    fi
    FANGCUN_OLD_SIGNATURE="$(codesign -d --verbose=2 "$FANGCUN_APP" 2>&1 || true)"
    FANGCUN_NEW_SIGNATURE="$(codesign -d --verbose=2 "$FANGCUN_STAGED_APP" 2>&1 || true)"
    if [[ "$FANGCUN_OLD_SIGNATURE" == *Authority=* && "$FANGCUN_NEW_SIGNATURE" == *Signature=adhoc* ]]; then
        echo 'The debug app uses a certificate identity. Set the same FANGCUN_SIGN_IDENTITY; refusing an ad-hoc signing downgrade.' >&2
        exit 1
    fi
fi

# The helper asks only same-user FangCun instances to quit, waits up to three
# seconds, and emits one fully qualified bundle path per terminated instance.
# A failure leaves the old app running and prevents a second app from opening.
FANGCUN_STOPPED_APPS="$FANGCUN_ROOT/build/stopped-apps.txt"
if ! "$FANGCUN_STAGED_APP/Contents/MacOS/FangCun" --stop-existing-only > "$FANGCUN_STOPPED_APPS"; then
    echo 'An existing FangCun could not quit. Quit it normally, then start again.' >&2
    exit 1
fi

# Publish on the destination filesystem so the directory replacement is atomic.
# Keep the prior bundle intact until both the copy and its signature are valid.
mkdir -p "$FANGCUN_DEBUG_ROOT"
FANGCUN_PUBLISH_ROOT="$(mktemp -d "$FANGCUN_DEBUG_ROOT/.publish.XXXXXX")"
FANGCUN_PENDING_APP="$FANGCUN_PUBLISH_ROOT/FangCun.app"
COPYFILE_DISABLE=1 /usr/bin/ditto --norsrc --noextattr "$FANGCUN_STAGED_APP" "$FANGCUN_PENDING_APP"
codesign --verify --strict "$FANGCUN_PENDING_APP"
/usr/bin/python3 - "$FANGCUN_PENDING_APP" "$FANGCUN_APP" <<'PY'
import ctypes
import os
import plistlib
import shutil
import subprocess
import sys

pending, destination = sys.argv[1:]

def validate_bundle(path):
    if os.path.islink(path) or not os.path.isdir(path):
        raise RuntimeError("Refusing to replace a symlink or non-directory: " + path)
    with open(os.path.join(path, "Contents", "Info.plist"), "rb") as stream:
        if plistlib.load(stream).get("CFBundleIdentifier") != "app.fangcun.mac":
            raise RuntimeError("Refusing to replace an unrelated application: " + path)

validate_bundle(pending)
replacing = os.path.lexists(destination)
if replacing:
    validate_bundle(destination)

libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
rename = libc.renamex_np
rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
rename.restype = ctypes.c_int

def publish(flags):
    if rename(os.fsencode(pending), os.fsencode(destination), flags) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), destination)

# sys/stdio.h: RENAME_SWAP=2; RENAME_EXCL=4 avoids replacing a new arrival.
publish(2 if replacing else 4)
try:
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", destination], check=True)
except BaseException:
    if replacing:
        publish(2)
    else:
        os.rename(destination, pending)
    raise
if replacing:
    # The old, already stopped same-bundle app now occupies our staging path.
    validate_bundle(pending)
    shutil.rmtree(pending)
PY
rmdir "$FANGCUN_PUBLISH_ROOT"
FANGCUN_APP_PATH_TEMP="$(mktemp "$FANGCUN_ROOT/build/.app-path.XXXXXX")"
printf '%s\n' "$FANGCUN_APP" > "$FANGCUN_APP_PATH_TEMP"
mv "$FANGCUN_APP_PATH_TEMP" "$FANGCUN_ROOT/build/app-path.txt"

FANGCUN_LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
fangcun_unregister_old_app() {
    local FANGCUN_OLD_APP="$1"
    [[ -n "$FANGCUN_OLD_APP" ]] || return 0
    if [[ "$FANGCUN_OLD_APP" != /* || "$FANGCUN_OLD_APP" != */FangCun.app ]]; then
        echo 'The quit helper returned an invalid application path.' >&2
        exit 1
    fi
    [[ "$FANGCUN_OLD_APP" != "$FANGCUN_APP" ]] || return 0
    if [[ -e "$FANGCUN_OLD_APP/Contents/Info.plist" ]]; then
        FANGCUN_OLD_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_OLD_APP/Contents/Info.plist" 2>/dev/null || true)"
        if [[ "$FANGCUN_OLD_ID" != app.fangcun.mac ]]; then
            echo "Refusing to unregister an unrelated application at: $FANGCUN_OLD_APP" >&2
            exit 1
        fi
    fi
    if ! "$FANGCUN_LSREGISTER" -u "$FANGCUN_OLD_APP"; then
        echo "The old FangCun search record could not be retired immediately: $FANGCUN_OLD_APP" >&2
    fi
}
while IFS= read -r FANGCUN_OLD_APP; do
    fangcun_unregister_old_app "$FANGCUN_OLD_APP"
done < "$FANGCUN_STOPPED_APPS"
# A manually quit previous build has no process for the helper to report.
# Retire its registration too; its bundle remains available on disk.
fangcun_unregister_old_app "$FANGCUN_PREVIOUS_APP"
# The helper executed from the build bundle; retire that temporary registration.
# Its generated directory is retained rather than deleting a possibly used path.
fangcun_unregister_old_app "$FANGCUN_STAGED_APP"

if [[ $# -eq 0 ]]; then
    set -- --show-panel
fi
bash "$FANGCUN_ROOT/scripts/run-app.sh" "$@"
