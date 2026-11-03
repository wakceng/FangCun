#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
xcrun swift "$FANGCUN_ROOT/Design/GenerateIcons.swift" "$FANGCUN_ROOT"
iconutil -c icns "$FANGCUN_ROOT/build/icons/FangCun.iconset" -o "$FANGCUN_ROOT/Resources/FangCun.icns"
echo "Icons generated in $FANGCUN_ROOT/Resources"
