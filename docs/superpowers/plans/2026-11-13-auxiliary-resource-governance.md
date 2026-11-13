# Auxiliary Table Resource Governance Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a governed auxiliary-table catalog and user-import flow, expose it beside the base and extension dictionaries in the existing Dictionary settings page, and preserve the current single-active-table Rust runtime.

**Architecture:** Keep `AuxiliaryIndex` and the auxiliary input state in Rust as the hot-path implementation. Add a manifest-backed, platform-owned auxiliary catalog that manages bundled audited resources and user-imported resources separately from base/extension `.lx` dictionaries. macOS and iOS use the same manifest contract but keep platform-specific storage adapters; the settings pages manage the catalog while Chinese-input pages retain only runtime controls.

**Tech Stack:** Rust/Bun project tooling, Rust engine and C ABI, Swift Foundation/AppKit/UIKit, Codable JSON manifests, existing `AuxiliaryBridge`/`RustFFIEngine`, existing `DictionaryLibrary` patterns, Python resource verification scripts, Swift Testing/XCTest, guarded Cargo commands from `core/`.

**Spec:** `docs/superpowers/specs/2026-11-13-auxiliary-resource-governance-design.md`

## Global Constraints

- Natural Code and Xiaohe auxiliary tables remain user-imported compatibility resources; do not bundle, copy, or call them official without explicit redistribution authorization.
- The Dictionary settings page must present base dictionaries, extension dictionaries, and auxiliary dictionaries as three parallel resource categories.
- Only one auxiliary table may be active in the Rust runtime at a time; multiple installed resources may remain available in the catalog.
- Auxiliary state remains independent from raw pinyin; Enter commits raw pinyin and auxiliary input never enters learning or AI requests.
- `AuxiliaryIndex` remains the immutable hot-path index; file I/O, manifests, licensing metadata, and YAML parsing stay outside the key event path.
- Failed inspection or installation must not replace a working active table; L1 input must continue when auxiliary resources are missing or invalid.
- Preserve the existing `aux-strokes.tsv` and `aux-strokes-manifest.json` bundled filenames and current versioned FFI layouts unless an additive size/version change is proven necessary.
- Keep runtime dependencies directed from Schema to Core/Protocol and from Core/Protocol to Server; do not introduce Client → Core/Server dependencies.
- Run guarded Cargo commands from `core/`; run the canonical full check with `bun run check` only from the repository root when the implementation is complete.
- Do not add Changesets. Use conventional commits and keep all changes in the isolated `auxiliary-rebuild` worktree.

## Review Focus

- **Corrupt or mismatched manifest/table:** the catalog must reject it before activation and keep the previous table; covered by Tasks 1–3 catalog validation tests.
- **Old configuration with `tablePath`:** migration must produce one managed resource and remain idempotent; covered by Tasks 2 and 3 migration tests.
- **User-imported GBK/unsupported/YAML input:** the UI must report the accepted UTF-8 canonical TSV and `字=码` formats without silently guessing or writing partial resources; covered by Tasks 2, 3, and 6 import tests.
- **Active-table deletion or failed reload:** the engine must publish `available=false` or retain the old table according to the operation, with generation-safe annotations and L1 fallback; covered by Task 4.
- **Settings-page category confusion:** base, extension, and auxiliary resources must remain visually and semantically separate, while the Chinese-input page only controls runtime behavior; covered by Tasks 5 and 6 UI tests.

---

### Task 1: Define and verify the auxiliary resource manifest contract

**Files:**
- Create: `core/tools/auxiliary/auxiliary-table-manifest.schema.json`
- Create: `core/tools/auxiliary/verify_manifest.py`
- Create: `core/tools/auxiliary/test_verify_manifest.py`
- Modify: `core/tools/auxiliary/package_strokes.py`
- Modify: `core/tools/auxiliary/verify_strokes.py`
- Modify: `core/tools/auxiliary/test_build_strokes.py`
- Modify: `core/tools/auxiliary/test_verify_strokes.py`
- Modify: `docs/superpowers/specs/2026-11-13-auxiliary-resource-governance-design.md` only if an implementation detail discovered here changes the approved contract

