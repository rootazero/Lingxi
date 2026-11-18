# Dictionary Architecture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Connect Lingxi's dictionary registry, shipped distribution layout, platform installation, Rust catalog/engine, and versioned FFI so one active base can load with multiple official and user extensions safely.

**Architecture:** Preserve the shipped `dict/` directory, release-level manifest, `active.json`, and staging protocol. Add a read-only Rust distribution-layout adapter that creates snapshots with explicit payload paths, while platform code remains the sole owner of installation, verification receipts, active release, user selection, and legacy fallback migration. Keep `.lx`/mmap and the existing LM boundary; `category.lx` remains artifact-only.

**Tech Stack:** Rust workspace (`dict`, `engine`, `ffi`), Swift shared dictionary storage and iOS/macOS hosts, Python distribution/corpus policy tooling, TOML/JSON manifests, Swift/Rust/Python tests.

**Spec:** `docs/superpowers/specs/2026-11-18-dictionary-architecture-design.md`

## Global Constraints

- Keep runtime distribution resources in the shipped `dict/{base,extensions,auxiliary}/{official,imported}/` layout and release-level manifest; do not migrate the directory tree or add symlink projections.
- Keep `category.lx` artifact-only; keep `basic.build_target=seed` for build/migration use, but change `basic.delivery` so new packages do not bundle seed.
- A selected snapshot has exactly one base; precedence is active official base, migrated legacy fallback, then explicitly selected imported base.
- Keep release `dependencies` as a license-chain field; do not introduce runtime required dependencies or duplicate `runtime_role`/`priority` fields.
- Preserve old FFI v1-v5 layouts and legacy file-path semantics; `lx_host_dictionary_info.dict_path` always names the active base payload file, never a catalog directory.
- Only platform installation/import/migration performs full SHA-256 verification and writes receipts; keyboard-path scans do not unconditionally hash large payloads.
- One invalid noncritical extension is excluded without disabling a valid base or other valid extensions; invalid base prevents new snapshot adoption and leaves old engine active.
- Rust core remains offline and platform-independent; downloads and filesystem lifecycle stay in platform hosts.
- Run every Cargo command from `core/` through `apple/Scripts/cargo-guarded.sh`; do not bypass memory guard/locks. Run Python corpus tests from `core/tools/corpus`.
- Do not edit generated FFI headers directly; update the authoritative ABI and regenerate with the established repository workflow.

## Review Focus

1. **Malformed or path-escaping release entries:** adapter rejects escapes/symlinks and never opens a payload outside allowed roots; test in the adapter/catalog task.
2. **Old installs without receipts or local import records:** host backfills records without disabling legacy input and retains old paths on failure; test in receipt/migration tasks.
3. **Several same-kind extensions and duplicate words:** all valid extensions survive selection and duplicate ordering follows existing `.lx` logp semantics; test in engine and host integration tasks.
4. **Manifest/receipt/resource tampering or interrupted staging:** no partial release is adopted and the old engine remains active; test in storage/FFI tasks.
5. **New install before first download and old FFI consumers:** new install remains disabled until official base success while old `dict_path` remains a file path; test in platform/FFI tasks.

---

## File Map

