# Dictionary Distribution Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver independently published official dictionaries, first-run download, update discovery and optional background updates without network work on the input path.

**Architecture:** Add a Foundation/CryptoKit distribution module shared by macOS and iOS, with a matching Windows platform adapter consuming the same versioned JSON contract and fixtures. Platform hosts own download lifecycles and resource switching; Rust engine/FFI continue receiving local paths. Data generation and publishing run independently of App builds, using a separate-repository template and validated release artifacts.

**Tech Stack:** Swift 6.4 / Swift Testing, Python 3 unittest, Rust / serde / sha2 / HTTPS client, AppKit, UIKit, existing NSH desktop bridge, GitHub Actions/Release artifacts.

**Spec:** `docs/superpowers/specs/2026-11-13-dictionary-distribution-design.md` (approved for implementation by user on 2026-11-13).

## Global Constraints

- All installed dictionary files and their settings live under the parent of the platform's existing `config.json`, in `dict/`. macOS uses `~/Library/Application Support/Lingxi/dict/`; Windows `%APPDATA%/Lingxi/dict/`; Linux `$XDG_CONFIG_HOME/lingxi/dict/` (fallback `~/.config/lingxi/dict/`); iOS its App Group configuration root; Android its app-private `Context.filesDir` configuration root. Linux and Android have no host targets in this repository yet: document and preserve their contract, do not fabricate integrations. `dict/base/`, `dict/extensions/`, `dict/auxiliary/` each separate `official/<release-id>/` from `imported/<import-id>/`. Completed manifests/licenses, update state and previous versions are included when copying the configuration directory; installed references are relative and must resolve after a directory move without the original machine paths or network.
- First-run host initialization automatically downloads; the installer does not download dictionaries.
- No base/domain/auxiliary/seed or lexical sidecars in final App bundles; generation tools remain independent from App compilation.
- Existing clients without the update service need one transitional App upgrade. No remote retrofit claims.
- Default proposal approved by start instruction: automatic checks enabled, reminder mode; opt-in automatic install. Successful checks expire after 24 hours; desktop jitter 0–2 hours; failures back off 5 minutes, 30 minutes, 2 hours, then 24 hours; respect HTTP 429 Retry-After.
- Downloads stage, verify length/SHA-256/schema/dependencies and initialize before activation. Preserve current and previous usable installations, user imports and selection. Never switch during active composition.
- iOS host downloads into App Group; keyboard extension never fetches resources. No promise of perpetual iOS background checks.
- Core sees only local resources. Platform networking, roots, lifecycle and publication permissions stay outside core engine targets.
- Tests run from package directories. All Cargo commands use `apple/Scripts/cargo-guarded.sh`. Do not run generic Bun checks: this is a Swift/Rust/Python repository, not the unrelated opencode packages.
- Repository uses main and has no origin/dev; isolated branch `dictionary-updates` is based on approved-design main at d718b651.
- Do not create/publish external repositories, upload resources or push without the necessary authorization. Local publication templates and artifact verification are in scope.

## Review Focus

- A channel can be unchanged (304) while local state changes; cached manifest still needs compatibility and withdrawal evaluation (Task 2).
- Interrupted downloads, corrupt sidecars or an invalid new base must not replace a working installation (Tasks 1–3).
- Manual rollback must stop automatic reinstallation of the same release, and ignored updates must not hide withdrawal warnings (Tasks 2–3).
- A missing production channel or missing first-run resources must show initialization failure, never create an empty engine or claim readiness (Tasks 3–5).
- Multiple input contexts and iOS processes may still hold old resources: activate at a safe boundary and defer deletion, rather than deleting mapped files (Tasks 3–5).

---

### Task 1: Distribution contract and independent data release tooling

**Files:**
- Create: `distribution/schema/channel.schema.json`, `distribution/schema/manifest.schema.json`
- Create: `distribution/fixtures/`, `distribution/release.py`, `distribution/test_release.py`
- Create: `distribution/repository/README.md`, `distribution/repository/.github/workflows/release.yml`
- Modify: `.github/workflows/ci.yml` (protocol/tool checks only)

**Interfaces:**
- Channel JSON: `schema_version`, `releases` containing `release_id`, `manifest_url`, `manifest_sha256`, `capabilities`, and `withdrawn_release_ids`.
- Manifest JSON: `schema_version`, `release_id`, `capabilities`, `default_resource_ids`, `resources` with `id`, `kind`, `version`, `format_version`, `url`, `filename`, `byte_length`, `sha256`, `dependencies`.
- `build_release(source: Path, output: Path, release_id: str, base_url: str) -> dict`: produce a complete validated immutable release directory from canonical data outputs, including notices and runtime lexical sidecars.
- CLI `python3 release.py build|verify|channel`: deterministic artifact creation, download/disk verification and compatible-channel promotion. No default upload operation.

