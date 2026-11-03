#!/bin/bash
set -euo pipefail
FANGCUN_PROJECT_ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$FANGCUN_PROJECT_ROOT"
if [[ "${1:-}" == --rebuild ]]; then
    shift
    exec /bin/bash "$FANGCUN_PROJECT_ROOT/scripts/dev.sh" "$@"
fi
FANGCUN_READY_APP=''
if [[ -f "$FANGCUN_PROJECT_ROOT/build/app-path.txt" ]]; then
    IFS= read -r FANGCUN_READY_APP < "$FANGCUN_PROJECT_ROOT/build/app-path.txt" || true
fi
if [[ -n "$FANGCUN_READY_APP" && -x "$FANGCUN_READY_APP/Contents/MacOS/FangCun" ]]; then
    /bin/bash "$FANGCUN_PROJECT_ROOT/scripts/run-app.sh" "$@"
    echo '方寸已启动。使用菜单栏图标；⌘W 关闭设置，⌘Q 退出。可以关闭此终端窗口。'
else
    exec /bin/bash "$FANGCUN_PROJECT_ROOT/scripts/dev.sh" "$@"
fi