| Area | Files | Responsibility |
| --- | --- | --- |
| Registry/policy | `core/dictionaries.toml`, `core/Makefile`, `core/tools/corpus/corpus/policy.py`, `core/tools/corpus/tests/test_policy.py` | Structured registry consumption, remove duplicated metadata where safe, preserve all ten policy checks, mark seed migration-only for delivery. |
| Rust dictionary catalog | `core/crates/dict/src/catalog.rs`, `core/crates/dict/src/manifest.rs`, new `core/crates/dict/src/distribution.rs`, `core/crates/dict/src/lib.rs`, `core/crates/dict/tests/lexicon_catalog.rs`, new adapter tests | Preserve flat v1 catalog API while adding release-layout parsing, explicit payload paths, and immutable snapshots. |
| Rust engine | `core/crates/engine/src/base.rs`, `core/crates/engine/src/engine.rs`, `core/crates/engine/tests/catalog_adoption.rs`, relevant domain tests | Adopt one selected base plus all valid enabled domain/user `.lx` extensions; retain base LM and atomic reload semantics. |
| Distribution contract | `distribution/schema/manifest.schema.json`, `distribution/release.py`, `distribution/test_release.py`, `distribution/test_packaging.py`, `distribution/fixtures/` | Preserve current schema/license dependencies; only add a compatible field if implementation proves necessary; ensure fixtures cover all resource kinds and paths. |
| Platform storage | `apple/shared/Sources/LingxiDictionaryStorage/DictionaryInstallation.swift`, `DictionaryCatalog.swift`, matching `apple/shared/Tests/LingxiDictionaryDistributionTests/` | Active release selection, receipt storage/backfill, validated resource resolution, atomic old-resource migration. |
| iOS host | `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`, `apple/ios/Sources/LingxiIOSRustBridge/IOSRustEngine.swift`, affected keyboard/settings callers and tests | Pass distribution root, explicit extension list and sidecar paths; stop first-match/filename inference; preserve startup and old install fallback behavior. |
| macOS host | `apple/macos/Sources/RustHostBridge/HostConfig.swift`, dictionary selection/library consumers and related tests | Use the same priority/selection contract and explicit extension/sidecar paths; preserve imported flat `.lx` compatibility. |
| FFI | `core/crates/ffi/src/` (locate authoritative host ABI source before editing), generated header workflow, ABI layout tests | Add versioned create/reload entry points without changing old structs/functions; preserve `dict_path` as the active base file path. |
| Simulator provisioning | `apple/ios/Scripts/copy-simulator-dictionaries.py`, fixtures/docs used by simulator setup | Provision the actual release layout and receipt/active state needed for live keyboard startup. |

## Interfaces

- Existing `LexiconSnapshot::with_payloads(...)` and flat `LexiconCatalog` remain available for legacy callers.
- Distribution adapter produces an immutable snapshot whose entries expose the manifest plus a validated payload path independent of `root/<id>/<file>`.
- `Base::open_snapshot` consumes snapshot payload paths and loads one base, multiple domain extensions, and supported user extensions; `CodeTable` remains outside this path.
- New FFI create/reload interface accepts distribution root, platform-selected resource IDs, and explicit multi-value sidecar paths. Exact C names and owned buffer representation must follow the existing `core/crates/ffi/src/` conventions and be fixed before implementation of the FFI task; no old config layout changes.
- Platform installation remains the sole writer of `active.json`; the platform user-selection store is the sole writer of imported-resource selection. Rust adapter is read-only.
- Verification receipt binds resource/release ID, relative path, byte length, SHA-256, and available file identity; receipt absence triggers host verification/backfill before catalog FFI adoption.

## Task 1: Make registry and policy consumption structured

**Files:**
- Modify: `core/dictionaries.toml`
- Modify: `core/Makefile`
- Modify: `core/tools/corpus/corpus/policy.py`
- Test: `core/tools/corpus/tests/test_policy.py`

**Interfaces:** Policy/build code consumes parsed registry entries; preserve the current ten checks and their reported failures. `basic.build_target=seed` remains; `basic.delivery` no longer means new package bundling.

- [ ] Add policy tests for the new basic delivery meaning, malformed registry values, duplicate IDs, and preservation of the ten existing check categories.
- [ ] Run from `core/tools/corpus`: `uv run pytest -q tests/test_policy.py`; confirm new cases fail before implementation.
- [ ] Parse `core/dictionaries.toml` once into structured entries in `policy.py`; replace Makefile text scraping with explicit policy inputs/derived checks and remove only duplicate Makefile metadata proven unused.
- [ ] Update `core/dictionaries.toml` delivery semantics and matching build/policy references without changing tiers, licenses, or `seed` build target.
- [ ] Run `uv run pytest -q tests/test_policy.py` and `make check-policy` from `core/`; expect all ten policy checks to pass.
- [ ] Run `make check-nesting` from `core/`; expect basic ⊂ category ⊂ comprehensive and domain/license checks unchanged.

