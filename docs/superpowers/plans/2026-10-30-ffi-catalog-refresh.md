# FFI Catalog Refresh Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Connect catalog snapshot adoption to a running `LxHost` through an additive refresh API while preserving the legacy create ABI and making changed, unchanged, and failed refresh behavior observable and atomic.

**Architecture:** Keep catalog discovery and snapshot ownership in `dict`/`engine`. Add `Engine::reload_catalog(&Path)`, then expose `lx_host_reload_catalog(*mut LxHost, LxBytes) -> LxStatus` as a thin FFI boundary that validates an independent catalog root, calls the Engine wrapper, and observes the existing Engine composition revision to distinguish changed adoption from an unchanged-content no-op. On changed adoption, reuse `LxHostInner::invalidate_candidates()`, reset host presentation state, update the active source path, advance generation once, and publish through the existing `FrameStore`.

**Tech Stack:** Rust workspace, `thiserror`, existing `Engine`/`LexiconCatalog`/`FrameStore` APIs, C ABI exported through cbindgen, Cargo integration tests, tempfile-backed catalog fixtures.

**Spec:** `docs/superpowers/specs/2026-10-30-ffi-catalog-refresh-design.md`

## Global Constraints

- Keep `LxHostConfig` v1–v5 size/version/offset/decode and the existing `lx_host_create` and `lx_host_create_with_domain` behavior unchanged.
- Keep legacy `LxHostConfig.dict_path` as an absolute base dictionary file path; never reinterpret it as a catalog directory.
- Do not add `lx_host_create_with_catalog`, a catalog field to `LxHostConfig`, or version 6 in this change.
- Add only the additive `lx_host_reload_catalog(host: *mut LxHost, catalog_root: LxBytes) -> LxStatus` entry point and its generated declaration.
- Validate FFI catalog roots as non-empty absolute UTF-8, non-NUL bytes before passing them inward; preserve the caller’s validated spelling without canonicalization or symlink resolution.
- The direct Rust `Engine::reload_catalog(&Path)` API keeps native Rust path semantics; the absolute UTF-8/non-NUL rule belongs to the FFI boundary.
- Catalog discovery, snapshot materialization, and Base construction must complete before Engine mutation; failures preserve Engine, host generation, frame, preedit, candidate/AI/navigation/projection state, and active source path.
- Same-content refresh is a no-op for Engine revision, host generation, publication, candidate state, and active source path.
- Changed refresh must reuse `LxHostInner::invalidate_candidates()`, reset host presentation/navigation state, advance generation once, and publish exactly one frame.
- Preserve the existing `LxDictionaryInfo` layout and C field name; its `dict_path` output reports the active source path, meaning the legacy base file before refresh and the catalog root after changed adoption.
- Do not change `.lx` format, learning-file format, L2/L3 semantics, candidate ordering, AI identity rules, English/Emoji ownership, frame structure, or add runtime/thread/network/clock/background synchronization.

## Review Focus

- A same-content catalog reload must not advance Engine revision or host generation, invalidate caches, publish a frame, or change dictionary info; test in Task 2 with two calls against one unchanged catalog.
- A missing, malformed, or invalid catalog must leave the old frame, generation, preedit, candidate snapshot, AI state, navigation state, and source path usable; test in Task 2 with a prepared host state and a failed refresh.
- A relative, empty, null, invalid-UTF-8, or NUL-containing FFI root must be rejected before Engine access and must not publish; test in Task 2 with each boundary form.
- A changed catalog must disable and re-enable domains while preserving host-owned English/Emoji resources; test in Task 2 with actual catalog and resource fixtures.
- The generated C header must contain the new symbol while all frozen config and dictionary-info layouts remain unchanged; test in Task 3 with layout assertions and header diff inspection.

---

### Task 1: Add the Engine catalog wrapper

**Files:**
- Modify: `core/crates/engine/src/error.rs`
- Modify: `core/crates/engine/src/engine.rs`
- Modify: `core/crates/dict/src/catalog.rs` (public comment only, if the existing “does not replace a running Engine” wording remains)
- Test: `core/crates/engine/tests/catalog_adoption.rs`

**Interfaces:**
- Consumes: existing `dict::LexiconCatalog`, `LexiconSnapshot`, `Engine::reload_snapshot`, and public `Engine::l2_registration_stamp()`.
- Produces: `Engine::reload_catalog(root: &Path) -> Result<Frame, engine::Error>`, `engine::Error::Catalog(#[from] dict::CatalogError)`, and `engine::Error::is_io(&self) -> bool` for FFI status mapping.