- [ ] **Step 1:** Add failing unittest cases `test_build_release_includes_runtime_dependencies`, `test_corruption_is_rejected`, `test_missing_license_is_rejected`, `test_published_output_is_not_overwritten`, `test_channel_preserves_other_compatibility_series`, `test_paths_cannot_escape_release`.
- [ ] **Step 2:** Run `cd distribution && python3 -m unittest -v`; expect import/missing implementation failure.
- [ ] **Step 3:** Implement schema, golden fixtures and CLI. Keep resource IDs stable; derive hashes and sizes from actual files, not metadata guesses. Record fixed source/tool revision. Reuse existing generation commands from a pinned app-tool revision in the independent repo workflow; no duplicate generator implementation.
- [ ] **Step 4:** Add draft upload → authenticated draft verification → public publish → anonymous URL verification → stable-pointer promotion workflow. Production repository/channel are explicit release configuration, never fabricated endpoints.
- [ ] **Step 5:** Run unittest and CLI round-trip on synthetic licensed resources. Check CI YAML and ensure App builds do not depend on the data workflow. Commit `feat: add independent dictionary release tooling`.

### Task 2: Shared Apple protocol, installation and update policy

**Files:**
- Modify: `apple/shared/Package.swift`
- Create: `apple/shared/Sources/LingxiDictionaryDistribution/DictionaryCatalog.swift`
- Create: `apple/shared/Sources/LingxiDictionaryDistribution/DictionaryInstallation.swift`
- Create: `apple/shared/Sources/LingxiDictionaryDistribution/DictionaryUpdatePolicy.swift`
- Create: `apple/shared/Sources/LingxiDictionaryDistribution/DictionaryUpdateService.swift`
- Create: `apple/shared/Tests/LingxiDictionaryDistributionTests/` (catalog, installation, policy, local HTTP integration fixtures)

**Interfaces:**
- `DictionaryCatalog`, `DictionaryRelease`, `DictionaryResource`: Codable/Sendable wire types for Task 1 schema.
- `DictionaryInstallation(root: URL)`: read active/previous installed manifests and validated local resource paths; stage then commit entire resource sets using atomic records; rollback preserves last explicitly rejected release ID.
- `DictionaryUpdatePolicy`: Codable persistent settings and timestamps; `shouldCheck(at:manual:) -> Bool`, success/failure scheduling and ignored-release handling.
- `DictionaryUpdateService` actor: `check(manual: Bool) async`, `installAvailable() async`, `rollback() async`, `snapshot() -> DictionaryUpdateSnapshot`; injectable URLSession and resource validator boundary, production HTTPS only (loopback HTTP accepted for local integration tests).
- Snapshot records check/download/install/waiting/active/error states and actual version/path references. Installed manifest paths are the only activation handoff; no engine objects inside the shared module.

- [ ] **Step 1:** Add failing tests decoding the Task 1 golden fixtures and rejecting unsupported schema, duplicate/unsafe IDs, incompatible capabilities, missing dependencies and changed hashes for immutable IDs.
- [ ] **Step 2:** Add failing real-filesystem installation tests: corrupted dependent file leaves active unchanged, interrupted staging ignored, previous version available, rollback persists blocked release, paths and symlinks rejected. Add an offline whole-configuration-directory copy/move test, delete the original root and verify installed resources resolve from the new root.
- [ ] **Step 3:** Add failing policy tests with fixed Date values: 24h success expiry, 5m/30m/2h/24h failure backoff, manual check and Retry-After, ignore-specific-version, withdrawal priority, automatic-check disable. Run `cd apple/shared && swift test --filter Dictionary`; expect missing symbols/failing assertions.
- [ ] **Step 4:** Implement protocol/installation/policy using Foundation and streaming CryptoKit file hashes. Download files to disk using URLSession download APIs, not one huge in-memory Data.
- [ ] **Step 5:** Add local HTTP integration fixture to test initial check → download → install → 304, malformed manifest, interrupted/invalid file and missing configured endpoint. Persist successful check only after valid protocol handling. Add cancellation and concurrent-request coalescing tests.
- [ ] **Step 6:** Run `cd apple/shared && swift test`; all baseline and new tests pass. Commit `feat(apple): add shared dictionary update service`.