## Task 2: Add distribution-layout snapshot adapter in Rust

**Files:**
- Modify: `core/crates/dict/src/catalog.rs`, `core/crates/dict/src/lib.rs`
- Create: `core/crates/dict/src/distribution.rs`
- Tests: `core/crates/dict/tests/` (new focused adapter integration test file)

**Interfaces:** Adapter accepts distribution root, validated release manifest bytes/path, active official release ID, imported selection IDs, and validated receipt metadata. It returns `Result<LexiconSnapshot, CatalogError>` (or a dedicated adapter error converted at the boundary). Snapshot entries carry explicit payload path/root; preserve current flat catalog constructors.

- [ ] Add adapter tests for active base + two official extensions, imported flat `.lx` records, all non-`.lx` sidecar kinds being excluded from Rust lexicon entries, active/previous selection, and empty/no-base result.
- [ ] Add rejection tests for traversal, symlink escape, duplicate resource IDs, filename `manifest.json`, missing payload, unsupported release schema, and mismatched receipt identity/length.
- [ ] Run from repository root via guard: `apple/Scripts/cargo-guarded.sh test -p dict --test distribution_catalog`; confirm expected failures.
- [ ] Implement a dedicated parser/model for the existing release-level manifest; do not route it through flat Rust `LexiconManifest` and do not add a resource-level manifest.
- [ ] Extend snapshot entries with explicit payload paths while keeping existing `get`, `enabled`, and flat catalog behavior source-compatible where possible.
- [ ] Resolve and validate paths against allowed distribution/import roots; reject path traversal and symlink escape before snapshot construction.
- [ ] Add receipt validation as metadata/fingerprint validation only; full SHA remains host-owned.
- [ ] Run `apple/Scripts/cargo-guarded.sh test -p dict --test distribution_catalog` and `... test -p dict --test lexicon_catalog`; expect all pass.

## Task 3: Load all selected `.lx` extensions in Base and Engine

**Files:**
- Modify: `core/crates/engine/src/base.rs`, `core/crates/engine/src/engine.rs`
- Tests: `core/crates/engine/tests/catalog_adoption.rs`, `core/crates/engine/tests/domain_completion.rs` or a new focused integration test

**Interfaces:** `Base::open_snapshot(root, snapshot)` reads the explicit payload paths from Task 2; one base + zero or more Domain/User `.lx` extensions. `CodeTable` remains ignored by Base. `Engine::reload_snapshot` continues to atomically preserve old state on failure.

- [ ] Add failing tests with one base and two domains; assert words from both are discoverable and the base LM remains active.
- [ ] Add tests for selected User extension, unselected User extension, and `CodeTable` exclusion.
- [ ] Add duplicate-word tests: higher unigram logp wins; equal-logp deterministic behavior is pinned without priority semantics.
- [ ] Add damaged-base and damaged-extension adoption tests; damaged extension is excluded while valid base/other extension remain, damaged base preserves old engine.
- [ ] Run guarded focused tests: `test -p engine --test catalog_adoption` and relevant new test target; expect failures.
- [ ] Update `Base::open_snapshot` to open each manifest's explicit payload path and merge all enabled supported `.lx` extension kinds; keep `open_with_domain` as compatibility wrapper.
- [ ] Fix only the merge documentation/comments that contradict actual logp/duplicate behavior; do not alter `.lx` format or weight semantics.
- [ ] Run guarded `test -p engine --test catalog_adoption`, `test -p engine --test domain_completion`, and `test -p dict --test distribution_catalog`; expect pass.

## Task 4: Preserve and validate the release-level distribution contract

**Files:**
- Modify only if required: `distribution/schema/manifest.schema.json`, `distribution/release.py`
- Tests: `distribution/test_release.py`, `distribution/test_packaging.py`
- Fixtures: `distribution/fixtures/synthetic-v1/`, `distribution/fixtures/synthetic-v2/`

