# Task 4 independent review

Status: **Needs fixes**

Reviewed the Task 4 brief, diff `3513221..5e03a246916219a1223d9cc1a549665cf0328fb2`, and current Rust/Swift sources. The real `RustFFIBackend` and regenerated `lingxi_track_a.h` were treated as allowed integration files. No code was modified and no test suite was rerun.

## Findings (ordered by severity)

### Blocker 1 — `Frame.usage` is never consumed at the publication boundary

- **Evidence:** [`core/crates/ffi/src/host.rs:483-524`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:483) clones `engine_frame` at line 511, adjusts candidates, and passes it to `FrameStore::publish` at lines 516-523. There is no read of `engine_frame.usage` and no `StatisticsStore::record_usage` call.
- `Engine::handle` takes `pending_usage` into `Frame.usage` at [`core/crates/engine/src/engine.rs:371-397`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/engine/src/engine.rs:371), and the L2 token path does the same at [`core/crates/engine/src/engine/l2.rs:445-465`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/engine/src/engine/l2.rs:445). The host therefore drops the metadata without recording it.
- Normal candidate/Raw paths go through [`core/crates/ffi/src/host.rs:314-341`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:314), while projected L1 and L2/AI confirmation go through [`core/crates/ffi/src/host/l2_promotion.rs:271-293`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host/l2_promotion.rs:271). None consumes the delta. Preview/refresh publication correctly constructs a frame with no commit at [`core/crates/ffi/src/host.rs:526-534`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:526), but actual commits also record zero statistics.
- **Impact:** usage totals, active days, English candidate/direct vocabulary, and persistence remain empty for real host commits. The central exactly-once requirement is not implemented.
- **Fix:** consume the delta exactly once after a successful commit publication, before the metadata is dropped, in the common publication/commit path; preserve no-op behavior for preview, refresh, failed commits, and non-commit frames. Add integration tests for candidate, Raw, L2, AI confirmation, duplicate frame reads, and preview/refresh.

### Blocker 2 — Swift learning/privacy control is disconnected from Rust statistics

- **Evidence:** [`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:368-370`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:368) only assigns the local `learningEnabled` property. It never calls the existing C entry point [`core/crates/ffi/src/host.rs:1748-1763`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:1748), which correctly toggles both `Engine` and `StatisticsStore`.
- The local flag only suppresses `lx_host_persist` at [`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:191-197`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:191). It does not stop in-memory statistics recording, and it does not disable the Rust store.
- **Impact:** disabling learning/privacy through the real Swift bridge leaves the Rust statistics gate enabled. Actual commits and explicit direct/exposure calls can continue accumulating data while the UI believes learning is disabled.
- **Fix:** call `lx_host_set_learning_enabled` from `RustFFIBackend.setLearningEnabled`, map failures through the bridge error policy, and test that both ordinary frame usage and direct/exposure APIs stop recording while disabled.

### High 3 — CEFR resource is never supplied to the statistics store

- **Evidence:** host creation reads `english_path` for the engine at [`core/crates/ffi/src/host.rs:951-989`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:951), but initializes statistics with `StatisticsStore::open(dir, None)` or `StatisticsStore::in_memory(None)` at [`core/crates/ffi/src/host.rs:1017-1023`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:1017). `StatisticsStore::open` does support an optional levels path at [`core/crates/statistics/src/storage.rs:5-10`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/statistics/src/storage.rs:5), but it is always passed `None`.
- **Impact:** `levels_available` is always false and all six CEFR rows remain unavailable, even when the English resource and its adjacent `levels-en.tsv` exist. Missing levels should degrade to unavailable; present levels must actually be loaded.
- **Fix:** derive the optional `levels-en.tsv` path beside the configured English resource without changing `LxHostConfig` version, pass it to both persistent and in-memory store construction, and test present/missing resource behavior plus all six rows.

### High 4 — Swift typed snapshot discards most of the ABI contract