### Task 3: macOS lifecycle, first-run UI, loading and safe activation

**Files:**
- Modify: `apple/macos/Package.swift`
- Modify: `apple/macos/Sources/MacInputMethodApp/MacInputMethodApp.swift`
- Modify: `apple/macos/Sources/RustHostBridge/HostConfig.swift`
- Modify: `apple/macos/Sources/HostSupport/DictionaryLibrary.swift`, `AuxiliaryTableLibrary.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift`, `PreferencesWindowController.swift`
- Create: `apple/macos/Sources/HostSupport/DictionaryDistributionCoordinator.swift`
- Add focused tests in `apple/macos/Tests/HostSupportTests/` and `apple/macos/Tests/BridgeTests/`.

**Interfaces:**
- Process-scoped `DictionaryDistributionCoordinator` on MainActor wraps Task 2 service, exposes presentation state/settings/actions, and schedules desktop checks. One coordinator per host, never one per input context.
- HostConfig resolves official paths from installed active resources before legacy imported paths; UI-selected base/domain preferences remain authoritative.
- InputController observes installed version identity only at engine initialization or when composition is empty; successful candidate engine initialization precedes replacing the old engine.

- [ ] **Step 1:** Add failing host resolution tests for a downloaded release without bundled resources, legacy local migration, disabled official domain, user-selected imported base and missing first-run resources. Imported dictionaries formerly referenced outside the config root must be copied into its imports directory and stored as relative references; keep the user's original file.
- [ ] **Step 2:** Add coordinator tests with a temporary installed resource tree: downloaded version stays pending during composition, failed initialization retains old paths, manual rollback does not auto reinstall.
- [ ] **Step 3:** Implement lifecycle startup/foreground timer and a nonmodal initialization/update panel in existing preferences infrastructure. Display progress/errors/check time/versions; wire check/download/automatic-check/reminder/auto-update/ignore/rollback actions. Missing channel produces actionable service-unavailable state, not a fake URL.
- [ ] **Step 4:** Make auxiliary catalogs recognize official downloaded provenance while preserving audited-license gate, stable `builtin-strokes` and user imports. Resolve english/emoji sidecars from the installed directory.
- [ ] **Step 5:** Run pure Swift package tests with repository canonical package invocation; then targeted FFI integration after guarded Rust archive is available. Build App executable without bundling dictionaries. Commit `feat(macos): initialize and update downloaded dictionaries`.

### Task 4: iOS App Group installation and foreground update UI

**Files:**
- Modify: `apple/ios/Package.swift`, Xcode package references if required
- Modify: `apple/ios/Sources/LingxiIOSShared/AppGroupStore.swift`, `IOSAuxiliaryTableLibrary.swift`
- Modify: `apple/ios/LingxiApp/LingxiAppDelegate.swift`, `SettingsModel.swift`, `SettingsCategory.swift`, `SettingsCategoryViewController.swift`
- Modify keyboard engine initialization only where resource path refresh is required.
- Add tests in `apple/ios/Tests/LingxiIOSSharedTests/` and `apple/ios/Tests/LingxiIOSAppTests/`.

**Interfaces:**
- `IOSResourcePaths` consumes Task 2 installation under App Group `resources/`; `forSettingsApp` and keyboard use the same active completed version.
- Host model wraps the same service/settings/snapshot as macOS, triggers checks on foreground and initial setup. Keyboard has no network service.

- [ ] **Step 1:** Add failing tests for App Group downloaded base/domain/sidecars without extension bundle, incomplete installation, preserved learning-unavailable fallback, user auxiliary imports and official downloaded strokes.
- [ ] **Step 2:** Implement host foreground initialization/check actions and dictionary page progress/settings. Add pending initialization rather than empty engine on keyboard resource absence.
- [ ] **Step 3:** Verify active version adoption at next safe keyboard initialization; no network work or timer in extension and no reliance on Full Access permission for host download.
- [ ] **Step 4:** Run `cd apple/ios && swift test` focused pure groups, host app tests via existing test tooling, then unsigned simulator build when resource scripts are migrated. Report device-signing lane only if signing credentials exist. Commit `feat(ios): load independently installed shared dictionaries`.

### Task 5: Windows update adapter and desktop controls

