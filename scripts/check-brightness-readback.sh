#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
# Compile only this standalone mock program. Do not use SwiftPM, build the app,
# link the production DisplayBridge.c, open a real display, or launch a GUI.
FANGCUN_READBACK_TMP="$(mktemp -d "${TMPDIR:-/private/tmp}/FangCun-brightness-check.XXXXXX")"
trap 'rm -rf "$FANGCUN_READBACK_TMP"' EXIT
mkdir -p "$FANGCUN_READBACK_TMP/DisplayBridge"
cat > "$FANGCUN_READBACK_TMP/DisplayBridge/module.modulemap" <<EOF
module DisplayBridge {
  header "$FANGCUN_ROOT/Tests/HardwareMocks/BrightnessDisplayMock.h"
  export *
}
EOF
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 \
    -emit-library -emit-module -module-name FangCunCore \
    "$FANGCUN_ROOT"/Sources/FangCunCore/*.swift \
    -emit-module-path "$FANGCUN_READBACK_TMP/FangCunCore.swiftmodule" \
    -o "$FANGCUN_READBACK_TMP/libFangCunCore.dylib"
xcrun clang -std=c11 -target arm64-apple-macosx15.0 -Wall -Wextra -Werror \
    -c "$FANGCUN_ROOT/Tests/HardwareMocks/BrightnessDisplayMock.c" -o "$FANGCUN_READBACK_TMP/display-mock.o"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 \
    -I "$FANGCUN_READBACK_TMP" -I "$FANGCUN_READBACK_TMP/DisplayBridge" \
    -L "$FANGCUN_READBACK_TMP" -lFangCunCore -Xlinker -rpath -Xlinker "$FANGCUN_READBACK_TMP" \
    "$FANGCUN_ROOT/Sources/FangCun/Displays/DisplayMonitor.swift" \
    "$FANGCUN_ROOT/Sources/FangCun/Displays/HardwareBrightness.swift" \
    "$FANGCUN_ROOT/Sources/FangCun/Displays/BrightnessService.swift" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/BrightnessReadbackChecks.swift" \
    "$FANGCUN_READBACK_TMP/display-mock.o" -o "$FANGCUN_READBACK_TMP/readback-checks"
"$FANGCUN_READBACK_TMP/readback-checks"
