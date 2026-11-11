#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
IOS_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
REPOSITORY_ROOT=$(cd "$IOS_ROOT/../.." && pwd)
CARGO_MANIFEST="$REPOSITORY_ROOT/Cargo.toml"
RUST_TARGET_DIR="$REPOSITORY_ROOT/core/target"
CARGO_WRAPPER="$SCRIPT_DIR/cargo-guarded.sh"
CARGO_GUARD="$SCRIPT_DIR/cargo-memory-guard.sh"

fail() {
    printf 'build-rust-ios.sh: error: %s\n' "$1" >&2
    exit 1
}

if [[ ! -f "$CARGO_MANIFEST" ]]; then
    fail "Rust workspace manifest is unavailable: $CARGO_MANIFEST"
fi

# Explicit build-owned receipt route: builds all three targets in a fresh ignored directory.
# Usage: build-rust-ios.sh --current-receipt /absolute/worktree/path/new-receipt.json
if [[ ${1:-} == --current-receipt ]]; then
    [[ $# -eq 2 ]] || fail "--current-receipt requires a new worktree receipt path"
    exec python3 -I "$SCRIPT_DIR/ios_current_provenance.py" build "$2"
fi

if [[ $# -gt 1 ]]; then
    fail "usage: $0 [absolute-or-relative-dictionary.lx]"
fi

if [[ $# -eq 1 ]]; then
    DICTIONARY_PATH=$1
    [[ "$DICTIONARY_PATH" == *.lx ]] || fail "dictionary must have a .lx suffix: $DICTIONARY_PATH"
    [[ -f "$DICTIONARY_PATH" ]] || fail "dictionary is unavailable or not a regular file: $DICTIONARY_PATH"
fi

require_rust_target() {
    local target=$1
    if ! rustup target list --installed | grep -Fqx "$target"; then
        fail "Rust target $target is unavailable; install it with: rustup target add $target"
    fi
}

build_target() {
    local target=$1
    # Same shared lock order as macOS: cargo.lock -> cargo-build.lock,
    # then the actual memory guard before each Cargo command.
    "$CARGO_WRAPPER" cargo build \
        --manifest-path "$CARGO_MANIFEST" \
        --package ffi \
        --release --locked --offline \
        --target-dir "$RUST_TARGET_DIR" \
        --target "$target"
}

require_rust_target aarch64-apple-ios
require_rust_target aarch64-apple-ios-sim

[[ -x "$CARGO_GUARD" ]] || fail "Required Cargo memory guard is unavailable: $CARGO_GUARD; restore the project guard tooling before building (no unguarded fallback)"
[[ -x "$CARGO_WRAPPER" ]] || fail "Required Cargo lock wrapper is unavailable: $CARGO_WRAPPER; restore the project wrapper for /tmp/lingxi-cargo.lock before building (no unguarded fallback)"

build_target aarch64-apple-ios
build_target aarch64-apple-ios-sim

DEVICE_ARCHIVE="$RUST_TARGET_DIR/aarch64-apple-ios/release/libffi.a"
SIMULATOR_ARCHIVE="$RUST_TARGET_DIR/aarch64-apple-ios-sim/release/libffi.a"
[[ -f "$DEVICE_ARCHIVE" ]] || fail "Rust did not produce the device archive: $DEVICE_ARCHIVE"
[[ -f "$SIMULATOR_ARCHIVE" ]] || fail "Rust did not produce the simulator archive: $SIMULATOR_ARCHIVE"

export LINGXI_IOS_FFI_ARCHIVE="$DEVICE_ARCHIVE"
export LINGXI_IOS_FFI_ARCHIVE_SIMULATOR="$SIMULATOR_ARCHIVE"
printf 'export LINGXI_IOS_FFI_ARCHIVE=%q\n' "$LINGXI_IOS_FFI_ARCHIVE"
printf 'export LINGXI_IOS_FFI_ARCHIVE_SIMULATOR=%q\n' "$LINGXI_IOS_FFI_ARCHIVE_SIMULATOR"
