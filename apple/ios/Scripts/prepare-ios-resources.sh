#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
# Avoid the reserved Resources folder name in a flat iOS bundle.
RESOURCE_ROOT="$IOS_ROOT/LingxiKeyboard/Dictionaries"

fail() {
    printf 'prepare-ios-resources.sh: error: %s\n' "$1" >&2
    exit 1
}

if [[ $# -ne 1 ]]; then
    fail "usage: $0 /absolute/path/to/dictionary.lx"
fi

DICTIONARY_PATH=$1
[[ "$DICTIONARY_PATH" == /* ]] || fail "dictionary path must be absolute: $DICTIONARY_PATH"
[[ "$DICTIONARY_PATH" == *.lx ]] || fail "dictionary must have a .lx suffix: $DICTIONARY_PATH"
[[ -f "$DICTIONARY_PATH" ]] || fail "dictionary is unavailable or not a regular file: $DICTIONARY_PATH"

mkdir -p "$RESOURCE_ROOT"
DESTINATION="$RESOURCE_ROOT/lingxi_dictionary.lx"
cp "$DICTIONARY_PATH" "$DESTINATION"
printf 'staged iOS keyboard dictionary: %s\n' "$DESTINATION"