- [ ] **Step 1: Add failing Engine wrapper tests**

  Extend `core/crates/engine/tests/catalog_adoption.rs` with actual tempfile-backed catalog tests. The success test must create an enabled base and domain, call `engine.reload_catalog(root)`, assert the domain candidate is available, then call it again without changing catalog content and assert the returned frame remains equivalent and `l2_registration_stamp().composition_revision` is unchanged. Add a failure case using a missing/invalid catalog root that records the frame and composition revision before the call and asserts both remain unchanged after the typed error.

- [ ] **Step 2: Run the Engine tests and verify they fail for the missing API**

  Run from `/Volumes/TBU/Workspace/Lingxi/core`:

  ```bash
  cargo test -p engine --test catalog_adoption
  ```

  Expected: compilation failure because `Engine::reload_catalog` and the catalog error variant do not yet exist.

- [ ] **Step 3: Add the typed catalog error variant**

  In `core/crates/engine/src/error.rs`, add `Catalog(#[from] dict::CatalogError)` to `engine::Error` and add `pub fn is_io(&self) -> bool`, returning true for `Error::Io(_)` and `Error::Catalog(dict::CatalogError::Io { .. })`, false for other variants. Preserve all existing variants and their mappings.

- [ ] **Step 4: Implement `Engine::reload_catalog` and update the catalog boundary comment**

  In `core/crates/engine/src/engine.rs`, import `LexiconCatalog` and add:

  ```rust
  pub fn reload_catalog(&mut self, root: &Path) -> Result<Frame, Error>
  ```

  Construct the catalog from `root`, borrow its immutable snapshot, and delegate to `self.reload_snapshot(root, snapshot)`. Do not add FFI path validation here, change `reload_snapshot`, or expose a second catalog state machine. If the public module comment in `core/crates/dict/src/catalog.rs` still says catalog management cannot replace a running Engine, revise it to state the narrower truth: the catalog owns filesystem discovery and immutable snapshots, while `Engine::reload_catalog` performs runtime adoption.


- [ ] **Step 5: Run the focused Engine tests**

  ```bash
  cargo test -p engine --test catalog_adoption
  cargo test -p engine --test reload_base_contract
  ```

  Expected: PASS, including unchanged-content revision preservation and failure atomicity.

- [ ] **Step 6: Commit the Engine unit**

  ```bash
  git add core/crates/engine/src/error.rs core/crates/engine/src/engine.rs core/crates/dict/src/catalog.rs core/crates/engine/tests/catalog_adoption.rs
  git commit -m "feat(engine): add catalog reload wrapper"
  ```

### Task 2: Connect the refresh lifecycle to `LxHost`

**Files:**
- Modify: `core/crates/ffi/src/host.rs`
- Modify: `core/crates/ffi/src/lib.rs`
- Modify: `core/crates/ffi/Cargo.toml` (add `dict = { workspace = true }` under `[dev-dependencies]`; production dependencies remain unchanged)
- Test: `core/crates/ffi/tests/host.rs`

**Interfaces:**
- Consumes: Task 1’s `Engine::reload_catalog(&Path) -> Result<Frame, engine::Error>`, existing `read_optional_path`, `ffi_guard`, `invalidate_candidates`, `publish_frame`, and dictionary-info storage.
- Produces: `pub unsafe extern "C" fn lx_host_reload_catalog(host: *mut LxHost, catalog_root: LxBytes) -> LxStatus`, re-exported from `ffi::host` and `ffi`.

- [ ] **Step 1: Add failing FFI tests and catalog fixtures**

  Add `dict = { workspace = true }` as a dev-only dependency in `core/crates/ffi/Cargo.toml` before writing the fixtures so the integration tests can create real manifests and `.lx` payloads. Do not add `dict` to the production dependency list; the selected architecture keeps catalog ownership inside `engine`/`dict` behind the Engine API.

  Add tests covering these observable contracts:

  - `reload_catalog_rejects_null_empty_relative_invalid_utf8_and_nul_roots`: each invalid input returns `LxStatus::InvalidArgument` or `LxStatus::InvalidUtf8`, leaves the current frame/generation/source path unchanged, and does not write a new publication.
  - `reload_catalog_failure_preserves_host_state`: prepare composition, cached candidates, dictionary info, and any available AI/navigation state; refresh from a missing or invalid catalog; assert the call returns `LxStatus::Internal` for a missing/empty root or invalid snapshot, while the old frame, generation, candidates, and source path remain usable.
  - `reload_catalog_changes_candidates_and_dictionary_info`: create a host with the legacy base file, refresh from a catalog containing a different enabled base/domain, assert the new candidates are visible, `LxDictionaryInfo.dict_path` is the catalog root, and generation advances exactly once.
  - `reload_catalog_same_content_is_noop`: refresh twice from unchanged catalog content and assert the second call keeps generation, frame contents, cached candidates, and dictionary info unchanged.
  - `reload_catalog_disables_and_reenables_domains`: refresh with domain disabled, assert its candidate disappears, then refresh with the same domain enabled and assert it returns.
  - `reload_catalog_preserves_english_and_emoji_resources`: configure host-owned English/Emoji resources, refresh the catalog, and assert those candidates remain available according to existing switches.
  - `reload_catalog_invalidates_projection_navigation_and_slice_state`: establish candidate cache, L2/AI projection or mixed view, navigation/trusted target state, and slice state through existing public test APIs; refresh a changed catalog and assert stale handles/registrations are rejected and the new frame starts with reset presentation state.

