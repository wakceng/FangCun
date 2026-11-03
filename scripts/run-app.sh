#!/bin/bash
set -euo pipefail
FANGCUN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [[ ! -f "$FANGCUN_ROOT/build/app-path.txt" ]]; then
    echo 'FangCun has not been built. Run: bash scripts/dev.sh' >&2
    exit 1
fi
IFS= read -r FANGCUN_APP < "$FANGCUN_ROOT/build/app-path.txt"
if [[ "$FANGCUN_APP" != /* || ! -d "$FANGCUN_APP" ]]; then
    echo 'The saved build path is unavailable. Run: bash scripts/dev.sh' >&2
    exit 1
fi
FANGCUN_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$FANGCUN_APP/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$FANGCUN_BUNDLE_ID" != app.fangcun.mac ]]; then
    echo "Refusing to launch an unrelated application at: $FANGCUN_APP" >&2
    exit 1
fi
codesign --verify --strict "$FANGCUN_APP"
for FANGCUN_ARGUMENT in "$@"; do
    case "$FANGCUN_ARGUMENT" in
        --diagnose|--diagnostics|--stop-existing-only|--check-ui-lifecycle)
            exec "$FANGCUN_APP/Contents/MacOS/FangCun" "$@"
            ;;
        --preview|--smoke-test|--render-preview)
            exec open -n "$FANGCUN_APP" --args "$@"
            ;;
    esac
done
exec open "$FANGCUN_APP" --args "$@"
