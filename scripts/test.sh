#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/toolchain.sh"
xcrun swift test "${FANGCUN_SWIFT_FLAGS[@]}" --arch arm64