**Interfaces:**
- Produces the canonical JSON fields used by both Swift catalogs: `schema_version`, `id`, `display_name`, `compatibility`, `format`, `word_rule`, `table_sha256`, `source_kind`, `source_name`, `redistribution`, `license_evidence`, and `record_counts`.
- Produces `verify_manifest.py --manifest <path> --table <path>`, which exits nonzero for invalid schema, unsafe IDs, unsupported formats/rules, SHA-256 mismatch, invalid redistribution state, or malformed counts.
- Keeps the existing stroke-specific provenance fields and validation behavior intact.

- [ ] **Step 1: Write failing validator tests**

  Add synthetic, original fixtures in `core/tools/auxiliary/test_verify_manifest.py` for:
  - a valid bundled stroke manifest and valid table hash;
  - a valid user-import manifest with `compatibility: ziranma` and `redistribution: user_supplied`;
  - table hash mismatch;
  - path-like IDs and unknown `word_rule`/`format` values;
  - `redistribution: bundled_audited` without the required license evidence;
  - negative or non-integer record counts;
  - manifest/table mismatch after a staged replacement.

- [ ] **Step 2: Run the focused Python tests and verify failure**

  Run from `core/`:

  ```sh
  python3 -m unittest tools/auxiliary/test_verify_manifest.py -v
  ```

  Expected: the new tests fail because the schema and validator do not exist.

- [ ] **Step 3: Implement the schema and validator**

  Implement deterministic validation in `core/tools/auxiliary/verify_manifest.py`. Require canonical UTF-8 JSON, exact `schema_version == 1`, stable lowercase IDs without separators or path traversal, `format == "lingxi-aux-tsv-v1"`, `word_rule` in `none|first_last|stroke`, `redistribution` in `bundled_audited|user_supplied|blocked`, and a lowercase 64-character SHA-256. Validate the table hash from bytes and retain extra provenance fields rather than deleting them.

- [ ] **Step 4: Extend the stroke packager without changing its output filenames**

  Update `package_strokes.py` so the generated stroke manifest includes the common fields with `id: "builtin-strokes"`, `display_name: "Lingxi 内置笔画"`, `compatibility: "none"`, `format: "lingxi-aux-tsv-v1"`, `source_kind: "bundled"`, `redistribution: "bundled_audited"`, and the existing CNS/GF license evidence. Update the stroke verifier tests to assert these fields while retaining the current 77,052-character resource checks.

- [ ] **Step 5: Run the focused tests and resource verification**

  Run from `core/`:

  ```sh
  python3 -m unittest tools/auxiliary/test_verify_manifest.py tools/auxiliary/test_verify_strokes.py -v
  python3 -m unittest tools/auxiliary/test_build_strokes.py -v
  ```

  Expected: all focused tests pass; no Natural/Xiaohe data is added to the repository.

- [ ] **Step 6: Commit**

  ```sh
  git add core/tools/auxiliary docs/superpowers/specs/2026-11-13-auxiliary-resource-governance-design.md
  git commit -m "feat(auxiliary): define governed table manifests"
  ```

### Task 2: Add the macOS auxiliary table catalog and migrate configuration

**Files:**
- Create: `apple/macos/Sources/HostSupport/AuxiliaryTableLibrary.swift`
- Create: `apple/macos/Tests/HostSupportTests/AuxiliaryTableLibraryTests.swift`
- Modify: `apple/macos/Sources/HostSupport/AuxiliaryCodeSettings.swift`
- Modify: `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`
- Modify: `apple/macos/Sources/RustHostBridge/AuxiliaryBridge.swift`
- Modify: `apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift`
- Modify: `apple/macos/Tests/BridgeTests/AuxiliaryRuntimeBridgeTests.swift`

**Interfaces:**
- Add `AuxiliaryCompatibility: String, Codable, CaseIterable, Sendable` with `none`, `ziranma`, and `xiaohe`.
- Add `AuxiliaryTableManifest`, `AuxiliaryTableLibraryItem`, and `AuxiliaryTableLibrarySnapshot`, all `Codable`, `Equatable`, and `Sendable`.
- Add `AuxiliaryTableLibrary.snapshot() throws -> AuxiliaryTableLibrarySnapshot`.
- Add `AuxiliaryTableLibrary.stageImport(data:sourceName:compatibility:rule:) throws -> AuxiliaryTableImportDraft`.
- Add `AuxiliaryTableLibrary.commitImport(_ draft: AuxiliaryTableImportDraft, stats: AuxiliaryImportStats) throws -> AuxiliaryTableLibrarySnapshot`.
- Add `AuxiliaryTableLibrary.select(_ id: String) throws -> AuxiliaryTableLibrarySnapshot` and `remove(_ id: String) throws -> AuxiliaryTableLibrarySnapshot`.
- Change `AuxiliaryCodeSettings.tablePath` to the managed `activeTableID` representation while decoding old `tablePath` for one-time migration; keep the four ABI fields unchanged.

