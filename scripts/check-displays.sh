#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
# Only the mocked registry executable is compiled; no app build or device I/O.
FANGCUN_DISPLAY_CHECK_DIR="$FANGCUN_ROOT/.build/hardware-mocks"
mkdir -p "$FANGCUN_DISPLAY_CHECK_DIR"
xcrun clang -std=c11 -Wall -Wextra -Werror -I "$FANGCUN_ROOT/Sources/DisplayBridge/include" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/display-routing-checks.c" \
    -framework CoreFoundation -framework CoreGraphics -framework IOKit \
    -o "$FANGCUN_DISPLAY_CHECK_DIR/display-routing-checks"
"$FANGCUN_DISPLAY_CHECK_DIR/display-routing-checks"
