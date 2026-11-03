#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
# Build the pure core only; this does not start the GUI or any event listener.
xcrun swift build "${FANGCUN_SWIFT_FLAGS[@]}" --configuration debug --arch arm64 --product FangCunChecks
FANGCUN_MEDIA_BIN="$(xcrun swift build "${FANGCUN_SWIFT_FLAGS[@]}" --configuration debug --arch arm64 --show-bin-path)"
FANGCUN_MEDIA_OUT="$FANGCUN_ROOT/.build/hardware-mocks/media-key-checks"
mkdir -p "$(dirname "$FANGCUN_MEDIA_OUT")"
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 \
    -I "$FANGCUN_MEDIA_BIN/Modules" \
    "$FANGCUN_ROOT/Sources/FangCun/Displays/DisplayMonitor.swift" \
    "$FANGCUN_ROOT/Sources/FangCun/Displays/BrightnessKeyMonitor.swift" \
    "$FANGCUN_ROOT/Tests/HardwareMocks/MediaKeySafetyChecks.swift" \
    "$FANGCUN_MEDIA_BIN"/FangCunCore.build/*.swift.o \
    -o "$FANGCUN_MEDIA_OUT"
"$FANGCUN_MEDIA_OUT"