- [ ] **Step 1: Write failing catalog and migration tests**

  Pin the following behavior in `AuxiliaryTableLibraryTests.swift`:
  - a bundled stroke seed appears with `id == "builtin-strokes"` and `redistribution == .bundledAudited`;
  - staging writes only a temporary file and does not change the catalog;
  - committing a staged canonical table writes the table and manifest atomically and records `read/usable/skipped` counts;
  - selecting one table changes `activeTableID` while installed non-active tables remain listed;
  - invalid IDs, symlinked files, missing manifests, mismatched hashes, and path escapes are ignored or rejected with typed errors;
  - deleting the active table first clears the active ID and then unloads runtime through the bridge caller;
  - old JSON with `tablePath` migrates once into a managed table and a second load does not duplicate it.

- [ ] **Step 2: Run the focused macOS tests and verify failure**

  Run from `apple/macos`:

  ```sh
  swift test --filter AuxiliaryTableLibraryTests
  ```

  Expected: FAIL because the catalog types and migration behavior are not implemented.

- [ ] **Step 3: Implement the catalog using `DictionaryLibrary` as the storage pattern**

  Use an auxiliary subdirectory under the existing Lingxi application-support root, an atomic JSON state file, and a per-resource table/manifest pair. Generate the import ID from the table SHA-256 plus a sanitized compatibility label. Do not treat `sourceName` as an executable path or resource identity. `commitImport` must write both files to temporary names, validate the manifest/table pair, rename both into place, and only then update state.

- [ ] **Step 4: Migrate `AuxiliaryCodeSettings` and `LingxiConfiguration`**

  Preserve `enabled`, `trigger`, `showAnnotations`, and `keepEmpty`. Decode old `tablePath`, import it into the managed catalog once when it is a regular file, then save only `activeTableID`; retain a diagnostic when the old path is missing or invalid and leave the runtime disabled/available state truthful. Keep legacy reads covered by configuration tests.

- [ ] **Step 5: Connect `AuxiliaryBridge` to the catalog contract**

  Make `applyAuxiliaryRuntime(config:...)` resolve the selected catalog item, call the existing `inspectAuxiliaryTable` before `loadAuxiliaryTable`, and pass the selected item’s rule. Keep the current built-in stroke fallback only for `builtin-strokes`; do not fall back from a selected user table to Natural/Xiaohe or another user table. Report the selected display name and parser statistics in the existing diagnostic channel.

- [ ] **Step 6: Run the focused macOS tests and commit**

  ```sh
  swift test --filter 'AuxiliaryTableLibraryTests|AuxiliaryRuntimeBridgeTests|LingxiConfigurationTests'
  git add apple/macos
  git commit -m "feat(macos): manage auxiliary table resources"
  ```

  Expected: catalog, migration, bridge selection, and old configuration tests pass.

### Task 3: Add the iOS App Group auxiliary catalog and configuration migration

**Files:**
- Create: `apple/ios/Sources/LingxiIOSShared/IOSAuxiliaryTableLibrary.swift`
- Create: `apple/ios/Tests/LingxiIOSSharedTests/IOSAuxiliaryTableLibraryTests.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSAuxiliarySettings.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/Tests/LingxiIOSSharedTests/IOSAuxiliaryTests.swift`
- Modify: `apple/ios/Tests/LingxiIOSSharedTests/AppGroupStoreTests.swift`
- Modify: `apple/ios/Tests/LingxiIOSKeyboardTests/KeyboardLifecycleTests.swift` if the target path differs in the current package manifest

