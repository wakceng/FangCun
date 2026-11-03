#!/bin/bash
set -euo pipefail
FANGCUN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FANGCUN_MOCK_ROOT="$(mktemp -d "${TMPDIR:-/private/tmp}/FangCun-distribution-check.XXXXXX")"
trap 'rm -rf "$FANGCUN_MOCK_ROOT"' EXIT
mkdir "$FANGCUN_MOCK_ROOT/bin"

# These replacements never invoke Security, codesign, a compiler, or a service.
cat > "$FANGCUN_MOCK_ROOT/bin/security" <<'SH'
#!/bin/bash
if [[ "${MOCK_NO_IDENTITY:-0}" == 1 ]]; then
    echo '0 valid identities found'
else
    echo '  1) AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA "Developer ID Application: Example (ABCDEFGHIJ)"'
    echo '  2) BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB "Apple Development: Example (ABCDEFGHIJ)"'
    echo '     2 valid identities found'
fi
SH
cat > "$FANGCUN_MOCK_ROOT/bin/codesign" <<'SH'
#!/bin/bash
if [[ "$1" == --verify ]]; then
    [[ "${MOCK_BAD_ANCHOR:-0}" != 1 ]]
    exit $?
fi
if [[ "$*" == *--entitlements* ]]; then
    if [[ "${MOCK_DEBUG_ENTITLEMENT:-0}" == 1 ]]; then
        echo '<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>'
    fi
    exit 0
fi
if [[ "${MOCK_WRONG_CERTIFICATE:-0}" == 1 ]]; then
    echo 'Authority=Apple Development: Example (ABCDEFGHIJ)' >&2
else
    echo 'Authority=Developer ID Application: Example (ABCDEFGHIJ)' >&2
fi
if [[ "${MOCK_NO_TEAM:-0}" != 1 ]]; then
    if [[ "${MOCK_DIFFERENT_HELPER_TEAM:-0}" == 1 && "$*" == *HelperTools* ]]; then
        echo 'TeamIdentifier=ZZZZZZZZZZ' >&2
    else
        echo 'TeamIdentifier=ABCDEFGHIJ' >&2
    fi
fi
[[ "${MOCK_NO_TIMESTAMP:-0}" == 1 ]] || echo 'Timestamp=example secure timestamp' >&2
[[ "${MOCK_NO_RUNTIME:-0}" == 1 ]] || echo 'CodeDirectory flags=0x10000(runtime)' >&2
SH
cat > "$FANGCUN_MOCK_ROOT/bin/xcrun" <<'SH'
#!/bin/bash
echo "$*" >> "$FANGCUN_NOTARY_CHECK_LOG"
if [[ "$1" == notarytool && "$2" == submit ]]; then
    if [[ "${MOCK_BAD_NOTARY_JSON:-0}" == 1 ]]; then
        echo 'unreadable response'
    elif [[ "${MOCK_NOTARY_REJECT:-0}" == 1 ]]; then
        echo '{"id":"00000000-0000-0000-0000-000000000001","status":"Invalid"}'
    else
        echo '{"id":"00000000-0000-0000-0000-000000000001","status":"Accepted"}'
    fi
    [[ "${MOCK_SUBMIT_FAILURE:-0}" != 1 ]]
    exit $?
fi
if [[ "$1" == stapler && "$2" == staple ]]; then
    [[ "${MOCK_STAPLE_FAILURE:-0}" != 1 ]]
    exit $?
fi
exit 0
SH
cat > "$FANGCUN_MOCK_ROOT/bin/spctl" <<'SH'
#!/bin/bash
echo "spctl $*" >> "$FANGCUN_NOTARY_CHECK_LOG"
[[ "${MOCK_ASSESSMENT_FAILURE:-0}" != 1 ]]
SH
chmod +x "$FANGCUN_MOCK_ROOT/bin/"*
export PATH="$FANGCUN_MOCK_ROOT/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export FANGCUN_SIGNING_CHECK_SOURCE="$FANGCUN_ROOT/scripts/signing.sh"
export FANGCUN_NOTARY_CHECK_SCRIPT="$FANGCUN_ROOT/scripts/notarize.sh"
export FANGCUN_NOTARY_CHECK_ARTIFACT="$FANGCUN_MOCK_ROOT/FangCun.dmg"
export FANGCUN_NOTARY_CHECK_LOG="$FANGCUN_MOCK_ROOT/notary-commands"
touch "$FANGCUN_NOTARY_CHECK_ARTIFACT"
FANGCUN_CHECK_COUNT=0
fangcun_expect() {
    local FANGCUN_EXPECTED="$1"
    local FANGCUN_LABEL="$2"
    local FANGCUN_SCRIPT="$3"
    local FANGCUN_STATUS=0
    : > "$FANGCUN_NOTARY_CHECK_LOG"
    /bin/bash -c 'set -euo pipefail; source "$FANGCUN_SIGNING_CHECK_SOURCE"; eval "$1"' check "$FANGCUN_SCRIPT" \
        > "$FANGCUN_MOCK_ROOT/output" 2>&1 || FANGCUN_STATUS=$?
    if [[ ( "$FANGCUN_EXPECTED" == pass && "$FANGCUN_STATUS" != 0 ) ||
          ( "$FANGCUN_EXPECTED" == fail && "$FANGCUN_STATUS" == 0 ) ]]; then
        echo "Distribution check failed: $FANGCUN_LABEL" >&2
        cat "$FANGCUN_MOCK_ROOT/output" >&2
        exit 1
    fi
    FANGCUN_CHECK_COUNT=$((FANGCUN_CHECK_COUNT + 1))
}