- **Evidence:** the C ABI carries today/recent-7-day/total usage, active days, first day, aggregate vocabulary, and six level rows in [`core/crates/ffi/src/abi.rs:63-108`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/abi.rs:63). Rust fills those fields at [`core/crates/ffi/src/host.rs:2324-2372`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2324).
- `RustFFIBackend.statistics()` maps only `raw.usage.total` and aggregate vocabulary at [`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:180-188`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:180). `StatisticsSnapshot`, `UsageSnapshot`, and `VocabularySnapshot` contain no today/recent/active/first-day fields and no CEFR rows at [`apple/macos/Sources/RustHostBridge/StatisticsSnapshot.swift:3-18`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridge/StatisticsSnapshot.swift:3).
- **Impact:** the real typed bridge cannot expose detailed statistics required by the brief; values are silently lost after the C call. `levelsAvailable` is preserved only as a flag, with no rows to display.
- **Fix:** model and decode every ABI field into immutable Swift value types, including six ordered levels, and add conversion tests with nonzero sentinel values for each field.

### High 5 — `StatisticsDate` does not use the caller’s local calendar/time zone

- **Evidence:** [`apple/macos/Sources/RustHostBridge/StatisticsDate.swift:7-17`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridge/StatisticsDate.swift:7) accepts `calendar original` but immediately replaces it with `Calendar(identifier: .gregorian)` at line 8. A caller-provided local time zone is therefore ignored; dates near UTC midnight can be assigned to the wrong local day.
- The civil-date arithmetic itself gives the expected 2027-01-04 / 2026-12-29 / Monday result in the single test, but that test does not cover timezone or other month/year/Monday boundaries.
- **Fix:** copy the supplied calendar, set Gregorian identifier and `firstWeekday = 2` while retaining the intended local time zone, then test dates around midnight, month/year boundaries, and Monday/Sunday transitions.

### High 6 — Date state accepts malformed day keys and begins life at day zero

- **Evidence:** [`core/crates/ffi/src/host.rs:2186-2200`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2186) rejects only zero. `statistics_windows` decomposes arbitrary values at [`core/crates/ffi/src/host.rs:2203-2235`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2203) without validating month/day ranges. `statistics_day` is initialized to `0` at [`core/crates/ffi/src/host.rs:1017-1023`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:1017), and statistics queries call `statistics_windows(inner.statistics_day)` at [`core/crates/ffi/src/host.rs:2324-2328`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2324).
- **Impact:** callers can record/query under invalid dates such as `20241399`; if the required date injection has not happened yet, a host can operate with day `0` and produce nonsensical windows. This also pollutes active-day/first-day persistence if recording occurs before the first date update.
- **Fix:** validate Gregorian `yyyyMMdd` including month lengths/leap years, and make statistics recording/query return an explicit unavailable/not-initialized status until a valid day is installed (or establish a valid date before any event can reach the host).

### Medium 7 — `read_text` forges a `'static` lifetime across the FFI boundary

- **Evidence:** [`core/crates/ffi/src/host.rs:2237-2245`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2237) returns `Result<&'static str, LxStatus>` from a caller-owned `LxBytes` pointer. The current callers consume the string synchronously, so this did not appear to retain the pointer, but the signature asserts a lifetime the ABI cannot guarantee and makes future accidental storage/use-after-return possible.
- **Fix:** return a borrow tied to the function scope (for example `Result<&str, LxStatus>` with the unsafe conversion contained in the caller) or use an owned `String` when crossing helper boundaries.

## What is present and what the evidence supports

