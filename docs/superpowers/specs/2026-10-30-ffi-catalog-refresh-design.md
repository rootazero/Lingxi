# Lingxi FFI catalog refresh design

## Intent

Connect the already implemented `LexiconCatalog → LexiconSnapshot → Base → Engine` adoption path to a live `LxHost`. A host created through the existing legacy APIs must be able to refresh its base and enabled domain dictionaries from an independent catalog root, publish the resulting frame, and expose the active dictionary source through the existing dictionary-info output.

The refresh is additive. Existing creation APIs remain file-based and continue to interpret `LxHostConfig.dict_path` as one base dictionary file.

## Goals

- Add `Engine::reload_catalog(root: &Path) -> Result<Frame, engine::Error>` as a thin wrapper around `LexiconCatalog::new`, `snapshot`, and the existing atomic `reload_snapshot`.
- Add `lx_host_reload_catalog(host: *mut LxHost, catalog_root: LxBytes) -> LxStatus`.
- Validate the new FFI path at the boundary as absolute UTF-8 bytes without NUL and never pass an unvalidated path inward.
- On changed content, reload enabled catalog base/domain data, clear all stale host candidate and projection state, update host preedit/frame state, advance host generation once, and publish one new frame.
- Keep unchanged catalog content a no-op for Engine revision, host generation, frame publication, candidate state, and active source path.
- Keep catalog open, snapshot materialization, and Base construction failures atomic: the old Engine, generation, preedit, candidate cache, AI state, navigation state, published frame, and active source path remain usable and unchanged.
- Keep `LxDictionaryInfo` layout unchanged. Its existing borrowed `dict_path` output reports the active source path: the legacy base file in legacy mode, or the catalog root after a successful changed catalog refresh.
- Regenerate the public C header so the new symbol and its documentation are visible to C/Swift callers.

## Non-goals and anti-goals

- Do not add `lx_host_create_with_catalog` in this change.
- Do not add a catalog-root field to `LxHostConfig`, version 6, or any new required creation layout.
- Do not reinterpret legacy `dict_path` as a directory.
- Do not change `.lx` format, learning-file format, L2/L3 semantics, candidate ordering, AI identity rules, English/Emoji ownership, or existing frame structure.
- Do not add threads, async runtimes, Rayon, networking, clocks, or background synchronization.
- Do not replace the existing explicit `Engine::reload_snapshot` API.

## Constraints and current boundaries

- `LxHostConfig` v1–v5 sizes, offsets, version checks, and default decoding remain frozen.
- Legacy `lx_host_create` and `lx_host_create_with_domain` continue to construct `Base` from a required base file and optional domain file paths.
- `Engine::reload_snapshot` already builds `Base` before mutating Engine state, treats equal snapshot content as a no-op, preserves host-owned English/Emoji indexes, and clears Engine composition, lattice, last commit, correction registrations, and AI commit associations on changed adoption.
- `LxHostInner::invalidate_candidates()` already clears L2 state, candidate snapshots, slice storage, AI candidate revision, display order, mixed view, navigation authorization, and trusted targets. The refresh path must reuse it.
- The FFI host owns the active source path as a stable `CString` used by `lx_host_dictionary_info`; this internal field may be renamed to express its new active-source meaning without changing the C ABI.
- `LxBytes` input remains borrowed for the duration of the call. The host copies a validated catalog root into owned state only after successful adoption.
- Existing FFI status vocabulary is retained: invalid path bytes map to `INVALID_ARGUMENT` or `INVALID_UTF8`; actual catalog/base/payload I/O failures map to `NOT_FOUND`; missing or empty catalog roots that materialize an invalid no-base snapshot, malformed catalogs, invalid snapshots, dictionary failures, and other load failures map to `INTERNAL`. `LexiconCatalog::new` intentionally treats a nonexistent root as an empty snapshot, so that case follows the invalid-snapshot mapping.

## Approaches considered

### A. Additive refresh using Engine as the catalog owner — selected

Add `lx_host_reload_catalog(host, catalog_root)`. The host validates the independent root and calls `Engine::reload_catalog`. Before the call it records the existing public Engine composition revision from `l2_registration_stamp().composition_revision`; after success it compares the revision to distinguish changed adoption from the wrapper's unchanged-content no-op.

For a changed adoption, the host clears candidate/projection state, replaces cached preedit/truncated values from the returned frame, resets window/highlight/precise-view state, advances host generation once, and publishes the returned frame. It then replaces the owned active source path with the catalog root. For unchanged content it returns `OK` without invalidating or publishing and leaves the source path unchanged. Any Engine error returns before host mutation.

This keeps catalog scanning and snapshot ownership inside `dict`/`engine`, uses the existing atomic adoption boundary, and avoids a second host-side catalog state machine.

### B. Host-held catalog snapshot

The FFI crate would depend directly on `dict`, open `LexiconCatalog`, retain an `Arc<LexiconSnapshot>` in `LxHostInner`, compare `same_content`, and call `Engine::reload_snapshot` directly. This gives the host an explicit changed flag but duplicates catalog ownership and error mapping in FFI, and would make the new convenience wrapper unused by the production caller.

### C. Richer Engine result or new dictionary-info ABI

Change the reload result to carry `{ frame, changed }`, or add a separate source-path output API. This makes change detection explicit but enlarges the Rust/API surface or the C ABI for a problem the existing Engine revision already resolves. It is outside the narrow additive scope.

Approach A is selected because it preserves the frozen creation ABI, keeps catalog responsibilities in the existing layers, and adds only the requested runtime refresh entry point plus its generated declaration.

## Detailed design

### Engine wrapper

Add this method to `Engine`:

```rust
pub fn reload_catalog(&mut self, root: &Path) -> Result<Frame, Error>
```

