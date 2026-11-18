# Task 6 Report: Versioned FFI Distribution Host

## Implementation

- Added `LxHostDistributionV1`, imported-resource, receipt, sidecar, and byte-array ABI declarations in `core/crates/ffi/src/abi.rs`.
- Added `lx_host_create_v1` and `lx_host_reload_v1` in `core/crates/ffi/src/host.rs`.
- Distribution validation uses `build_snapshot_with_diagnostics`; selected base payload is published as `LxDictionaryInfo.dict_path`.
- Unknown or duplicate selected imported IDs, adapter diagnostics, and missing base payloads are rejected before engine mutation. Failed validation/reload leaves the existing host source and frame intact.
- Explicit English and emoji sidecars (roles 2 and 3) are validated for singleton role, UTF-8 absolute existing path, and selected through the engine's existing `Base::with_english_path` / `Base::with_emoji_path` consumers during atomic snapshot reload.
- Legacy `lx_host_create` remains compatible and reports the base dictionary file path.
- Regenerated `core/crates/ffi/include/lingxi_track_a.h` with cbindgen.

## Swift handoff

Swift should construct `LxHostDistributionV1` with borrowed UTF-8 buffers alive for the duration of `lx_host_create_v1`/`lx_host_reload_v1`. `distribution_root` is an absolute root; imported records identify selected `.lx` payloads and carry receipt metadata. Copy `LxDictionaryInfo.dict_path` before the next call on the handle. The versioned entry points are additive; legacy `LxHostConfig` v1-v5 layouts remain frozen.

## Tests and commands

- `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -p ffi --test versioned`: passed, 6 tests.
- `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -p ffi --test layout`: passed, 18 tests.
- `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -p ffi --test host`: passed, 36 tests.
- `cd core && ../apple/Scripts/cargo-guarded.sh cargo test -p ffi`: passed; all unit/integration/doc tests passed.
- `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h`: passed (existing non-public-item warnings only).
- `clang -fsyntax-only core/crates/ffi/tests/headers.c`: passed.
- `git diff --cached --check`: passed.

- `rustfmt --edition 2021 --check core/crates/ffi/tests/versioned.rs`: passed.
- `git diff --check`: passed.

The repository-wide/scoped Cargo formatter check still includes pre-existing protected unstaged formatting hunks; the Task 6-owned integration test is formatter-clean. Header generation changed only the new `LxStatus::Unsupported` declaration and the Task 6 `dict_path` documentation.

## Protected hunks

`git add` was followed by `git apply --cached --reverse .superpowers/sdd/2026-11-18-dictionary-architecture/task-6-protected-ffi.patch`. The cached diff excludes the three protected formatting hunks (two in `host.rs`, one in `lib.rs`); those hunks remain unstaged in the working tree. No reset, stash, restore, or destructive command was used.

Review follow-up added regression coverage for no-base/unknown selection atomic failure, corrupt optional extension diagnostics, valid explicit English sidecar selection, and duplicate sidecar rejection.
