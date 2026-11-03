#!/bin/bash
set -euo pipefail
FANGCUN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$FANGCUN_ROOT/scripts/signing.sh"

if [[ $# -ne 1 || -z "${FANGCUN_NOTARY_PROFILE:-}" ]]; then
    echo 'Usage: FANGCUN_NOTARY_PROFILE=<existing-keychain-profile> bash scripts/notarize.sh <FangCun.app|FangCun.dmg>' >&2
    echo 'This command uploads the specified artifact to Apple. It does not create or store credentials.' >&2
    exit 2
fi
FANGCUN_ARTIFACT="$1"
if [[ "$FANGCUN_ARTIFACT" != /* || -L "$FANGCUN_ARTIFACT" ]]; then
    echo 'Use an absolute, non-symlink artifact path.' >&2
    exit 1
fi
case "$FANGCUN_ARTIFACT" in
    *.app)
        if [[ ! -d "$FANGCUN_ARTIFACT" || "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_ARTIFACT/Contents/Info.plist")" != app.fangcun.mac ]]; then
            echo 'The application is not a FangCun bundle.' >&2
            exit 1
        fi
        fangcun_verify_distribution_app "$FANGCUN_ARTIFACT"
        ;;
    *.dmg)
        [[ -f "$FANGCUN_ARTIFACT" ]] || { echo 'The disk image is missing.' >&2; exit 1; }
        fangcun_verify_developer_id_signature "$FANGCUN_ARTIFACT" 0
        ;;
    *) echo 'Only a signed FangCun app or disk image can be notarized by this script.' >&2; exit 2 ;;
esac

FANGCUN_NOTARY_WORK="$(mktemp -d "${TMPDIR:-/private/tmp}/FangCun-notary.XXXXXX")"
trap 'rm -rf "$FANGCUN_NOTARY_WORK"' EXIT
FANGCUN_UPLOAD="$FANGCUN_ARTIFACT"
if [[ "$FANGCUN_ARTIFACT" == *.app ]]; then
    FANGCUN_UPLOAD="$FANGCUN_NOTARY_WORK/FangCun.zip"
    /usr/bin/ditto -c -k --keepParent "$FANGCUN_ARTIFACT" "$FANGCUN_UPLOAD"
fi
mkdir -p "$FANGCUN_ROOT/build/notarization"
FANGCUN_NOTARY_RESULT="$(mktemp "$FANGCUN_ROOT/build/notarization/submission.XXXXXX")"
echo "Submitting $(basename "$FANGCUN_ARTIFACT") to Apple; waiting for notarization."
FANGCUN_NOTARY_EXIT=0
xcrun notarytool submit "$FANGCUN_UPLOAD" --keychain-profile "$FANGCUN_NOTARY_PROFILE" \
    --wait --output-format json > "$FANGCUN_NOTARY_RESULT" || FANGCUN_NOTARY_EXIT=$?
FANGCUN_NOTARY_STATUS="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status", "unknown"))' "$FANGCUN_NOTARY_RESULT")" || {
    echo "Cannot read Apple's response; no ticket was stapled. See $FANGCUN_NOTARY_RESULT" >&2
    exit 1
}
if [[ "$FANGCUN_NOTARY_EXIT" != 0 || "$FANGCUN_NOTARY_STATUS" != Accepted ]]; then
    FANGCUN_SUBMISSION_ID="$(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$FANGCUN_NOTARY_RESULT")"
    if [[ "$FANGCUN_SUBMISSION_ID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        xcrun notarytool log "$FANGCUN_SUBMISSION_ID" --keychain-profile "$FANGCUN_NOTARY_PROFILE" \
            "$FANGCUN_NOTARY_RESULT.log.json" || true
    fi
    echo "Notarization was not accepted ($FANGCUN_NOTARY_STATUS). No ticket was stapled; see $FANGCUN_NOTARY_RESULT" >&2
    exit 1
fi
xcrun stapler staple "$FANGCUN_ARTIFACT"
xcrun stapler validate "$FANGCUN_ARTIFACT"
if [[ "$FANGCUN_ARTIFACT" == *.app ]]; then
    fangcun_verify_distribution_app "$FANGCUN_ARTIFACT"
    spctl --assess --type execute --verbose=2 "$FANGCUN_ARTIFACT"
else
    fangcun_verify_developer_id_signature "$FANGCUN_ARTIFACT" 0
    spctl --assess --type open --context context:primary-signature --verbose=2 "$FANGCUN_ARTIFACT"
fi
echo "Notarization accepted; ticket stapled and validated: $FANGCUN_ARTIFACT"