- [ ] **Step 2: Run the focused FFI tests to verify they fail**

  Run from `/Volumes/TBU/Workspace/Lingxi/core`:

  ```bash
  cargo test -p ffi --test host
  cargo test -p ffi --test host_domain
  ```

  Expected: compilation failure because the new symbol and host behavior do not yet exist.

- [ ] **Step 3: Rename the private source-path state without changing the C ABI**

  In `core/crates/ffi/src/host.rs`, rename the private `LxHostInner.dict_path` storage to `source_path` if useful for clarity. Initialize it from the legacy base file exactly as before and update `lx_host_dictionary_info` to read from it. Keep `LxDictionaryInfo.dict_path` unchanged and document its active-source semantics in the ABI docs task.

- [ ] **Step 4: Add required catalog-root decoding**

  Reuse `read_optional_path` and add a small required-path boundary helper in `host.rs` that maps an empty `LxBytes` to `LxStatus::InvalidArgument` while retaining the existing null, UTF-8, NUL, and absolute-path checks. Preserve the validated input spelling for the source `CString` before Engine mutation so source-path ownership cannot fail after adoption.

- [ ] **Step 5: Implement the internal refresh operation**

  Add a private host implementation that:

  1. Captures `inner.engine.l2_registration_stamp().composition_revision`.
  2. Calls `inner.engine.reload_catalog(&catalog_root)` and maps `error.is_io()` to `LxStatus::NotFound`; maps other Engine errors to the established `LxStatus::Internal` category.
  3. Returns immediately on Engine error without mutating host state.
  4. Compares the revision after success; unchanged means return `Ok(())` with no invalidation, generation change, publication, or source-path update.
  5. On changed adoption, calls `inner.invalidate_candidates()`, copies returned `Frame.preedit` and `Frame.truncated`, resets `window_start`, `highlight`, and `view_limit`, increments `generation` once, publishes the returned frame through the existing `publish_frame` path, and stores the validated catalog root as the active source path.

  Keep all post-adoption operations within existing bounded host invariants so this path cannot return a recoverable error after Engine mutation; do not add rollback or a second catalog state machine.

- [ ] **Step 6: Add the guarded C entry point and re-export**

  Add `#[unsafe(no_mangle)] pub unsafe extern "C" fn lx_host_reload_catalog(...) -> LxStatus` beside the existing host mutators. At entry, clear the previous slice/AI borrow using the standard helpers, run the operation through `ffi_guard`, and preserve the existing null-handle and panic-containment behavior. Re-export the symbol from `core/crates/ffi/src/lib.rs`.

- [ ] **Step 7: Run the focused FFI tests**

  ```bash
  cargo test -p ffi --test host
  cargo test -p ffi --test host_domain
  cargo test -p ffi --test layout
  ```

  Expected: PASS, with changed refresh publishing once, same-content refresh remaining a no-op, failures preserving host state, and all old layout assertions unchanged.

- [ ] **Step 8: Commit the host integration**

  ```bash
  git add core/crates/ffi/src/host.rs core/crates/ffi/src/lib.rs core/crates/ffi/Cargo.toml core/crates/ffi/tests/host.rs
  git commit -m "feat(ffi): add catalog refresh to host"
  ```

### Task 3: Freeze the ABI contract and regenerate the header

**Files:**
- Modify: `core/crates/ffi/src/abi.rs`
- Modify: `core/crates/ffi/tests/layout.rs`
- Modify: `core/crates/ffi/include/lingxi_track_a.h` (generated only)