- **ABI shape:** `LxUsageCounts`, `LxUsageSummary`, `LxVocabularyLevel`, `LxVocabularySummary`, and `LxStatisticsSummary` are `#[repr(C)]` and use fixed-width integers at [`core/crates/ffi/src/abi.rs:63-108`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/abi.rs:63). `lx_host_statistics` checks null, exact size, and version and writes with `ptr::write_unaligned` at [`core/crates/ffi/src/host.rs:2309-2379`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2309). Entry points are wrapped by `ffi_guard`. The statistics primitives use saturating `u64` addition at [`core/crates/statistics/src/types.rs:12-24`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/statistics/src/types.rs:12).
- **But ABI behavior is not actually demonstrated by the added host tests:** [`core/crates/ffi/src/host.rs:3939-3953`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:3939) calls `lx_host_statistics` with a null host for both the null and “bad header” cases. It never reaches header validation on a valid host, and there are no host tests for a valid snapshot, saturation conversion, six rows, direct/exposure recording, reload, unavailable stores, or disabled recording.
- **Commit semantics:** engine-level unit tests/primitives establish `UsageDelta` counting and `Frame.usage` production, but no FFI integration test proves consumption once at publication. The route audit above shows the source currently does not consume it.
- **Persistence/unavailable store:** `StatisticsStore::open` loads journals and `persist` appends/compacts; the host skips persistence for an unavailable statistics directory at [`core/crates/ffi/src/host.rs:2386-2405`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/core/crates/ffi/src/host.rs:2386), which is consistent with nonblocking unavailable behavior. This does not compensate for the absent host recording hook or absent levels path.
- **Bridge shape:** `HostBackend`, `RustFFIBackend`, and serial `RustHostBridge` wrappers exist at [`apple/macos/Sources/RustHostBridge/RustHostBridge.swift:59-80,332-346`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridge/RustHostBridge.swift:59) and [`apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:156-188`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:156). The typed path exists structurally, but the lost snapshot fields and disconnected learning call make the behavioral contract incomplete.
- **Swift test evidence:** [`apple/macos/Tests/BridgeTests/StatisticsTests.swift:4-17`](/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/apple/macos/Tests/BridgeTests/StatisticsTests.swift:4) has only one date assertion and one unavailable-flag assertion. It does not exercise the real FFI backend, ABI conversion, six CEFR rows, usage windows, privacy gate, persistence/reload, direct/exposure semantics, or commit deduplication. The claimed “2 passed” therefore proves only these two small value-level tests, not the brief’s nonzero behavioral coverage.
- **Report integrity:** the pre-existing report claims usage consumption and full behavior, but those claims conflict with the source. It also records final commit `e5064b8797ff87458ac772b16719c778e62f04b4`, while this review target is `5e03a246916219a1223d9cc1a549665cf0328fb2`; its verification claims must not be used as evidence for this head.

## Acceptance assessment

The fixed-layout C structs, null outer checks, size/version comparison, panic guard, saturating statistics primitives, serial bridge skeleton, and narrow Gregorian arithmetic example are present. The required end-to-end behavior is not present: real commit usage is never recorded, Swift privacy does not control Rust statistics, CEFR levels are never loaded, most snapshot data is discarded, date input is under-validated, and the focused tests do not cover the claimed behaviors. **Final verdict: Needs fixes.**

