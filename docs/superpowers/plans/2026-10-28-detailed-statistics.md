# Detailed Statistics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the placeholder macOS statistics page with persistent usage, English vocabulary, and A1–C2 summaries driven by real Lingxi events.

**Architecture:** A new independent Rust `statistics` crate owns typed aggregation and durable TSV storage. Engine commit metadata flows through the existing serial FFI Host and `RustHostBridge`; macOS injects local calendar boundaries and renders typed snapshots in AppKit.

**Tech Stack:** Rust, Swift, AppKit (`NSStackView`, `NSGridView`, `NSScrollView`), existing C FFI, TSV, CEFR-J/Octanove level data.

**Spec:** `docs/superpowers/specs/2026-10-28-detailed-statistics-design.md`

## Global Constraints

- Work only in branch `detailed-stats` at `/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats`; never modify `main`.
- Reference qingjian design and licensed data only; do not copy its implementation code or add a dependency on it.
- Count real commits and actually displayed English candidates; preview, hidden candidates, and unavailable CEFR data must not become fake statistics.
- Safe input, privacy mode, per-app disable, and paused learning stop recording through the existing global `set_learning_enabled` gate.
- Keep L1 independent: statistics load/write failure must not prevent Host creation or input.
- Do not add a clock, thread, lock, or async runtime to Rust statistics; macOS supplies local dates and existing `persist` performs I/O.
- Do not run tests from repository root. Run Cargo commands from the owning crate directory and Swift commands from `apple/macos`.
- Parallel lines must own disjoint files. Before either line invokes Cargo, check `MemAvailable`; if below 4 GiB, wait rather than start another build.
- Remove superseded placeholder code and dead APIs before the final commit.

## Review Focus

- Midnight/week boundaries: injected dates, not uptime or UTC, determine today, rolling 7 days, and this week; pinned by Tasks 1 and 4.
- Repeated frame publication/layout: one commit or `(generation, word)` display records once; pinned by Tasks 3, 4, and 5A.
- Mixed text and unusual words: Han characters, multiple Chinese segments, apostrophes/hyphens, digits, and non-ASCII text follow one Rust tokenizer; pinned by Tasks 1 and 3.
- Full/corrupt/unwritable storage: memory remains usable, dirty data survives failed persist, and compact never partially replaces valid data; pinned by Task 2.
- Missing or improperly attributed level data: CEFR rows report unavailable and release bundles fail closed; pinned by Tasks 1 and 5A.

---

### Task 1: Statistics Types, Aggregation, and CEFR

**Files:**
- Create: `core/crates/statistics/Cargo.toml`
- Create: `core/crates/statistics/src/lib.rs`
- Create: `core/crates/statistics/src/types.rs`
- Create: `core/crates/statistics/src/levels.rs`
- Test: `core/crates/statistics/src/types.rs` and `core/crates/statistics/src/levels.rs`

**Interfaces:**
- Produces: `DayKey`, `StatisticsDate { today, rolling_week_start, current_week_start }`.
- Produces: `Usage { hanzi, chinese_words, english_words, commits }` and saturating `Usage::add_assign`.
- Produces: `EnglishCommitKind::{Candidate, Direct}`, `EnglishCommit`, `UsageDelta { usage, english }`.
- Produces: `UsageDelta::from_text(text: &str, english_kind: EnglishCommitKind) -> UsageDelta` for direct host text.
- Produces: `UsageSummary`, `VocabularySummary`, `VocabularyLevel`, `StatisticsSummary`.
- Produces: `LevelTable::parse(&str) -> Result<LevelTable, StatisticsError>` with exactly levels A1–C2 and duplicate words assigned to the lowest level.
- Later tasks consume these exact names; no engine or FFI dependency is allowed in this crate.

- [ ] **Step 1: Write failing aggregation tests**

Test `20261028` with two Chinese segments, `don't`, `state-of-the-art`, `123`, mixed Han/ASCII, and empty text. Assert Han count, one Chinese word per direct Han run, English tokenization, `commits == 1` only for nonempty commits, saturating addition, rolling 7-day inclusion, active days, first day, seen/familiar at 3, committed/used, and Monday-based `new_this_week` supplied by `StatisticsDate`.

- [ ] **Step 2: Write failing CEFR tests**

Parse a fixture containing A1–C2, duplicate words, malformed rows, and invalid levels. Assert six rows, lowest-level duplicate handling, invalid data rejection, and `levels_available == false` when no table is installed rather than six fake zero-total rows.

- [ ] **Step 3: Run tests and verify failure**

Run from `core/crates/statistics`: `cargo test -p statistics`  
Expected: compile failure because the new crate/types do not exist yet.

- [ ] **Step 4: Implement types and aggregation**