**Files:**
- Modify: `platform-only/windows/Cargo.toml`, `src/lib.rs`, `src/resources.rs`, `src/desktop.rs`
- Create: `platform-only/windows/src/distribution.rs`, `tests/distribution.rs`
- Modify: `nsh/desktop/src/lib.rs`, `native.ts`, `workbenchController.ts`, `Preferences.tsx` and matching existing tests.

**Interfaces:**
- Rust distribution adapter consumes Task 1 protocol and validates Task 1 fixtures, installation layout and update policy matching Task 2.
- Desktop bridge exposes update snapshot and explicit check/install/rollback/settings commands. Network and hashing run off the UI/input thread; native host recreation happens at empty composition boundary and retains working old host on failure.

- [ ] **Step 1:** Add failing platform tests for fixture compatibility, active/previous transaction, corrupt dependency and missing first-run resources. Use local HTTP server for real transfer tests rather than fake downloaded success.
- [ ] **Step 2:** Implement HTTPS transfer and desktop scheduling with existing Windows app data root, persistent check state and per-host request coalescing. Keep Windows-only lifecycle out of shared Rust engine.
- [ ] **Step 3:** Expose initialization and update controls in existing desktop preferences and keep user selections unchanged across version switch.
- [ ] **Step 4:** Run guarded Cargo tests from the Windows platform package; type/test NSH code with its package commands. Real Windows build/runtime is a platform validation gate, never claimed from macOS-only test output. Commit `feat(windows): support independently updated dictionaries`.

### Task 6: Remove build-time dictionary packaging and update governance

**Files:**
- Modify: `apple/macos/Scripts/build-input-method.sh`, `test-build-install-gates.sh`
- Modify: `apple/ios/Scripts/prepare-ios-resources.sh`, `ios_dictionary_resources.py`, `check-ios-inputs.py`, `build-ios.sh` and resource references in Xcode project
- Modify: `nsh/desktop/scripts/stage-resources.ps1`, `build-windows.ps1`
- Modify: `CLAUDE.md`, `AGENTS.md`, `docs/architecture/platform-boundary.md` and superseded distribution contract status
- Add/update tooling tests under platform test directories.

**Interfaces:**
- App build contains executable/UI/configured channel only. Complete dictionaries are release CI inputs and runtime installed resources, not generated App build inputs.
- Existing explicit local-resource injection remains available for integration tests only and does not become production fallback bundling.

- [ ] **Step 1:** Add failing packaging/tooling tests for no base/domain/seed/auxiliary/english/emoji/lexical manifest in bundle; code builds without `core/data/out`; remove resource provenance gates tied to bundle bytes and replace them with installed-resource gates.
- [ ] **Step 2:** Remove staging/copy/generation prerequisites without deleting canonical local dictionaries or user data. Migrate script options and usage copy so obsolete flags cannot silently bundle data.
- [ ] **Step 3:** Update both governance entrypoints and link approved spec; preserve minimum-one-base, multiple-extension and audited auxiliary rules. Mark old embed-in-bundle rules superseded.
- [ ] **Step 4:** Run distribution Python tests, shared Swift tests, affected Apple pure/FFI tests and tooling gates, guarded Rust tests, supported build lanes and `git diff --check`. Record unavailable platform/signing validations honestly.
- [ ] **Step 5:** Perform complete local release → first install → unchanged/304 → update/reminder/auto → interrupted update → rollback exercise using synthetic or verified local data. Production URL/repository remains a deployment prerequisite until authorized and verified.
- [ ] **Step 6:** Request an independent whole-branch review via Pi, address concrete findings, then commit `refactor: remove bundled dictionary resources`. Do not push/merge/release without required authorization.

## Execution and current evidence

- Native execution in this session; user already authorized implementation. Keep going through the plan without another process-choice approval. Independent final review will use Pi, no model CLI.
- Worktree: `/Volumes/TBU/Workspace/Lingxi/.worktrees/dictionary-updates`, branch `dictionary-updates`.
- Baseline: `swift test --package-path .worktrees/dictionary-updates/apple/shared` passed (19 Swift Testing tests across 4 suites; no XCTest failures).
- External deployment, actual GitHub repository/official channel and real device/Windows validation remain concrete delivery gates; build local reviewable artifacts before requesting missing authorization.
- Local implementation result (2026-11-14): all six implementation tasks have been delivered locally. The execution ledger records per-task commits and checks; the procedural checklists above preserve the original plan. See [final validation and limitations](../../reviews/2026-11-14-dictionary-distribution-validation.md). Three independent Pi specialist reviews completed and their confirmed findings were fixed; whole-branch review attempts timed out, so no exhaustive independent approval is claimed.
