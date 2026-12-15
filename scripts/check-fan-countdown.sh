#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
FANGCUN_COUNTDOWN_TMP="$(mktemp -d "${TMPDIR:-/private/tmp}/FangCun-countdown-check.XXXXXX")"
trap 'rm -rf "$FANGCUN_COUNTDOWN_TMP"' EXIT
mkdir -p "$FANGCUN_COUNTDOWN_TMP/FanSessionBridge"
cat > "$FANGCUN_COUNTDOWN_TMP/FanSessionBridge/module.modulemap" <<EOF
module FanSessionBridge {
  header "$FANGCUN_ROOT/Sources/FanSessionBridge/include/FanSessionBridge.h"
  export *
}
EOF
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 \
    -emit-library -emit-module -module-name FangCunCore "$FANGCUN_ROOT"/Sources/FangCunCore/*.swift \
    -emit-module-path "$FANGCUN_COUNTDOWN_TMP/FangCunCore.swiftmodule" \
    -o "$FANGCUN_COUNTDOWN_TMP/libFangCunCore.dylib"
xcrun clang -std=c11 -target arm64-apple-macosx15.0 -I "$FANGCUN_ROOT/Sources/FanSessionBridge/include" \
    -c "$FANGCUN_ROOT/Sources/FanSessionBridge/FanSessionBridge.c" -o "$FANGCUN_COUNTDOWN_TMP/session.o"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 \
    -I "$FANGCUN_COUNTDOWN_TMP" -I "$FANGCUN_ROOT/Sources/FanSessionBridge/include" \
    -L "$FANGCUN_COUNTDOWN_TMP" -lFangCunCore -Xlinker -rpath -Xlinker "$FANGCUN_COUNTDOWN_TMP" \
    "$FANGCUN_ROOT/Sources/FangCun/Fans/FanControlService.swift" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/FanCountdownChecks.swift" \
    "$FANGCUN_COUNTDOWN_TMP/session.o" -framework Security -framework CoreFoundation \
    -o "$FANGCUN_COUNTDOWN_TMP/countdown-checks"
"$FANGCUN_COUNTDOWN_TMP/countdown-checks"