**Interfaces:** Existing `kind`, `dependencies`, `byte_length`, `default_resource_ids`, `capabilities`, and schema version retain their current semantics. If Task 2 proves an additional field is unavoidable, extend release-level schema compatibly and add old/new fixture coverage; do not rename existing fields.

- [ ] Add tests confirming non-license resources still require their direct license dependency and current release output includes valid length/hash for each resource kind.
- [ ] Add tests confirming auxiliary table paths and multiple extension resources remain valid under release path validation; filename `manifest.json` remains prohibited for resources.
- [ ] Run `python3 -m unittest distribution.test_release distribution.test_packaging` from repository root; confirm added regressions fail first.
- [ ] Modify release schema/tooling only for a demonstrated adapter requirement; preserve license dependency checks and published output immutability.
- [ ] Run the two distribution test modules; expect all pass and old fixtures remain accepted.

## Task 5: Add platform verification receipts and migration-safe selection

**Files:**
- Modify: `apple/shared/Sources/LingxiDictionaryStorage/DictionaryInstallation.swift`, `DictionaryCatalog.swift`
- Tests: `apple/shared/Tests/LingxiDictionaryDistributionTests/DictionaryTests.swift`, relevant installation/catalog tests (add focused tests if none exist)

**Interfaces:** `DictionaryInstallation` remains the only writer of `active.json`; introduce receipt read/write/backfill APIs following existing Swift naming/concurrency conventions. Platform selection store remains separate from official release selection.

- [ ] Add tests for install-time length/SHA/format/entry-count validation and receipt write; receipt binds resource/release/path/length/SHA/file identity.
- [ ] Add tests for old install receipt backfill, absent local import record backfill, invalid/tampered receipt, failed migration preserving old paths, and interrupted staging recovery.
- [ ] Run the focused shared dictionary Swift test target from `apple/ios` (confirm package target with `swift test --list-tests` if needed); expected failures establish current gap.
- [ ] Implement receipt persistence only after successful validation and before active selection changes; do not hash during every catalog scan.
- [ ] Add a one-time importer for all discovered historical base/domain sources: iOS `Dictionaries/base.lx`, `Dictionaries/domain.lx`, `lingxi_dictionary.lx`; macOS `dict/base.lx`, `dict/domain.lx`, and configured bundled seed.
- [ ] Preserve flat user-import `.lx` files and add local source records; atomically commit record + payload, leaving legacy source untouched until commit succeeds.
- [ ] Encode the unique-base precedence rule and imported extension enablement in the platform selection store; never let user import override an available active official base.
- [ ] Run focused shared Swift tests and `cd apple/ios && swift test`; expect migration and existing distribution tests to pass.

## Task 6: Extend FFI without changing existing ABI layouts

**Files:**
- Modify authoritative host ABI implementation under `core/crates/ffi/src/` (locate before editing; do not assume filename)
- Modify: `core/crates/ffi/include/lingxi_track_a.h` only through the established generator
- Tests: `core/crates/ffi/tests/layout.rs`, `headers.c`, new entry-point tests as appropriate

**Interfaces:** New versioned create/reload functions consume the adapter inputs; old `lx_host_create` and `lx_host_create_with_domain` remain unchanged. `lx_host_dictionary_info.dict_path` always returns the active base payload file.

- [ ] Add layout tests asserting all existing `LxHostConfig` v1-v5 offsets and size remain unchanged; add tests that new entry point accepts multiple extension and explicit sidecar paths.
- [ ] Add compatibility test asserting `dict_path` points to the active base payload file in both old and new APIs, never the catalog root.
- [ ] Run guarded focused FFI tests (`test -p ffi --test layout` and new test target); confirm new tests fail before implementation.
- [ ] Add new versioned C entry points and owned input representation using existing FFI conventions; do not edit old struct layout or reinterpret old file path fields.
- [ ] Regenerate public headers using the repository's documented generator; never hand-edit generated declarations.
- [ ] Run guarded `test -p ffi --test layout`, `test -p ffi --test headers` if configured, and FFI crate tests; expect unchanged old layouts and passing new API tests.

