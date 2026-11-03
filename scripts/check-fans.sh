#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
FANGCUN_FAN_CHECK_DIR="$FANGCUN_ROOT/.build/hardware-mocks"
mkdir -p "$FANGCUN_FAN_CHECK_DIR"
xcrun clang -Wall -Wextra -Werror -I "$FANGCUN_ROOT/Sources/SMCBridge/include" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/bridge-checks.c" -framework IOKit -framework CoreFoundation \
    -o "$FANGCUN_FAN_CHECK_DIR/bridge-checks"
"$FANGCUN_FAN_CHECK_DIR/bridge-checks"
xcrun clang -Wall -Wextra -Werror -I "$FANGCUN_ROOT/Sources/SMCBridge/include" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/watchdog-checks.c" -framework IOKit -framework CoreFoundation -framework Security \
    -o "$FANGCUN_FAN_CHECK_DIR/watchdog-checks"
"$FANGCUN_FAN_CHECK_DIR/watchdog-checks"
xcrun clang -Wall -Wextra -Werror -I "$FANGCUN_ROOT/Sources/FanSessionBridge/include" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/session-checks.c" -framework CoreFoundation -framework Security \
    -o "$FANGCUN_FAN_CHECK_DIR/session-checks"
"$FANGCUN_FAN_CHECK_DIR/session-checks"