fangcun_expect pass 'local default remains ad-hoc' 'unset FANGCUN_DISTRIBUTION FANGCUN_SIGN_IDENTITY; fangcun_prepare_signing debug; [[ "$SIGN_IDENTITY" == - && "${#FANGCUN_CODESIGN_OPTIONS[@]}" == 3 ]]'
fangcun_expect fail 'reject unknown mode' 'FANGCUN_DISTRIBUTION=other; fangcun_prepare_signing release'
fangcun_expect fail 'reject ad-hoc distribution' 'FANGCUN_DISTRIBUTION=developer-id; FANGCUN_SIGN_IDENTITY=-; fangcun_prepare_signing release'
fangcun_expect fail 'reject debug distribution' 'FANGCUN_DISTRIBUTION=developer-id; FANGCUN_SIGN_IDENTITY="Developer ID Application: Example (ABCDEFGHIJ)"; fangcun_prepare_signing debug'
fangcun_expect fail 'reject Apple Development identity' 'FANGCUN_DISTRIBUTION=developer-id; FANGCUN_SIGN_IDENTITY="Apple Development: Example (ABCDEFGHIJ)"; fangcun_prepare_signing release'
fangcun_expect fail 'reject unavailable certificate' 'export MOCK_NO_IDENTITY=1; FANGCUN_DISTRIBUTION=developer-id; FANGCUN_SIGN_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA; fangcun_prepare_signing release'
fangcun_expect pass 'accept exact Developer ID name and runtime options' 'FANGCUN_DISTRIBUTION=developer-id; FANGCUN_SIGN_IDENTITY="Developer ID Application: Example (ABCDEFGHIJ)"; fangcun_prepare_signing release; [[ " ${FANGCUN_CODESIGN_OPTIONS[*]} " == *" --options runtime --timestamp "* ]]'
fangcun_expect pass 'accept matching identity hash' 'FANGCUN_DISTRIBUTION=developer-id; FANGCUN_SIGN_IDENTITY=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; fangcun_prepare_signing release'
fangcun_expect pass 'accept valid app and helper' 'fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject invalid Apple anchor' 'export MOCK_BAD_ANCHOR=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject wrong certificate type' 'export MOCK_WRONG_CERTIFICATE=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject missing Team ID' 'export MOCK_NO_TEAM=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject missing timestamp' 'export MOCK_NO_TIMESTAMP=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject missing runtime' 'export MOCK_NO_RUNTIME=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject get-task-allow' 'export MOCK_DEBUG_ENTITLEMENT=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect fail 'reject mismatched helper team' 'export MOCK_DIFFERENT_HELPER_TEAM=1; fangcun_verify_distribution_app /example/FangCun.app'
fangcun_expect pass 'DMG does not require a Mach-O runtime flag' 'export MOCK_NO_RUNTIME=1; fangcun_verify_developer_id_signature /example/FangCun.dmg 0'
fangcun_expect pass 'Accepted response is stapled and assessed' 'FANGCUN_NOTARY_PROFILE=example /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"; grep -q "stapler staple" "$FANGCUN_NOTARY_CHECK_LOG"; grep -q "stapler validate" "$FANGCUN_NOTARY_CHECK_LOG"; grep -q "spctl --assess" "$FANGCUN_NOTARY_CHECK_LOG"'
fangcun_expect fail 'missing profile rejected before upload' 'unset FANGCUN_NOTARY_PROFILE; /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"'
fangcun_expect fail 'Invalid response cannot be stapled' 'export MOCK_NOTARY_REJECT=1; FANGCUN_NOTARY_PROFILE=example /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"'
if grep -q 'stapler staple' "$FANGCUN_NOTARY_CHECK_LOG"; then echo 'An invalid submission was stapled.' >&2; exit 1; fi
fangcun_expect fail 'unreadable response cannot be stapled' 'export MOCK_BAD_NOTARY_JSON=1; FANGCUN_NOTARY_PROFILE=example /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"'
if grep -q 'stapler staple' "$FANGCUN_NOTARY_CHECK_LOG"; then echo 'An unreadable submission was stapled.' >&2; exit 1; fi
fangcun_expect fail 'submission command failure overrides Accepted text' 'export MOCK_SUBMIT_FAILURE=1; FANGCUN_NOTARY_PROFILE=example /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"'
if grep -q 'stapler staple' "$FANGCUN_NOTARY_CHECK_LOG"; then echo 'A failed submission was stapled.' >&2; exit 1; fi
fangcun_expect fail 'stapling failure blocks success' 'export MOCK_STAPLE_FAILURE=1; FANGCUN_NOTARY_PROFILE=example /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"'
fangcun_expect fail 'Gatekeeper assessment failure blocks success' 'export MOCK_ASSESSMENT_FAILURE=1; FANGCUN_NOTARY_PROFILE=example /bin/bash "$FANGCUN_NOTARY_CHECK_SCRIPT" "$FANGCUN_NOTARY_CHECK_ARTIFACT"'
echo "Distribution signing checks passed ($FANGCUN_CHECK_COUNT scenarios); no real build, signing, keychain operation or network request."
