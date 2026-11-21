#!/usr/bin/env bash
# Generate a lawful live-ABI fixture from tracked, original sample assets.
set -euo pipefail
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
REPOSITORY_ROOT=$(cd "$IOS_ROOT/../.." && pwd)
CARGO_WRAPPER="$SCRIPT_DIR/cargo-guarded.sh"
CARGO_GUARD="$SCRIPT_DIR/cargo-memory-guard.sh"
OUTPUT="$IOS_ROOT/.build/ffi-fixtures"

[[ -x "$CARGO_WRAPPER" && -x "$CARGO_GUARD" ]] || {
    printf 'prepare-ios-ffi-tests.sh: restore the project Cargo wrapper/guard first\n' >&2
    exit 1
}
mkdir -p "$OUTPUT"
run_builder() {
    "$CARGO_WRAPPER" cargo run --locked --offline \
        --manifest-path "$REPOSITORY_ROOT/Cargo.toml" \
        --target-dir "$REPOSITORY_ROOT/core/target" \
        --package lx-build -- "$@"
}
run_builder import-tsv --input "$REPOSITORY_ROOT/core/assets/sample/sample.tsv" --out "$OUTPUT/vocab.tsv"
# Only sample text is used as corpus; no user/learned/private dictionaries are read.
run_builder count --vocab "$OUTPUT/vocab.tsv" --corpus "$REPOSITORY_ROOT/core/assets/sample/sample.tsv" \
    --out "$OUTPUT/counts" --min-bigram 1
run_builder pack --vocab "$OUTPUT/vocab.tsv" --counts "$OUTPUT/counts" --out "$OUTPUT/sample.lx" \
    --name ios-ffi-test --license 'MIT OR Apache-2.0' --min-bigram 1
# Distinct entries outside the base fixture let smoke tests prove each extension is loaded.
for entry in $'尊\tzun\t9000' $'赃\tzang\t9000'; do
    read -r word syllable weight <<< "$entry"
    printf '%s\t%s\t%s\n' "$word" "$syllable" "$weight" > "$OUTPUT/$syllable.tsv"
    run_builder import-tsv --input "$OUTPUT/$syllable.tsv" --out "$OUTPUT/$syllable-vocab.tsv"
    run_builder count --vocab "$OUTPUT/$syllable-vocab.tsv" --corpus "$OUTPUT/$syllable.tsv" \
        --out "$OUTPUT/$syllable-counts" --min-bigram 1
    run_builder pack --vocab "$OUTPUT/$syllable-vocab.tsv" --counts "$OUTPUT/$syllable-counts" \
        --out "$OUTPUT/$syllable.lx" --name "ios-ffi-$syllable" --license 'MIT OR Apache-2.0' --min-bigram 1
done
printf 'Generated FFI test dictionary: %s\n' "$OUTPUT/sample.lx"
