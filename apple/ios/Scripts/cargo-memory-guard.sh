#!/bin/bash
# Compatibility entry; standalone calls must acquire both locks as well.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
(($#)) || set -- true
exec bash "$SCRIPT_DIR/../../Scripts/cargo-guarded.sh" "$@"
