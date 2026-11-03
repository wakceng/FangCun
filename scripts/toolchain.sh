#!/bin/bash
# Sourced by the local build scripts. Respect an explicit developer directory.
set -euo pipefail
FANGCUN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -z "${DEVELOPER_DIR:-}" && -x /Library/Developer/CommandLineTools/usr/bin/swift ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
export CLANG_MODULE_CACHE_PATH="$FANGCUN_ROOT/.build/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$FANGCUN_ROOT/.build/swift-module-cache"
cd "$FANGCUN_ROOT"
FANGCUN_SWIFT_FLAGS=(--disable-sandbox --cache-path "$FANGCUN_ROOT/.build/cache" --config-path "$FANGCUN_ROOT/.build/config" --security-path "$FANGCUN_ROOT/.build/security")
