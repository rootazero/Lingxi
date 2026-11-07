#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
REPO_ROOT=$(cd "$IOS_ROOT/../.." && pwd)
RESOURCE_ROOT="$IOS_ROOT/LingxiKeyboard/Dictionaries"
DEFAULT_SOURCE="$REPO_ROOT/core/data/out"

fail() {
    printf 'prepare-ios-resources.sh: error: %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'USAGE'
Usage:
  prepare-ios-resources.sh [--full-dictionaries /absolute/path/to/out]
  prepare-ios-resources.sh --dictionary /absolute/path/to/test-or-seed.lx

The default stages the shared complete dictionary (base.lx + domain.lx + NOTICE files)
from core/data/out. --dictionary is an explicit lightweight/test fallback and is never
accepted by the production bundle gate as a complete dictionary.
USAGE
}

MODE=full
SOURCE_ROOT="$DEFAULT_SOURCE"
LEGACY_DICTIONARY=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --full-dictionaries)
            [[ $# -eq 2 ]] || fail "--full-dictionaries requires a directory"
            MODE=full
            SOURCE_ROOT=$2
            shift 2
            ;;
        --dictionary)
            [[ $# -eq 2 ]] || fail "--dictionary requires an absolute .lx path"
            MODE=light
            LEGACY_DICTIONARY=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            fail "unknown argument: $1 (use --help)"
            ;;
    esac
done

mkdir -p "$RESOURCE_ROOT"
rm -f "$RESOURCE_ROOT"/base.lx "$RESOURCE_ROOT"/domain.lx \
      "$RESOURCE_ROOT"/NOTICE-base.txt "$RESOURCE_ROOT"/NOTICE-domain.txt \
      "$RESOURCE_ROOT"/lingxi_dictionary.lx "$RESOURCE_ROOT"/dictionary-manifest.json

if [[ "$MODE" == full ]]; then
    [[ "$SOURCE_ROOT" == /* ]] || fail "dictionary source directory must be absolute: $SOURCE_ROOT"
    [[ -d "$SOURCE_ROOT" ]] || fail "dictionary source directory is unavailable: $SOURCE_ROOT"
    for name in base.lx domain.lx NOTICE-base.txt NOTICE-domain.txt; do
        path="$SOURCE_ROOT/$name"
        [[ -f "$path" ]] || fail "complete dictionary input is missing: $path"
        [[ -s "$path" ]] || fail "complete dictionary input is empty: $path"
        cp "$path" "$RESOURCE_ROOT/$name"
    done
    python3 - "$SOURCE_ROOT" "$RESOURCE_ROOT" <<'PY'
import hashlib
import json
import pathlib
import sys

source, destination = map(pathlib.Path, sys.argv[1:])
names = ["base.lx", "domain.lx", "NOTICE-base.txt", "NOTICE-domain.txt"]
files = {}
for name in names:
    data = (destination / name).read_bytes()
    files[name] = {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
manifest = {
    "schema": 1,
    "complete": True,
    "source": "core/data/out" if source.name == "out" else "provided-full-dictionaries",
    "files": files,
}
(destination / "dictionary-manifest.json").write_text(
    json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY
    printf 'staged complete iOS keyboard dictionary: %s\n' "$RESOURCE_ROOT"
else
    [[ "$LEGACY_DICTIONARY" == /* ]] || fail "dictionary path must be absolute: $LEGACY_DICTIONARY"
    [[ "$LEGACY_DICTIONARY" == *.lx ]] || fail "dictionary must have a .lx suffix: $LEGACY_DICTIONARY"
    [[ -f "$LEGACY_DICTIONARY" ]] || fail "dictionary is unavailable or not a regular file: $LEGACY_DICTIONARY"
    cp "$LEGACY_DICTIONARY" "$RESOURCE_ROOT/lingxi_dictionary.lx"
    python3 - "$LEGACY_DICTIONARY" "$RESOURCE_ROOT" <<'PY'
import hashlib
import json
import pathlib
import sys

source, destination = map(pathlib.Path, sys.argv[1:])
data = source.read_bytes()
manifest = {
    "schema": 1,
    "complete": False,
    "source": source.name,
    "files": {"lingxi_dictionary.lx": {"bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}},
}
(destination / "dictionary-manifest.json").write_text(
    json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY
    printf 'staged lightweight/test iOS keyboard dictionary: %s\n' "$RESOURCE_ROOT/lingxi_dictionary.lx"
fi