It constructs `LexiconCatalog::new(root)`, obtains its immutable snapshot, and delegates to `reload_snapshot(root, &snapshot)`. The direct Rust API accepts the `&Path` contract already used by `LexiconCatalog`; it does not add the FFI-only absolute UTF-8 requirement. Add a typed `Catalog(#[from] dict::CatalogError)` variant to `engine::Error`, plus a small public `Error::is_io(&self) -> bool` classifier returning true for `Error::Io(_)` and catalog I/O errors. This lets FFI preserve the existing `NOT_FOUND` mapping without adding a direct production `ffi -> dict` dependency. The explicit snapshot method remains unchanged.

The wrapper inherits the existing atomic behavior: catalog construction and `Base::open_snapshot` complete before Engine mutation; equal snapshot content returns the current frame; changed content preserves English/Emoji and performs the existing Engine invalidation.

### FFI boundary and status mapping

Add an `unsafe extern "C"` function with the existing guarded-entry style:

```rust
pub unsafe extern "C" fn lx_host_reload_catalog(
    host: *mut LxHost,
    catalog_root: LxBytes,
) -> LxStatus
```

At entry, terminate prior slice and AI borrows using the same helpers as other host calls. Validate `host`, then decode `catalog_root` with the absolute-path rules already used for required paths: non-empty input must have a non-null pointer, valid UTF-8, no NUL, and an absolute path. An empty root is invalid because this API requires an independent catalog root.

Use `ffi_guard` so a panic returns `INTERNAL`. Preserve the existing host convention that failed mutating calls do not publish a new frame or partially update host-visible state.

### Host lifecycle

The implementation stages all fallible catalog and Engine work first:

1. Capture the Engine composition revision.
2. Call `inner.engine.reload_catalog(&catalog_root)`.
3. Map the typed Engine error to `LxStatus` and return immediately on failure.
4. Compare the revision after the call.
5. If unchanged, return `OK` without invalidating, changing generation, publishing, or changing the active source path.
6. If changed, call `inner.invalidate_candidates()`, copy the returned frame's preedit and truncated state, clear window/highlight/precise-view state, advance `inner.generation` once, publish the returned frame through the existing `FrameStore`, and replace the owned active source path with the validated catalog root.

The returned frame from a changed Engine adoption has no stale commit. Refresh therefore does not replay `last_commit`; the Engine has already cleared it as part of `reload_base`. The host publication uses the normal `publish_frame` path, preserving session identity and the existing page-size contract.

The owned source path stores the caller’s validated absolute spelling exactly as supplied. The refresh does not canonicalize, resolve symlinks, or normalize `..` components; those operations would change dictionary-info behavior and add filesystem work outside the boundary contract.

After the Engine call, the host-side steps are required to be infallible under the existing host invariants: candidate invalidation, bounded frame preparation, generation update, and FrameStore publication use already validated configuration and bounded engine output. The implementation must arrange the changed path so it cannot return an error after Engine adoption; it must not introduce a second transactional layer or a rollback attempt across Engine and host state. Catalog construction, snapshot materialization, and Base construction remain the fallible staged boundary.

The C output field remains named `dict_path` for ABI compatibility, while its documentation states that it reports the current active source path. Legacy hosts continue to report the original base file path until a successful catalog refresh occurs.

### Header and documentation

Run the repository cbindgen flow after the Rust ABI declaration is complete. The generated header must contain exactly the additive `lx_host_reload_catalog` declaration and its path-borrowing/lifetime documentation. No existing struct declaration or function signature may change.

## Verification

Add focused coverage for:

- Engine wrapper success, catalog error propagation, and unchanged-content no-op.
- New C symbol declaration and unchanged v1–v5 `LxHostConfig`/existing output layouts.
- Null host, empty root, null non-empty bytes, invalid UTF-8, embedded NUL, relative root, and valid absolute root.
- Missing/invalid catalog and invalid snapshot failure atomicity: old frame, generation, preedit, candidate snapshot, source path, AI candidate revision, display order, mixed view, navigation/trusted targets, slice store, and promotion state remain usable.
- Successful changed refresh loading enabled base/domain resources and immediately changing candidates.
- Same-content refresh preserving Engine revision, host generation, frame publication, cached candidates, and source path.
- Domain disable/re-enable and English/Emoji preservation across refresh.
- Successful refresh invalidating L2/AI/navigation/projection state and slice pointers.
- Dictionary info reporting the legacy file path before refresh and catalog root after changed refresh.

Run focused FFI and Engine tests first, then `cargo fmt --all --check`, workspace Clippy with `-D warnings`, workspace tests, cbindgen/header diff inspection, and `git diff --check` from the repository's required working directories.

## Builder decisions left to implementation

- Use the existing `l2_registration_stamp().composition_revision` as the changed/no-op observation because it is already public and is advanced by `Engine::reload_base`.
- Preserve the caller’s validated absolute path spelling in dictionary info; do not canonicalize, resolve symlinks, or normalize path components.
- Treat the direct Rust `Engine::reload_catalog(&Path)` API as a platform-native Rust path API; absolute UTF-8 and non-NUL validation belongs to the C FFI boundary.
- Make all post-adoption host steps infallible under existing bounds and invariants; do not add rollback or a second transaction spanning Engine and host state.
- Rename the private host field from `dict_path` to `source_path` if that improves clarity; retain `LxDictionaryInfo.dict_path` unchanged.
- Reuse the existing `read_optional_path` validation and add a required-path wrapper for the refresh root rather than creating a second byte-validation implementation.
- Keep all new host behavior in `host.rs` and extend existing host/layout tests unless the cbindgen setup requires a separate ABI test file.
