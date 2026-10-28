# Task 5A implementation report

## Scope
Line A only: InputController statistics wiring, CEFR resources, and macOS bundle gates.

## Tests
The required command `cd apple/macos && swift test --filter StatisticsIntegrationTests` was run. The test was initially placed in BridgeTests, whose dependency graph lacks InputController and triggered the CLingxiTrackA scanner failure. It was moved to TrackBTests, which already depends on InputController and the real bridge. The rerun reached InputController compilation but failed on the actual implementation error `cannot find 'inputEpoch' in scope`; this was fixed by restoring the existing property. The rerun passed: 3 tests, 0 failures. Existing Swift concurrency warnings in unrelated tests remain warnings only.

## Resource
`core/data/levels/levels-en.tsv` contains the complete 8,845-word A1–C2 dataset (8,850 lines including attribution comments, 102,356 bytes), transformed to parser-required `word<TAB>level` rows. `NOTICE-levels-en.txt` records CEFR-J Wordlist 1.5 and Octanove Vocabulary Profile C1/C2 1.0 attribution and licensing.

## Gates

The required shell syntax checks passed for both build-input-method.sh and verify-navigation-bundle.sh. The resource gate passed: all non-comment rows have two columns, valid A1–C2 levels, and non-empty words; both attribution markers are present.
Build preflight validates resource presence, non-empty content, notice attribution, and TSV level/column shape. Bundle verification allowlists both files and checks their manifest SHA-256 values.

## Residual risks
Swift and full build gates cannot be attested until the CLingxiTrackA module dependency environment is repaired. Runtime panel semantics require review against the existing publication paths.

## Review round 1

The focused test target remains TrackBTests. Swift compilation succeeds after restoring `inputEpoch`; the test runner currently discovers the test in `swift test --list-tests`, but this environment's filtered invocation reports zero selected tests after the 5B merge and needs follow-up runner diagnosis.

Implemented review fixes: restored seed/notice and English bundle allowlist/hash coverage, restored the English non-empty preflight, introduced typed Candidate/Direct commit kinds, moved privacy/date gating after actual insertion, added cached day updates for normal key processing, and made navigation publication return a success result before exposure recording. Exposure rebind now records only after its visible panel publication.

The required shell gate was run. It reported 15 tests with 8 failures and 1 error, primarily because the isolated fixture lacks the repository's required dual-wrap/guard build inputs (`缺少固定 dual-wrap/guard，禁止绕过 Rust 构建门禁`); these are fixture/environment failures rather than CEFR validation failures. The complete resource gate and shell syntax checks pass.

## Review round 2

Round 2 corrected the event ordering and low-overhead path: own commit bookkeeping and the trailing privacy refresh remain unconditional after insertion; only statistics recording is gated. Direct commits and English exposure now use the cached day helper, which derives the day from the supplied `Date` and refreshes at the next local midnight. The unused exposure tracker key type was removed. Horizontal navigation now records only after `applyNavigation` succeeds, and V2 rebind records only after reconcile succeeds. Manifest emission now requires CEFR files before hashing.

Exact validation: `LINGXI_T7_DICT=/Volumes/TBU/Workspace/Lingxi/core/data/out/seed.lx swift test --filter TrackBTests.StatisticsIntegrationTests` passed 3 tests. The build emitted only pre-existing Swift concurrency warnings. The attempted `NavigationTests.BundleCompatibilityTests` invocation reported NavigationTests failures; the full diagnostic was not retained in this report. Shell syntax checks were accidentally invoked from the wrong working directory after the Swift command and must be rerun from the repository root. The release gate remains subject to the previously recorded dual-wrap/guard fixture failures.

The existing StatisticsIntegrationTests remain helper-level (three tests); production-seam coverage requested by review is still a residual limitation and is not claimed as acceptance.

## Review round 3

Moved `updateStatisticsDayIfNeeded()` out of the `hostContext.sync` closure so its mutable cache is accessed on the IMK/MainActor path before the host queue invokes `bridge.process`. Direct commit and exposure paths continue to use that same helper; no per-key FFI call occurs while the cached local day remains current.

Validation from the repository root/worktree:

- `cd apple/macos && LINGXI_T7_DICT=/Volumes/TBU/Workspace/Lingxi/core/data/out/seed.lx swift test --filter TrackBTests.StatisticsIntegrationTests`: passed 3/3; full log recorded those three test cases and zero failures.
- `bash -n apple/macos/Scripts/build-input-method.sh`: passed.
- `bash -n apple/macos/Scripts/verify-navigation-bundle.sh`: passed.
- `bash apple/macos/Scripts/test-build-install-gates.sh`: baseline fixture limitation remains: 15 tests, 8 failures, 1 error, primarily `缺少固定 dual-wrap/guard，禁止绕过 Rust 构建门禁`.

The required production-seam test expansion was not completed in this round. The existing three tests remain helper-level and do not establish acceptance for direct/candidate bridge recording, privacy bookkeeping, real publication/rebind paths, or Engine usage exactly-once. Acceptance is therefore explicitly withheld.
