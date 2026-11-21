# Task 6 Report: Versioned FFI Distribution Host

- Approved Task 6 baseline: `bcabda99253165304a9f64ead444dce8b7788831`
- Round 4 baseline: `2844218e0b3f3a219431163a04abc257f8c3a8c6`
- Final Task 6 SHA: `e943572811f8d90ebd8aedf14683f1fc96bf437f`

## Implemented contract

- Additive version-1 distribution ABI; existing `LxHostConfig` v1-v5 layouts and legacy create/reload file-path semantics are unchanged. `lx_host_dictionary_info.dict_path` is the selected base payload file, not the distribution root.
- The adapter builds an import-only snapshot from selected imported records with matching receipts. The FFI requires exactly one selected base: no base or multiple selected imported bases fail. Unknown or duplicate selected IDs and adapter diagnostics are rejected before host mutation. If an active official release is selected, its manifest must be nonempty and pass existing validation; the host does not fall back to imports for missing official bytes. Any supplied nonempty manifest is still parsed even without an active ID. `previous_release_id` never activates a release.
- The versioned APIs adopt multiple `.lx` extensions and take explicit, absolute sidecar paths. Roles 2 (English) and 3 (Emoji) are supported, at most one per role; duplicate roles, platform-owned levels/auxiliary roles, and invalid selected sidecars are rejected. A successful versioned reload replaces the sidecar selection, including removal when omitted; a failed reload retains the previous source, published frame and engine. Legacy create remains tolerant of malformed sidecars and its file-path contract is unchanged.

## Swift handoff

Use `LxHostDistributionV1` and the generated `LxHostByteArrayV1`, `LxHostImportedResourceV1`, `LxHostVerificationReceiptV1` and `LxHostSidecarV1` definitions in `core/crates/ffi/include/lingxi_track_a.h`:

```c
LxStatus lx_host_create_v1(const struct LxHostConfig *config,
                          const struct LxHostDistributionV1 *distribution,
                          struct lx_host **out_host);
LxStatus lx_host_reload_v1(struct lx_host *host,
                          const struct LxHostDistributionV1 *distribution);
```

Set `size` to the C struct size and `version` to 1; zero padding. Keep all borrowed buffers and arrays, including the nested receipt buffers, alive through each call. Pass an absolute distribution root and payload paths, relative receipt paths, and explicit selected imported IDs. For import-only or migrated legacy installations, pass `manifest_bytes = {NULL, 0, 0}`, an empty `active_release_id`, no official receipts, and exactly one selected imported base (plus any enabled extensions) with a receipt per imported record. Platform code owns resource verification, installation, rollback, and platform-only sidecars. Copy the borrowed `dict_path` before the next call on the handle. Task 6 does not connect Swift callers.

## Verification

- RED: `apple/Scripts/cargo-guarded.sh cargo test -p ffi -p dict --test versioned --test distribution_catalog --no-fail-fast` failed as expected. Both import-only FFI success cases returned `InvalidArgument` instead of `Ok`; two adapter cases failed on the absent manifest. The same cases pass after the fix.
- GREEN: `apple/Scripts/cargo-guarded.sh cargo test -p ffi -p dict -p engine -p learning --no-fail-fast` passed: 1,535 passed, 0 failed, 10 ignored. This includes 11 versioned FFI, 14 distribution adapter, and 18 layout tests. The new FFI coverage verifies `dict_path` and candidates on create and reload, and verifies atomic rejection of an active release with no manifest. Adapter tests verify that a previous ID alone does not select an official release and that the imported-base uniqueness check still runs with no manifest.
- `apple/Scripts/cargo-guarded.sh cargo clippy -p dict -p ffi --lib --test distribution_catalog --test versioned --test layout -- -D warnings` passed. No workspace-wide lint claim; earlier broad Clippy flagged the pre-existing `single_element_loop` in `core/crates/ffi/tests/host.rs`.
- `rustfmt --edition 2024 --check core/crates/dict/src/distribution.rs core/crates/dict/tests/distribution_catalog.rs core/crates/ffi/tests/versioned.rs` passed. Whole-file `host.rs` still reports pre-existing formatting differences outside the round-4 hunk; left unchanged.
- `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output <temporary-header>` produced byte-identical output to the checked-in header. `clang -std=c11 -fsyntax-only core/crates/ffi/tests/headers.c` and `git diff --check` passed. Round 4 has no generated header or ABI changes.

## Protected hunks

Only the round-4 hunk of `core/crates/ffi/src/host.rs` was staged via `git apply --cached`; the commit contains four code/test files. The two protected `core/crates/ffi/src/host.rs` hunks and one `core/crates/ffi/src/lib.rs` hunk are still unstaged and match the saved patch after removing index and hunk offset metadata. The untracked plan/spec and `main` were left untouched. This report update is unstaged and records the final code commit.
