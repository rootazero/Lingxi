#!/bin/bash
# Compatibility entry; policy and locks live in the shared Apple gate.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
exec bash "$SCRIPT_DIR/../../Scripts/cargo-guarded.sh" "$@"