Use `BTreeMap<DayKey, Usage>` and `BTreeMap<String, VocabularyEntry>`; keep counters `u64`, normalize valid ASCII words to lowercase, and use saturating arithmetic. Implement `StatisticsStore::in_memory(levels: Option<LevelTable>)`, `record_usage`, `record_exposure`, `summary`, and `set_enabled` without file I/O.

- [ ] **Step 5: Run focused tests**

Run: `cargo test -p statistics`  
Expected: all aggregation and level tests PASS.

- [ ] **Step 6: Commit**

```bash
git add core/crates/statistics Cargo.toml Cargo.lock
git commit -m "feat(core): add typed usage and vocabulary aggregation"
```

### Task 2: Durable Journals and Atomic Compaction

**Files:**
- Create: `core/crates/statistics/src/storage.rs`
- Modify: `core/crates/statistics/src/lib.rs`
- Modify: `core/crates/statistics/Cargo.toml`
- Test: `core/crates/statistics/src/storage.rs`

**Interfaces:**
- Consumes: all Task 1 types.
- Produces: `StatisticsStore::open(directory: &Path, levels_path: Option<&Path>) -> StatisticsStore`.
- Produces: `persist(&mut self) -> io::Result<()>` and `persistence_available() -> bool`.
- Files: `usage-v1.tsv` contains day delta rows; `english-vocabulary-v1.tsv` contains full snapshots of dirty words, last row wins.

- [ ] **Step 1: Write failing reload and failure tests**

Cover missing files, repeated day deltas, last vocabulary snapshot, malformed lines, restart recovery, failed append retaining dirty data, and threshold compaction. Assert an interrupted temp file never replaces the destination and a failed persist does not clear in-memory counts.

- [ ] **Step 2: Run tests and verify failure**

Run from `core/crates/statistics`: `cargo test -p statistics storage`  
Expected: FAIL because `open` and durable `persist` are absent.

- [ ] **Step 3: Implement append and atomic compact**

Track pending usage by day and dirty vocabulary words. Append only at `persist`; compact usage above 2,000 lines and vocabulary above 4,000 lines using a same-directory temporary file, flush, and rename. Parse strictly at the file boundary, preserve valid memory state, and never perform I/O from exposure recording.

- [ ] **Step 4: Run crate tests**

Run: `cargo test -p statistics`  
Expected: all tests PASS.

- [ ] **Step 5: Commit**

```bash
git add core/crates/statistics Cargo.lock
git commit -m "feat(core): persist usage and vocabulary journals"
```

### Task 3: Engine Commit Usage Metadata

**Files:**
- Modify: `core/crates/engine/Cargo.toml`
- Modify: `core/crates/engine/src/types.rs`
- Modify: `core/crates/engine/src/engine/learning.rs`
- Modify: `core/crates/engine/src/engine.rs`
- Modify: `core/crates/engine/src/engine/preview.rs`
- Test: existing engine commit/enter/preview tests plus focused new tests in those modules

**Interfaces:**
- Consumes: `statistics::{Usage, UsageDelta, EnglishCommit, EnglishCommitKind}`.
- Produces: Rust-only `Frame.usage: Option<UsageDelta>`; `None` means no host commit.
- Produces: one delta for candidate, multi-segment, Raw Enter, and confirmed AI commit paths.

- [ ] **Step 1: Write failing commit metadata tests**

Assert selected Chinese candidates count segments rather than Han runs, English candidates produce `Candidate`, Raw Enter produces `Direct`, multi-segment commits preserve segment counts, empty/preview frames have no delta, and host-failed AI confirmation produces no commit usage.

- [ ] **Step 2: Run tests and verify failure**

Run from `core/crates/engine`: `cargo test -p engine usage`  
Expected: FAIL because `Frame.usage` and delta construction are absent.

- [ ] **Step 3: Construct deltas at authoritative commit boundaries**

Build usage from `Commit.segments` in `finish_commit`; explicitly construct Raw delta in `enter`; carry it through AI `confirm_commit` only after host receipt success. Do not record files or dates in Engine and do not add statistics to preview frames.

- [ ] **Step 4: Run engine tests**

Run: `cargo test -p engine`  
Expected: all engine tests PASS with no duplicate or missing usage metadata.

- [ ] **Step 5: Commit**

```bash
git add core/crates/engine Cargo.lock
git commit -m "feat(core): attach usage metadata to committed frames"
```

### Task 4: FFI Host, Typed Snapshots, Bridge, and Local Dates

