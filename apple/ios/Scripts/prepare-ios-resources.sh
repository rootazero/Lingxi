#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../../.." && pwd)

fail() {
    printf 'prepare-ios-resources.sh: error: %s\n' "$1" >&2
    exit 1
}

usage() {
    printf '%s\n' \
        'Usage:' \
        '  prepare-ios-resources.sh [--full-dictionaries /absolute/path/to/out]' \
        '  prepare-ios-resources.sh --dictionary /absolute/path/to/test-or-seed.lx' \
        '' \
        'Stages the shared production resources, CEFR data, and licenses by default.' \
        '--dictionary stages only a lightweight/test dictionary, not a complete production package.'
}

case "${1:-}" in
    '') [[ $# -eq 0 ]] || fail "unexpected empty argument"
        exec python3 -I "$SCRIPT_DIR/ios_dictionary_resources.py" full "$REPO_ROOT/core/data/out" ;;
    --full-dictionaries) [[ $# -eq 2 ]] || fail "--full-dictionaries requires a directory"
        exec python3 -I "$SCRIPT_DIR/ios_dictionary_resources.py" full "$2" ;;
    --dictionary) [[ $# -eq 2 ]] || fail "--dictionary requires an absolute .lx path"
        exec python3 -I "$SCRIPT_DIR/ios_dictionary_resources.py" light "$2" ;;
    -h|--help) usage ;;
    *) fail "unknown argument: $1 (use --help)" ;;
esac
