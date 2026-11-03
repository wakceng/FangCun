#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
FANGCUN_POPOVER_CHECK_DIR="$FANGCUN_ROOT/.build/app-checks/popover"
mkdir -p "$FANGCUN_POPOVER_CHECK_DIR"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 \
    -module-cache-path "$FANGCUN_POPOVER_CHECK_DIR/modules" \
    "$FANGCUN_ROOT/Sources/FangCun/UI/PopoverDismissalMonitor.swift" \
    "$FANGCUN_ROOT/Tests/AppChecks/PopoverDismissalChecks.swift" \
    -o "$FANGCUN_POPOVER_CHECK_DIR/checks"
"$FANGCUN_POPOVER_CHECK_DIR/checks"