**Files:**
- Modify: `core/crates/ffi/Cargo.toml`
- Modify: `core/crates/ffi/src/abi.rs`
- Modify: `core/crates/ffi/src/host.rs`
- Modify: `apple/macos/Sources/RustHostBridge/RustHostBridge.swift`
- Create: `apple/macos/Sources/RustHostBridge/StatisticsSnapshot.swift`
- Create: `apple/macos/Sources/RustHostBridge/StatisticsDate.swift`
- Test: `core/crates/ffi/src/host.rs` statistics tests
- Test: `apple/macos/Tests/BridgeTests/StatisticsTests.swift`

**Interfaces:**
- Produces C ABI: `lx_host_set_statistics_day`, `lx_host_record_english_exposure`, `lx_host_record_text_commit`, `lx_host_statistics`.
- Produces versioned fixed-layout `LxStatisticsSummary` with nested usage, vocabulary, six levels, `available`, and `levels_available`.
- Produces Swift: `StatisticsSnapshot`, `UsageSnapshot`, `VocabularySnapshot`, `StatisticsDate.now(calendar:date:)`.
- Bridge methods mirror the four C operations; `recordTextCommit` accepts `EnglishCommitKind` for direct text classification.
- Existing `lx_host_persist` also persists statistics; `lx_host_set_learning_enabled` gates statistics and Engine learning together.

- [ ] **Step 1: Write failing FFI and date tests**

Test ABI size/version/null handling, `u64` saturation, disabled gate, one `publish_frame` consumption, direct text, exposure, persist/reload, and unavailable storage. Swift tests pin local `yyyyMMdd`, today-minus-6, Monday week start, month/year transitions, and snapshot conversion.

- [ ] **Step 2: Run tests and verify failure**

Run from `core/crates/ffi`: `cargo test -p ffi statistics`  
Run from `apple/macos`: `swift test --filter StatisticsTests`  
Expected: FAIL because statistics ABI/bridge/date types are absent.

- [ ] **Step 3: Implement Host and ABI wiring**

Create `StatisticsStore` beside the existing learner using `learn_dir`; load optional `levels-en.tsv` beside `english_path` without bumping `LxHostConfig`. Record `Frame.usage` in `publish_frame` only when globally enabled. Keep all public layouts `#[repr(C)]` with fixed-width integers and explicit size/version.

- [ ] **Step 4: Implement typed Swift bridge and calendar values**

Extend `HostBackend`, real backend, and serial `RustHostBridge`; return owned Swift snapshots. Use Gregorian local calendar with `firstWeekday = 2`; never derive dates from `nowMs`.

- [ ] **Step 5: Run focused tests**

Run from `core/crates/ffi`: `cargo test -p ffi`  
Run from `apple/macos`: `swift test --filter StatisticsTests`  
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add core/crates/ffi apple/macos/Sources/RustHostBridge apple/macos/Tests/BridgeTests/StatisticsTests.swift Cargo.lock
git commit -m "feat(sdk): expose detailed statistics through host bridge"
```

### Task 5A: Real macOS Events and CEFR Bundle (Line A)

**Files:**
- Modify: `apple/macos/Sources/InputController/InputController.swift`
- Create: `core/data/levels/levels-en.tsv` from the licensed CEFR-J/Octanove dataset
- Create: `core/data/levels/NOTICE-levels-en.txt`
- Modify: `apple/macos/Scripts/build-input-method.sh`
- Modify: `apple/macos/Scripts/verify-navigation-bundle.sh`
- Modify: `apple/macos/Scripts/test-build-install-gates.sh`
- Test: `apple/macos/Tests/BridgeTests/StatisticsIntegrationTests.swift`
- Test: relevant bundle compatibility tests

**Interfaces:**
- Consumes: all Task 4 bridge/date APIs.
- Records: current day before engine processing, actual visible English candidates after successful panel presentation, and direct/candidate source for `commitGeneratedText`.
- Bundle contract: `Contents/Resources/levels-en.tsv` and `Contents/Resources/NOTICE-levels-en.txt` are required and hashed.

- [ ] **Step 1: Write failing integration and bundle tests**

Assert candidate commit is not re-recorded by direct text handling, Raw/direct English is `used`, an English candidate bypass path is `committed`, repeated layout of one generation does not increase exposure, privacy disable records nothing, and missing level resources fail bundle gates with attribution present in valid fixtures.

- [ ] **Step 2: Run tests and verify failure**

Run from `apple/macos`: `swift test --filter StatisticsIntegrationTests`  
Run: `apple/macos/Scripts/test-build-install-gates.sh`  
Expected: new assertions FAIL before event/resource wiring.

- [ ] **Step 3: Wire real events without changing input behavior**

Update the Host day before processing. Record only `CandidateItem.isEnglish` entries in the actually presented visible slice after panel show succeeds. Pass `.candidate` only at English candidate direct-selection call sites; all other generated text remains `.direct`. Install the Preferences statistics provider closure on the real bridge.

- [ ] **Step 4: Add licensed level resource and release gates**

Include complete CEFR-J 1.5 and Octanove 1.0 attribution and required license notices. Copy and hash both files in build/verify manifests; update fixtures and allowlists without weakening existing seed/English checks.

- [ ] **Step 5: Run integration and bundle tests**

Run from `apple/macos`: `swift test --filter StatisticsIntegrationTests`  
Run: `apple/macos/Scripts/test-build-install-gates.sh`  
Expected: PASS; a bundle lacking levels or NOTICE is rejected.

- [ ] **Step 6: Commit**

```bash
git add apple/macos/Sources/InputController apple/macos/Scripts apple/macos/Tests core/data/levels/levels-en.tsv core/data/levels/NOTICE-levels-en.txt
git commit -m "feat(macos): record real statistics and bundle CEFR levels"
```

### Task 5B: Complete AppKit Statistics Page (Line B, parallel with 5A)

**Files:**
- Create: `apple/macos/Sources/InputController/StatisticsPageView.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesCategories.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Create: `apple/macos/Tests/NavigationTests/StatisticsPageViewTests.swift`

