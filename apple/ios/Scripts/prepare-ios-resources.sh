#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
case "${1:-}" in
    '') [[ $# -eq 0 ]] || { echo 'unexpected argument' >&2; exit 1; }
        exec python3 -I "$SCRIPT_DIR/ios_dictionary_resources.py" ;;
    -h|--help) printf '%s\n' 'Usage: prepare-ios-resources.sh' 'Removes obsolete generated bundle assets. Dictionaries use independent runtime distribution.' ;;
    --full-dictionaries|--dictionary) echo 'Dictionary bundling flags are obsolete; use independent dictionary distribution.' >&2; exit 1 ;;
    *) echo "Unknown argument: $1 (use --help)" >&2; exit 1 ;;
esac
