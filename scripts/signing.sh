#!/bin/bash
# Shared by the explicit build/package/notarization entry points. Sourcing this
# file does not build, sign, upload, request credentials, or change the keychain.

fangcun_prepare_signing() {
    local FANGCUN_CONFIGURATION="$1"
    FANGCUN_DISTRIBUTION="${FANGCUN_DISTRIBUTION:-local}"
    SIGN_IDENTITY="${FANGCUN_SIGN_IDENTITY:--}"
    FANGCUN_CODESIGN_OPTIONS=(--force --sign "$SIGN_IDENTITY")
    case "$FANGCUN_DISTRIBUTION" in
        local) return 0 ;;
        developer-id) ;;
        *) echo 'FANGCUN_DISTRIBUTION must be local or developer-id.' >&2; return 1 ;;
    esac
    if [[ "$FANGCUN_CONFIGURATION" != release || "$SIGN_IDENTITY" == - ]]; then
        echo 'Developer ID distribution requires CONFIGURATION=release and FANGCUN_SIGN_IDENTITY.' >&2
        return 1
    fi
    # Accept an exact certificate name or its SHA-1 identity hash, never select
    # the first certificate or silently fall back to an ad-hoc signature.
    if ! security find-identity -v -p codesigning | /usr/bin/python3 -c '
import re, sys
requested = sys.argv[1]
for line in sys.stdin:
    match = re.match(r"\s*\d+\)\s+([0-9A-Fa-f]{40})\s+\"([^\"]+)\"", line)
    if match and match[2].startswith("Developer ID Application: ") and (
        requested == match[2] or requested.lower() == match[1].lower()
    ):
        sys.exit(0)
print("No matching valid Developer ID Application signing identity. Install your own certificate and private key first.", file=sys.stderr)
sys.exit(1)
' "$SIGN_IDENTITY"; then
        return 1
    fi
    FANGCUN_CODESIGN_OPTIONS+=(--options runtime --timestamp)
}

fangcun_verify_developer_id_signature() {
    local FANGCUN_SIGNED_PATH="$1"
    local FANGCUN_REQUIRE_RUNTIME="${2:-1}"
    local FANGCUN_SIGNATURE FANGCUN_ENTITLEMENTS
    # Validate the certificate chain against Apple's anchor, as well as the
    # on-disk signature. A certificate's display name alone is not sufficient.
    codesign --verify --strict -R 'anchor apple generic' "$FANGCUN_SIGNED_PATH" || return 1
    FANGCUN_SIGNATURE="$(codesign -d --verbose=4 "$FANGCUN_SIGNED_PATH" 2>&1)" || return 1
    if ! printf '%s\n' "$FANGCUN_SIGNATURE" | /usr/bin/grep -Eq '^Authority=Developer ID Application: '; then
        echo "Not a Developer ID Application signature: $FANGCUN_SIGNED_PATH" >&2
        return 1
    fi
    if ! printf '%s\n' "$FANGCUN_SIGNATURE" | /usr/bin/grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' ||
       ! printf '%s\n' "$FANGCUN_SIGNATURE" | /usr/bin/grep -Eq '^Timestamp=.'; then
        echo "Missing Team ID or secure timestamp: $FANGCUN_SIGNED_PATH" >&2
        return 1
    fi
    if [[ "$FANGCUN_REQUIRE_RUNTIME" == 1 ]]; then
        if ! printf '%s\n' "$FANGCUN_SIGNATURE" | /usr/bin/grep -Eq 'flags=0x[0-9a-fA-F]+\([^)]*runtime'; then
            echo "Hardened Runtime is not enabled: $FANGCUN_SIGNED_PATH" >&2
            return 1
        fi
        FANGCUN_ENTITLEMENTS="$(codesign -d --entitlements :- "$FANGCUN_SIGNED_PATH" 2>/dev/null)" || return 1
        if ! printf '%s' "$FANGCUN_ENTITLEMENTS" | /usr/bin/python3 -c '
import plistlib, sys
data = sys.stdin.buffer.read()
if not data.strip():
    sys.exit(0)
try:
    entitlements = plistlib.loads(data)
    if not isinstance(entitlements, dict):
        raise ValueError("entitlements must be a dictionary")
    if bool(entitlements.get("com.apple.security.get-task-allow", False)):
        raise ValueError("get-task-allow must not be enabled for distribution")
except Exception as error:
    print("Invalid distribution entitlements: " + str(error), file=sys.stderr)
    sys.exit(1)
'; then
            return 1
        fi
    fi
}

fangcun_verify_distribution_app() {
    local FANGCUN_SIGNED_APP="$1"
    local FANGCUN_SIGNED_HELPER="$FANGCUN_SIGNED_APP/Contents/Library/HelperTools/FangCunFanHelper"
    local FANGCUN_APP_TEAM FANGCUN_HELPER_TEAM
    fangcun_verify_developer_id_signature "$FANGCUN_SIGNED_APP" || return 1
    fangcun_verify_developer_id_signature "$FANGCUN_SIGNED_HELPER" || return 1
    codesign --verify --deep --strict "$FANGCUN_SIGNED_APP" || return 1
    FANGCUN_APP_TEAM="$(codesign -d --verbose=4 "$FANGCUN_SIGNED_APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    FANGCUN_HELPER_TEAM="$(codesign -d --verbose=4 "$FANGCUN_SIGNED_HELPER" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    if [[ -z "$FANGCUN_APP_TEAM" || "$FANGCUN_APP_TEAM" != "$FANGCUN_HELPER_TEAM" ]]; then
        echo 'The application and fan helper must use the same Developer ID team.' >&2
        return 1
    fi
}