**Interfaces:**
- Mirror the manifest value types and IDs from Task 2 with iOS-native `Codable` types in `LingxiIOSShared`; field names and JSON values must remain identical.
- Add catalog methods equivalent to macOS, rooted at the existing App Group `auxiliary/` directory.
- `IOSAuxiliarySettings` stores `activeTableID`/managed filename rather than an arbitrary path while decoding old `customFileName` for migration.
- `SettingsModel` exposes `installAuxiliaryTable(_:compatibility:rule:)`, `selectAuxiliaryTable(_:)`, `removeAuxiliaryTable(_:)`, and a read-only `auxiliaryTableSnapshot` for the settings controller.

- [ ] **Step 1: Write failing App Group catalog and migration tests**

  Cover the same manifest/hash/path cases as macOS, plus App Group/local-directory fallback, concurrent reload, and the rule that a keyboard extension can read a committed table but cannot install or delete one.

- [ ] **Step 2: Run focused iOS shared tests and verify failure**

  Run from `apple/ios`:

  ```sh
  swift test --filter IOSAuxiliaryTableLibraryTests
  ```

  Expected: FAIL because the catalog and new configuration fields do not exist.

- [ ] **Step 3: Implement the App Group catalog and atomic install**

  Reuse `AppGroupStore`’s directory ownership and atomic persistence conventions. Keep imported files in the App Group `auxiliary/` directory, use temporary files plus atomic rename, reject symlinks and path escapes, and make reload deterministic when a resource is missing or partially written.

- [ ] **Step 4: Migrate `IOSAuxiliarySettings` and `IOSConfiguration`**

  Preserve the existing default-disabled behavior and `effectiveWordRule` semantics for `builtin-strokes`. Migrate `customFileName` to the catalog’s active ID without changing the raw Rust configuration fields. Do not make a missing imported table silently select the bundled stroke table.

- [ ] **Step 5: Connect `SettingsModel` and the real Rust bridge**

  Before committing a new table, invoke the existing Rust preview path with the staged file and selected rule. Save the catalog state only after preview succeeds. Keep `RustFFIEngine.applyAuxiliaryConfiguration` as the single runtime application path and expose diagnostics while L1 remains usable.

- [ ] **Step 6: Run focused iOS tests and commit**

  ```sh
  swift test --filter 'IOSAuxiliaryTableLibraryTests|IOSAuxiliaryTests|AppGroupStoreTests'
  git add apple/ios
  git commit -m "feat(ios): manage auxiliary table resources"
  ```

### Task 4: Lock Rust and FFI table-switch invariants

**Files:**
- Modify: `core/crates/engine/src/engine/auxiliary.rs`
- Modify: `core/crates/ffi/src/host/auxiliary.rs`
- Modify: `core/crates/engine/tests/auxiliary.rs`
- Modify: `core/crates/ffi/src/host/tests/auxiliary.rs`
- Modify: `core/crates/ffi/include/lingxi_track_a.h` only if an additive ABI declaration is required

**Interfaces:**
- Preserve `Engine::configure_auxiliary`, `Engine::set_auxiliary_index`, `Engine::auxiliary_snapshot`, and `Engine::auxiliary_annotation` signatures unless a failing regression proves a narrower additive method is needed.
- Preserve `lx_host_load_auxiliary_table`’s atomic failure contract and `lx_host_auxiliary_view`/`lx_host_auxiliary_slice` generation contract.

- [ ] **Step 1: Add failing regression tests**

  Add tests for:
  - failed table load retaining the old index and old published frame;
  - successful unload setting `available=false`, clearing active state, and leaving raw pinyin intact;
  - table switch invalidating candidate annotations and auxiliary generation;
  - a stale view and stale slice returning `StaleResult`;
  - no-match auxiliary input never selecting a hidden L1 candidate;
  - ordinary typing after auxiliary exit matching a fresh engine’s candidate evidence.

- [ ] **Step 2: Run guarded focused Rust tests and verify failure**

  From `core/`, use the repository’s guarded Cargo wrapper and the package-specific test command required by `core/CLAUDE.md`, targeting the engine auxiliary and FFI auxiliary suites. Expected failures must be limited to the new regressions.

- [ ] **Step 3: Implement only the smallest invariant fixes**

  Reuse the existing revision and `publish_auxiliary_change` paths. Fix stale cache or view publication only where a test demonstrates a mismatch. Do not add a second candidate-ranking path, change L1 evidence ordering, or expand the FFI ABI for metadata that the platform catalog already owns.