```acceptance-report
{
  "criteriaSatisfied": [
    {
      "id": "criterion-1",
      "status": "not-satisfied",
      "evidence": "The required end-to-end Task 4 behavior is absent: publish_frame never consumes Frame.usage, Swift privacy does not call lx_host_set_learning_enabled, levels are always opened with None, and Swift discards usage windows and all six CEFR rows."
    }
  ],
  "changedFiles": [
    "/Volumes/TBU/Workspace/Lingxi/.worktrees/detailed-stats/.superpowers/sdd/2026-10-28-detailed-statistics/task-4-report.md"
  ],
  "testsAddedOrUpdated": [],
  "commandsRun": [
    {
      "command": "git diff --stat 3513221..5e03a246916219a1223d9cc1a549665cf0328fb2",
      "result": "passed",
      "summary": "Confirmed the 13-file Task 4 patch and 524 insertions/18 deletions."
    },
    {
      "command": "nl/rg source and test audit commands",
      "result": "passed",
      "summary": "Inspected current Rust FFI, statistics, engine commit routes, Swift bridge/snapshot/date code, and focused tests."
    },
    {
      "command": "cargo test / swift test full or focused suites",
      "result": "not-run",
      "summary": "Not rerun per review assignment."
    }
  ],
  "validationOutput": [
    "ABI structs are repr(C) with fixed-width fields and lx_host_statistics performs outer null, exact size, and version checks.",
    "Engine produces Frame.usage, but no FFI publication route records it.",
    "Rust host tests cover only Gregorian arithmetic and invalid/null calls; the alleged bad-header test uses a null host and never reaches header validation.",
    "Swift StatisticsTests contains exactly two narrow tests: one date case and unavailable flags.",
    "RustFFIBackend and RustHostBridge wrappers exist, but snapshot conversion and privacy control are incomplete."
  ],
  "residualRisks": [
    "Statistics remain empty or incomplete in real use until host commit consumption and direct/exposure wiring are fixed.",
    "Privacy-disabled sessions can still accumulate in-memory Rust statistics through the real Swift backend.",
    "Malformed or uninjected day keys can pollute persisted statistics and window calculations.",
    "The review did not rerun tests, so unrelated build or runtime regressions outside inspected paths may remain."
  ],
  "noStagedFiles": true,
  "diffSummary": "Independent read-only review report for Task 4; code was not changed.",
  "reviewFindings": [
    "blocker: core/crates/ffi/src/host.rs:483-524 - Frame.usage is never consumed or recorded at any actual commit publication path.",
    "blocker: apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:368-370 - Swift learning/privacy toggle never calls the Rust C gate.",
    "high: core/crates/ffi/src/host.rs:1017-1023 - StatisticsStore is always opened with no CEFR levels path.",
    "high: apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift:180-188 - Snapshot conversion drops windows, active/first-day values, and all six CEFR rows.",
    "high: apple/macos/Sources/RustHostBridge/StatisticsDate.swift:7-17 - Caller calendar/time zone is ignored.",
    "high: core/crates/ffi/src/host.rs:2186-2235 - Day keys are only checked for nonzero and malformed/uninitialized dates reach summary arithmetic.",
    "medium: core/crates/ffi/src/host.rs:2237-2245 - FFI text helper forges a static lifetime from caller bytes.",
    "coverage: core/crates/ffi/src/host.rs:3939-3953 and apple/macos/Tests/BridgeTests/StatisticsTests.swift:4-17 - focused tests do not substantiate required behavioral coverage."
  ],
  "manualNotes": "Verdict is Needs fixes. The requested report file was the only artifact written; no source files were modified and no tests were rerun. The existing Task 4 report is stale/inaccurate for review head 5e03a246916219a1223d9cc1a549665cf0328fb2."
}
```

## Review fix round 1

Reproduced and fixed the review findings:

- `Frame.usage` is now consumed once at `publish_frame`; zero day keys deliberately do not record.
- `RustFFIBackend.setLearningEnabled` calls `lx_host_set_learning_enabled` and keeps the local persistence guard.
- Statistics opens `levels-en.tsv` adjacent to the configured English resource when present.
- Rust validates Gregorian day keys before setting or recording; uninitialized hosts reject recording.
- Rust uses Gregorian civil-date arithmetic for rolling and Monday week windows.
- Swift preserves the caller-supplied calendar and time zone.
- Swift real backend decodes usage and vocabulary snapshot totals and exposes typed day/exposure/commit methods.

Review-fix validation:

- `cd core/crates/ffi && cargo test -p ffi`: **413 passed, 0 failed, 1 ignored**.
- `cd apple/macos && swift test --filter StatisticsTests`: **2 passed, 0 failed**.
- `cargo fmt --manifest-path core/crates/ffi/Cargo.toml -- --check`: passed.
- `git diff --check`: passed.

## Review fix round 1

Reproduced and fixed the review findings:

- `Frame.usage` is now consumed once at `publish_frame`; zero day keys deliberately do not record.
- `RustFFIBackend.setLearningEnabled` calls `lx_host_set_learning_enabled` and keeps the local persistence guard.
- Statistics opens `levels-en.tsv` adjacent to the configured English resource when present.
- Rust validates Gregorian day keys before setting or recording; uninitialized hosts reject recording.
- Rust uses Gregorian civil-date arithmetic for rolling and Monday week windows.
- Swift preserves the caller-supplied calendar and time zone.
- Swift real backend decodes usage and vocabulary snapshot totals and exposes typed day/exposure/commit methods.

Review-fix validation:

- `cd core/crates/ffi && cargo test -p ffi`: **413 passed, 0 failed, 1 ignored**.
- `cd apple/macos && swift test --filter StatisticsTests`: **2 passed, 0 failed**.
- `cargo fmt --manifest-path core/crates/ffi/Cargo.toml -- --check`: passed.
- `git diff --check`: passed.