## Task 7: Connect iOS/macOS hosts and simulator provisioning

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`, `apple/ios/Sources/LingxiIOSRustBridge/IOSRustEngine.swift`, related keyboard/settings callers and tests
- Modify: `apple/macos/Sources/RustHostBridge/HostConfig.swift`, dictionary library/selection callers and tests
- Modify: `apple/ios/Scripts/copy-simulator-dictionaries.py`

**Interfaces:** Host resolves resource IDs from `DictionaryInstallation` and passes distribution root, selected IDs, all `.lx` extension paths, and explicit sidecar path arrays to the versioned FFI. Do not infer auxiliary paths beside base or silently use first matching resource of a kind.

- [ ] Add host tests with two extensions of the same kind plus independent English/emoji/levels/auxiliary sidecars; assert none are dropped or filename-derived.
- [ ] Add startup tests for new install without resources (input disabled), existing install with migration pending (old file-path engine remains usable), and successful official activation followed by reload.
- [ ] Update simulator provisioning to reproduce `active.json`, release-level manifest, resource directories, and receipts; retain the existing required full dictionary provisioning sequence.
- [ ] Wire iOS AppGroupStore and IOSRustEngine to resolve all resources by stable IDs and invoke the new FFI; preserve existing sidecar consumers.
- [ ] Wire macOS HostConfig/selection state to the same official > migrated legacy > explicit imported precedence without breaking the old flat import library.
- [ ] Run `cd apple/ios && swift test`, then Release simulator build and provisioned keyboard startup/reload check; run relevant macOS package tests/build available in the repo.

## Task 8: End-to-end verification, cleanup, and commit

**Files:** all changed files from Tasks 1–7; no new scope.

- [ ] Run `make check-policy` and `make check-nesting` from `core/`; run build/query smoke tests with required corpus assets only if available in this worktree.
- [ ] Run relevant Python tests from `core/tools/corpus`: `uv run pytest -q`; run distribution tests `python3 -m unittest distribution.test_release distribution.test_packaging`.
- [ ] Run guarded Rust focused suites and then the broadest resource-safe workspace tests available; preserve guard behavior if memory is insufficient.
- [ ] Run `cd apple/ios && swift test`, simulator Release build, and simulator resource provisioning/startup/reload verification; run macOS host tests/build.
- [ ] Search for and remove only confirmed dead single-domain wiring; retain compatibility wrappers and old FFI calls needed by legacy clients.
- [ ] Run `git diff --check`, scan touched sources for credential leakage and conflict markers, review all schema/ABI changes, and confirm `category.lx` remains artifact-only.
- [ ] Commit verified changes using repository convention, e.g. `feat(dict): unify distributed dictionary catalog`.

## Plan self-review

- **Spec coverage:** registry and policy (Task 1); release-layout adapter and path safety (Task 2); multi-extension/user `.lx` behavior (Task 3); manifest/licensing compatibility (Task 4); receipts, old installs, migration and selection authority (Task 5); versioned FFI and `dict_path` semantics (Task 6); iOS/macOS/resource provisioning (Task 7); validation, dead-code cleanup, commit (Task 8). `category.lx` is explicitly preserved as artifact-only throughout.
- **Type consistency:** adapter result is `LexiconSnapshot`; Base consumes its explicit payload paths; Engine adoption remains `reload_snapshot`; platform supplies selected IDs/paths to a new FFI surface. Exact C symbol names are intentionally deferred to the ABI task because source conventions must be inspected before choosing them.
- **Review Focus tests:** path escape (Task 2), receipt/old-install migration (Task 5), multiple same-kind extensions and duplicate words (Tasks 3 and 7), interrupted/tampered install (Tasks 4 and 5), new install/legacy ABI behavior (Tasks 6 and 7).
- **Proportion:** tasks are separated at independently reviewable subsystem boundaries; no generated code or manual correction subsystem is included.

---

Implementation remains gated on plan review and execution-method selection.