- [ ] **Step 4: Run the focused Rust suite, format, and Clippy**

  Run the guarded package tests, `cargo fmt --all --check`, and the workspace strict Clippy command from `core/`. Expected: all auxiliary engine/FFI tests pass and no unrelated warnings are introduced.

- [ ] **Step 5: Commit**

  ```sh
  git add core/crates/engine core/crates/ffi
  git commit -m "fix(auxiliary): preserve table switch invariants"
  ```

### Task 5: Put the auxiliary catalog in the macOS Dictionary settings page

**Files:**
- Modify: `apple/macos/Sources/InputController/PreferencesCategories.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Modify: `apple/macos/Sources/HostSupport/DictionaryLibrary.swift` only for shared page snapshot plumbing, not to merge resource types
- Modify: `apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift`
- Modify: `apple/macos/Tests/BridgeTests/AuxiliaryRuntimeBridgeTests.swift`
- Create or modify the existing macOS preferences UI tests that cover `PreferencesCategory.dictionary`

**Interfaces:**
- `PreferencesCategory.dictionary.itemIdentifiers` gains stable IDs for auxiliary library list, active selection, import, delete, and status rows.
- The dictionary page consumes `DictionaryLibrarySnapshot` for base/extensions and `AuxiliaryTableLibrarySnapshot` for auxiliary tables.
- The Chinese-input auxiliary resource action becomes a navigation action to the dictionary page; runtime controls remain in the Chinese-input page.

- [ ] **Step 1: Add failing category and UI contract tests**

  Assert that the dictionary page contains base, extension, and auxiliary resource identifiers; the Chinese-input page contains runtime controls plus a navigation action but no second import implementation; and the labels distinguish `用户导入 · 兼容自然码/小鹤` from `Lingxi 内置 · 已审计来源`.

- [ ] **Step 2: Implement the dictionary page sections**

  Render the existing base and extension status rows unchanged. Add an auxiliary section with the installed resource list, current active marker, compatibility label, rule, counts, hash summary, import button, select action, delete action, and diagnostic label. Keep the three resource types separate in models and actions.

- [ ] **Step 3: Route import/select/delete through the catalog and bridge**

  Use a file chooser to read data, call `stageImport`, preview through `AuxiliaryBridge`, then commit and select only after success. On failure, leave the catalog and runtime unchanged. On delete, clear selection only after the catalog operation succeeds and publish the runtime unload.

- [ ] **Step 4: Replace the Chinese-input duplicate import control**

  Rename the existing `导入辅助码表…` action to `管理辅助词库` and navigate to `PreferencesCategory.dictionary`. Keep trigger, enable, annotation, and keep-empty controls in place. Refresh the runtime status with the active auxiliary library display name.

- [ ] **Step 5: Run macOS UI and bridge tests and commit**

  Run the focused Swift tests for preferences category identifiers, configuration persistence, auxiliary catalog, and runtime bridge. Commit with:

  ```sh
  git add apple/macos
  git commit -m "feat(macos): add auxiliary library to dictionary settings"
  ```

### Task 6: Put the auxiliary catalog in the iOS Dictionary settings page

**Files:**
- Modify: `apple/ios/LingxiApp/SettingsCategory.swift`
- Modify: `apple/ios/LingxiApp/SettingsCategoryViewController.swift`
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/LingxiApp/AuxiliarySettingsViewController.swift`
- Modify: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`
- Modify: `apple/ios/Tests/LingxiIOSKeyboardTests/KeyboardLifecycleTests.swift`
- Modify: `apple/ios/Tests/LingxiIOSSharedTests/IOSAuxiliaryTests.swift`

**Interfaces:**
- `SettingsCategory.dictionary.itemIDs` gains the auxiliary catalog rows and keeps base/extension dictionary status rows.
- `SettingsItemDispositionRegistry` marks catalog management as a main-App runtime control; the keyboard extension remains read-only.
- `SettingsCategoryViewController` renders three separate sections and delegates catalog changes to `SettingsModel`.

- [ ] **Step 1: Add failing settings tests**

  Assert that the iOS dictionary page lists base, extension, and auxiliary rows; an imported table can be previewed and selected by the main App; the keyboard extension cannot mutate the catalog; the auxiliary settings page no longer owns a second import path; and missing resources expose a diagnostic while L1 still commits.

- [ ] **Step 2: Implement the iOS dictionary page**

  Add the auxiliary resource rows, active-table selection, import button, deletion action, and status text to `SettingsCategoryViewController`. Keep the UI dynamic-type and accessibility identifiers consistent with existing settings rows.

- [ ] **Step 3: Make the main App the only mutating owner**

  Route file selection and import through `SettingsModel` and `AppGroupStore`. The keyboard extension reads the selected manifest/table during activation and reports a diagnostic when the resource is unavailable; it does not present a file picker or mutate shared files.

- [ ] **Step 4: Keep Chinese-input auxiliary controls focused**

  Retain the existing runtime controls in `AuxiliarySettingsViewController`, replace its import action with a link/action to the Dictionary page, and show the active auxiliary table name supplied by `SettingsModel`.

- [ ] **Step 5: Run focused iOS app/shared/keyboard tests and commit**

  ```sh
  swift test --filter 'SettingsTests|IOSAuxiliaryTests|KeyboardLifecycleTests|IOSAuxiliaryTableLibraryTests'
  git add apple/ios
  git commit -m "feat(ios): add auxiliary library to dictionary settings"
  ```

### Task 7: Remove duplicate path assumptions and complete integration validation

**Files:**
- Modify: `apple/macos/Sources/RustHostBridge/AuxiliaryBridge.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Modify: `apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSAuxiliarySettings.swift`
- Modify: `apple/macos/Sources/HostSupport/AuxiliaryCodeSettings.swift`
- Modify: `apple/ios/Scripts/ios_dictionary_resources.py` if catalog/resource validation requires a new gate
- Modify: `apple/macos/Scripts/build-input-method.sh` and `apple/macos/Scripts/verify-navigation-bundle.sh` only where the catalog/resource manifest contract requires it
- Delete only obsolete duplicate fixtures/comments identified by the focused tests