**Interfaces:**
- Consumes: Task 4 immutable `StatisticsSnapshot` and real provider installed by Task 5A.
- Produces: `StatisticsPageView.render(snapshot:dataDirectory:footprint:)` used by `PreferencesWindowController`.
- Does not edit InputController, bridge, Rust, resources, or build scripts; these belong to Line A.

- [ ] **Step 1: Write failing rendering tests**

Use an explicitly labeled UI fixture snapshot to assert three usage rows, four columns, thousands separators, book equivalent, first/active days, five vocabulary totals, six CEFR rows, familiar threshold copy, empty state, unavailable storage, missing levels, and scrollability. Tests must not present fixtures as real captured user data.

- [ ] **Step 2: Run tests and verify failure**

Run from `apple/macos`: `swift test --filter StatisticsPageViewTests`  
Expected: FAIL because the production view does not exist.

- [ ] **Step 3: Implement the real AppKit component**

Build one scrollable production view with `NSStackView` sections and `NSGridView` tables, tabular numerals, localizable Chinese labels, accessibility identifiers, and deterministic empty/unavailable states. Keep the existing learning directory/footprint in a bottom “本机数据” section.

- [ ] **Step 4: Replace the placeholder page and refresh path**

Remove `statisticsUnavailable` and its unimplemented-statistics copy. Render `StatisticsPageView` in the existing page container and refresh on window open/category selection through the provider; never read TSV files in UI code. Add the CEFR-J/Octanove attribution to the existing About/license area without duplicating the bundled NOTICE.

- [ ] **Step 5: Run focused UI tests**

Run from `apple/macos`: `swift test --filter StatisticsPageViewTests`  
Expected: PASS at narrow and normal content widths, including the full six-level table.

- [ ] **Step 6: Commit after Line A merges or on the isolated Line B worktree**

```bash
git add apple/macos/Sources/InputController/StatisticsPageView.swift apple/macos/Sources/InputController/PreferencesCategories.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Tests/NavigationTests/StatisticsPageViewTests.swift
git commit -m "feat(macos): render detailed usage and vocabulary statistics"
```

### Task 6: Integrated Verification and Cleanup

**Files:**
- Modify only files with demonstrated integration failures.
- Modify: `docs/superpowers/specs/2026-10-28-detailed-statistics-design.md` status to implemented if all checks pass.

- [ ] **Step 1: Merge the two lines by dependency**

Integrate Task 5A before or with 5B, resolve only contract mismatches, and confirm there are no duplicate provider/date/counting implementations or superseded placeholder identifiers.

- [ ] **Step 2: Run Rust quality gates**

From each changed crate directory run its tests; from repository root run only non-test formatting/lint checks allowed by project policy: `cargo fmt --check` and `cargo clippy --workspace --all-targets --all-features -- -D warnings`. Expected: PASS with no warnings introduced.

- [ ] **Step 3: Run complete macOS verification**

From `apple/macos` run `swift test`, `swift build`, and `Scripts/test-build-install-gates.sh`. Expected: PASS; CEFR data and attribution are present in the verified bundle.

- [ ] **Step 4: Exercise the real page**

Build the real InputController → RustHostBridge → FFI → AppKit path with an isolated temporary statistics directory. Verify actual typed commits and visible English candidates appear after reopening Preferences; verify no values are hardcoded and no recording occurs under the privacy gate.

- [ ] **Step 5: Inspect and commit final integration**

Run `git diff --check`, inspect `git status --short` and the complete diff, remove dead code, and commit any integration fixes with `fix(macos): integrate detailed statistics verification`. Do not claim physical IMK/display timing was measured unless it actually was.