**Interfaces:**
- Consumes: Task 2’s exported `lx_host_reload_catalog` symbol.
- Produces: ABI documentation for active source-path semantics and a generated header containing only the additive refresh declaration plus expected documentation changes.

- [ ] **Step 1: Update ABI documentation and add the frozen-layout regression**

  In `core/crates/ffi/src/abi.rs`, document that `LxDictionaryInfo.dict_path` is a borrowed active source path: legacy base file before refresh, catalog root after changed catalog adoption. Do not change its type, field order, size, version, or output lifetime.

  In `core/crates/ffi/tests/layout.rs`, add a named regression that explicitly asserts `LxHostConfig` remains size 112 with its existing v5 offsets and `LxDictionaryInfo` remains size 40 with `dict_path` at offset 24. Keep the existing detailed assertions intact.

- [ ] **Step 2: Run the ABI tests before generation**

  ```bash
  cargo test -p ffi --test layout
  ```

  Expected: PASS with the old layout values unchanged.

- [ ] **Step 3: Regenerate cbindgen output**

  From `/Volumes/TBU/Workspace/Lingxi` run exactly:

  ```bash
  cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi \
    --output core/crates/ffi/include/lingxi_track_a.h
  ```

  Inspect the diff and confirm it contains the additive `lx_host_reload_catalog` declaration and the intended active-source documentation, with no changes to existing struct layouts, legacy create signatures, or unrelated symbols.

- [ ] **Step 4: Verify generated-header consistency**

  Run from `/Volumes/TBU/Workspace/Lingxi/core`:

  ```bash
  cargo test -p ffi --test layout
  ```

  Then run `git diff -- core/crates/ffi/include/lingxi_track_a.h` and verify the new function’s borrowed `LxBytes` contract is documented and no existing ABI declaration changed.

- [ ] **Step 5: Commit the ABI unit**

  ```bash
  git add core/crates/ffi/src/abi.rs core/crates/ffi/tests/layout.rs core/crates/ffi/include/lingxi_track_a.h
  git commit -m "chore(ffi): regenerate catalog refresh header"
  ```

### Task 4: Run full verification and independent review

**Files:**
- Modify only if verification finds a defect: files from Tasks 1–3.
- Review: complete branch diff against `origin/main`.

**Interfaces:**
- Consumes: completed Engine wrapper, host refresh API, tests, and generated header.
- Produces: passing repository checks, clean diff, and an independent read-only review focused on ABI compatibility and failure atomicity.

- [ ] **Step 1: Run focused regression tests together**

  From `/Volumes/TBU/Workspace/Lingxi/core`:

  ```bash
  cargo test -p engine --test catalog_adoption
  cargo test -p engine --test reload_base_contract
  cargo test -p ffi --test host
  cargo test -p ffi --test host_domain
  cargo test -p ffi --test layout
  ```

  Expected: all tests pass, including old v1–v5 layout and legacy create coverage.

- [ ] **Step 2: Run formatting, lint, workspace tests, and diff checks**

  Use the repository’s required guarded Cargo workflow from `/Volumes/TBU/Workspace/Lingxi/core`:

  ```bash
  cargo fmt --all --check
  cargo clippy --workspace --all-targets --all-features -- -D warnings
  cargo test --workspace
  ```

  From `/Volumes/TBU/Workspace/Lingxi`:

  ```bash
  git diff --check
  git diff --stat origin/main...HEAD
  git diff -- core/crates/ffi/include/lingxi_track_a.h
  ```

  Record any ignored tests or environment-specific skips explicitly; do not claim tests that were not run.

- [ ] **Step 3: Dispatch an independent read-only review**

  Ask a fresh reviewer to inspect the branch diff against `origin/main`, with explicit focus on:

  - old `LxHostConfig` v1–v5 offsets/version decoding and legacy create semantics;
  - FFI path validation and status mapping;
  - catalog/snapshot/Base failure atomicity;
  - same-content no-op detection and exactly-once generation/publication;
  - complete invalidation of L2, AI, mixed-view, navigation, trusted-target, slice, and promotion state;
  - generated header containing only the intended additive symbol.

- [ ] **Step 4: Resolve review findings and rerun affected checks**

  For every material finding, make a targeted fix, rerun the narrowest failing test first, then rerun the full verification commands from Step 2. Keep the task open until all checks and review findings are resolved.

- [ ] **Step 5: Commit any final fixes and report completion**

  Use a conventional commit message for any final correction, then report the changed files, commits, focused/full test results, generated-header result, ignored tests, independent review outcome, and any explicitly retained limitation.
