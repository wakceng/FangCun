#!/bin/bash
set -euo pipefail
FANGCUN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"

# Use the existing validated entry and normal quit path. The check must not run
# beside the user's regular instance; it never registers keys or writes hardware.
bash "$FANGCUN_ROOT/scripts/run-app.sh" --stop-existing-only
bash "$FANGCUN_ROOT/scripts/run-app.sh" --check-ui-lifecycle