**Interfaces:**
- One runtime application path per platform resolves `activeTableID` through the catalog and calls the existing Rust bridge.
- One Dictionary page owns auxiliary resource management; Chinese-input pages own only behavior settings.
- Bundle/resource gates validate `builtin-strokes` as `bundled_audited` and never expect Natural/Xiaohe files in the package.

- [ ] **Step 1: Search for stale path-based behavior**

  Run targeted searches for `tablePath`, `customFileName`, `aux-strokes.tsv`, `importAuxiliaryTable`, and `useBuiltinAuxiliaryTable`. Classify each occurrence as migration, bundled seed resolution, catalog ownership, test fixture, or obsolete duplicate.

- [ ] **Step 2: Remove obsolete duplicates and update diagnostics**

  Delete only code proven redundant by the catalog tests. Keep compatibility reads and the existing bundled filenames. Ensure diagnostics say whether the active resource is missing, invalid, not selected, or successfully loaded.

- [ ] **Step 3: Run focused cross-platform validation**

  Run the Python auxiliary tools, guarded Rust auxiliary/FFI tests, macOS focused Swift tests, iOS focused Swift tests, and `git diff --check`. Expected: all targeted suites pass, no unlicensed table data appears in the diff, and the settings-page tests show the three resource categories.

- [ ] **Step 4: Run required broader checks**

  From the affected package directories, run the prescribed `bun typecheck`/Swift package checks where applicable, then run `bun run check` from the repository root. Run the existing macOS/iOS resource packaging gates with synthetic fixtures only. Do not claim the full macOS package is green if the known secure-input host precondition remains true.

- [ ] **Step 5: Perform final diff and provenance review**

  Confirm the worktree contains only the approved design, plan, implementation, tests, and generated/ignored local resources; no complete Natural/Xiaohe table, GPL table, or copied reference-project fixture is tracked. Review configuration migration and L1 fallback manually.

- [ ] **Step 6: Commit the integration cleanup**

  ```sh
  git add apple core docs/superpowers
  git commit -m "refactor(auxiliary): unify table resource management"
  ```

## Execution Notes

Tasks 1–4 establish the resource contract, platform catalogs, and runtime invariants. Tasks 5 and 6 can be implemented independently after their corresponding catalog tasks, but both must preserve the same dictionary-page semantics. Task 7 is the final cleanup and validation gate.

If a task reveals that full YAML import, multiple active tables, a public FFI metadata ABI, or bundled Natural/Xiaohe data is required, stop and return to the approved design before expanding scope.
