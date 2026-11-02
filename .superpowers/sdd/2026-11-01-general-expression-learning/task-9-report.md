# Task 9 report — INCOMPLETE / BLOCKED

Date: 2026-11-01
Worktree: `/Volumes/TBU/Workspace/Lingxi/.worktrees/candidate-learning`
Branch: `candidate-learning`
Starting HEAD: `79a890b9adf1ae55f6900aa400d986d953cd44ec`
Known frozen baseline: `32b5932`; initially integrated main: `89c6eac`; current main synchronized by merge commit `dd4c26c` to `3476391`.

Task 9 remains incomplete. This report now includes the controller’s bounded fix wave while preserving the frozen corpus and thresholds. The replay harness records visible L1 plus L2 publication, selects only actually accepted non-negative candidates, and records stage-specific rejection reasons. The evaluator separates code-enforceable negative predicates from semantic/model negatives. Exact OOV validation rejects known-character reading mismatches while preserving unknown-character OOV. No configured-provider quality pass or release-quality pass is claimed.

## Current fix-wave evidence

- Python evaluator suite passed 16/16 and `python3 -m py_compile evaluate.py` passed.
- Rust focused suites passed: engine `l2_commit_ownership` 24/24; AI `l2_provider_contract` 16/16; sentence candidates 6/6.
- Authorized `GeneralExpressionQualityTests.testFrozenReplay` passed with 0 failures in 83.516 seconds. `/tmp/lingxi-task9/replay-fix.jsonl` contains 3,600 complete rows, 600 per stage. Reject reasons are: 558 `selection-not-attempted`, 558 `reopen-produced-no-personal-expression`, 126 local-reading-proof rejections, 60 decoder rejections, and 12 empty publication stages; learned and reloaded each have 42 nonempty rows.
- `/tmp/lingxi-task9/replay-fix-score.json` is complete but fails the quality gate: visible-target recall is 1.0, two-slot recall is 0.075 because visible L1 distractors precede the target, aggregate published forbidden behavior is 0.2, code-enforceable published negatives are 0.125, and semantic published negatives are 0.5. This is synthetic integration evidence only.
- After rebuilding the current candidate FFI archive with `/tmp/lingxi-cargo-dual-wrap.sh cargo build -p ffi --release --locked --offline --target-dir target`, the authorized replay was rerun as `/tmp/lingxi-task9/replay-fix-current.jsonl`. It passed with 0 failures and produced 3,600 rows. The current-head score is complete but still fails: visible-target recall 1.0, two-slot recall 0.075, published forbidden behavior 0.1, code-enforceable published negatives 0.0, and semantic published negatives 0.5. This remains synthetic integration evidence, not a quality pass.
- The focused performance run now records provider request counts and `provider-port-not-called` for missing requests, and explicitly records that the production coordinator exposes rejection counts without rejection reasons. It still fails: `full_homophone_bucket` and `maintenance` each miss 1,100 requests, `continuous_commits` misses 1, and each scenario records one lifecycle rejection. Artifacts: `/tmp/lingxi-task9/perf-fix.json` and `/tmp/lingxi-task9/perf-fix.log`.
- The app-only gate was attempted twice with `bash apple/macos/Scripts/build-input-method.sh --app-only` (the second with `--allow-dirty`). Both stopped before compilation because the candidate lacks `core/data/raw/unicode/cldr-zh.xml`, `cldr-en.xml`, and `emoji-test.txt`; the script reported `emoji resource generation failed` and did not compile or install. Copying ignored generated emoji outputs from the separate main worktree was checked by SHA256 but cannot satisfy the script because it always regenerates from the missing raw inputs. This gate remains blocked by the local build environment.


## Passed checks

- Evaluator unit tests:

  ```sh
  python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'
  ```

  Result: exit 0; 16 tests passed.

- Exact L1 control filter, run without authorization and with the existing build:

  ```sh
  cd apple/macos
  LINGXI_EXPRESSION_QUALITY=0 swift test --skip-build \
    --filter GeneralExpressionL1ControlTests.testConfiguredOrdinaryL1Controls
  ```

  Result: exit 0. The test case was selected and skipped because configured-provider authorization was disabled. Evidence: `/tmp/lingxi-task9/filter-control-task9.log`, including `Executed 1 test, with 1 test skipped`.

- Exact frozen replay filter, run without replay authorization and with the existing build:

  ```sh
  cd apple/macos
  LINGXI_EXPRESSION_REPLAY=0 swift test --skip-build \
    --filter GeneralExpressionQualityTests.testFrozenReplay
  ```

  Result: exit 0. The test case was selected and skipped because replay authorization was disabled. Evidence: `/tmp/lingxi-task9/filter-replay-task9.log`, including `Executed 1 test, with 1 test skipped`.

- Working-tree whitespace check:

  ```sh
  git diff --check
  ```

  Result: exit 0.

- Preserved ordinary-L1 control artifacts:

  - `/tmp/lingxi-task9/controls-final.json`: 12/12 observations complete, 0 bad interventions, 12 provider responses.
  - `/tmp/lingxi-task9/controls-baseline.json`: 12/12 observations complete, 0 bad interventions, 12 provider responses.

  These are control checks only. They do not establish model quality or release quality.

## Blocked checks

- The configured-provider evaluator was run against the preserved artifacts:

  ```sh
  python3 core/tools/experiments/general_expression/evaluate.py \
    /tmp/lingxi-task9/quality-final.jsonl \
    --baseline /tmp/lingxi-task9/quality-baseline.jsonl \
    --controls /tmp/lingxi-task9/controls-final.json \
    --baseline-controls /tmp/lingxi-task9/controls-baseline.json \
    --output /tmp/lingxi-task9/task9-quality-score-focused.json
  ```

  The historical JSONL files were re-scored with the explicit legacy compatibility mode, without overwriting the preserved output:

  ```sh
  python3 core/tools/experiments/general_expression/evaluate.py --record-schema legacy-v1 \
    /tmp/lingxi-task9/quality-final.jsonl \
    --baseline /tmp/lingxi-task9/quality-baseline.jsonl \
    --controls /tmp/lingxi-task9/controls-final.json \
    --baseline-controls /tmp/lingxi-task9/controls-baseline.json \
    --output /tmp/lingxi-task9/task9-quality-score-legacy-v1.json
  ```

  The earlier compatibility report says it exited 1; its original log has no retained exit ledger. The output reports `record_schema: legacy-v1`, `visible_target_recall_available: false`, `complete: true`, `quality_passed: false`, and `release_quality_passed: false`. Recall metrics match the preserved historical L2 evaluation; current evaluator invalid-rate values are not directly comparable to the pre-fix artifact.

- The historical status ledger records process-level outcomes, not semantic approval: `/tmp/lingxi-task9/status` records `controls-final 0`, `controls-baseline 0`, `replay-baseline5 0`, `replay-final7 0`, `quality-baseline4 0`, `quality-final5 0`, and `performance-release-target2 0`, while `performance-final 1` and `swift-full-verified 1` remain failures. These entries are reported with their artifact results below and are not reinterpreted as feature success.

## Synthetic replay failures

The preserved replay is a closed-URLProtocol fixture run using model `frozen-answer-fixture` and provider `synthetic-closed-URLProtocol`. It is synthetic integration evidence, not model-quality evidence.

- `/tmp/lingxi-task9/replay-final.jsonl`: 3,600 rows, 600 at each of `proposal`, `decoded`, `proved`, `published`, `learned`, and `reloaded`.
- `/tmp/lingxi-task9/replay-baseline.jsonl`: same structural coverage.
- `/tmp/lingxi-task9/replay-score.json` reports `complete: true`, `quality_passed: false`, `release_quality_passed: false`, `model_evidence: false`, `higher_two_slot_recall: false`, and `same_actual_generation_parameters: false`.
- The exact forbidden behavior rates in `/tmp/lingxi-task9/replay-score.json` are:

  - `learned`: 0.2
  - `published`: 0.2
  - `reloaded`: 0.2
  - `proposal`, `decoded`, and `proved`: 0.0

The focused replay evaluator was also run without changing the preserved replay data:

```sh
python3 core/tools/experiments/general_expression/evaluate.py \
  /tmp/lingxi-task9/replay-final.jsonl \
  --output /tmp/lingxi-task9/task9-replay-score-focused.json
```

It exited 1. Its output preserves the same 0.2 `learned`, `published`, and `reloaded` forbidden behavior rates. These are blockers and remain failures.

## Second fix-round focused verification

The second fix round passed its non-UI focused checks: Python evaluator tests 15/15 with `py_compile`, `cargo fmt --all -- --check`, engine `l2_commit_ownership` 24/24, AI provider contract 16/16, sentence candidates 6/6, engine clippy, and a fresh release FFI archive build through the documented wrapper. The exact-reading regression now covers both unknown-Han OOV `你龘` with an exact `ni da` key path and known-character mismatch `号你`; the raw key-path proof is restored before local reading validation.

The updated Swift replay did not produce a complete matrix. `GeneralExpressionQualityTests.testFrozenReplay` failed closed for the four selected-prefix negative fixtures (`negative-17` through `negative-20`) across three repetitions because the offscreen harness could not obtain a `FrameSnapshot` while establishing the selected-prefix setup (`GeneralExpressionQualityTests.swift:269`). It ended with 13 XCTest failures and `Incomplete replay: 600 case/repetition setups`; `/tmp/lingxi-task9/replay-fix-round2.jsonl` is empty and its `.missing` file contains 600 entries. The earlier `/tmp/lingxi-task9/replay-fix-current.jsonl` remains the last complete synthetic replay artifact, and its score remains below the quality gate. This is an evaluation-harness blocker, not a quality pass.


The configured-provider artifacts use model `deepseek-flash` at host `api.deepseek.com`; no credentials, request bodies, or user history are included in this report.

- `/tmp/lingxi-task9/quality-final.jsonl` has 3,600 structural rows, including 465 rows with `reject_reason: production-observed-empty`.
- `/tmp/lingxi-task9/quality-baseline.jsonl` has 3,600 structural rows, including 1,880 rows with `reject_reason: production-observed-empty`.
- The `/tmp/lingxi-task9/quality-final.jsonl.metadata.json` and `/tmp/lingxi-task9/quality-baseline.jsonl.metadata.json` files record `synthetic_fixture_proposals: false` and complete expected matrices. The `production-observed-empty` rows are recorded provider attempts with empty observed results; they were not fabricated or silently converted to successful empty results.
- The configured-provider artifacts are structurally complete but quality evidence is below threshold: final overall two-slot recall is 0.7625, legal-novel recall is 0.167, slang/idiom recall is 0.633, and learned recall is 0.733. The `.missing` files are empty because the rows are represented in the JSONL artifacts.

The configured-provider quality result therefore remains failed closed. The comparison’s control summaries are complete with zero bad interventions, but that does not override the observed empty provider results or the failed quality gate.

## Performance and build blockers

The preserved release-target build logs show two distinct outcomes. `/tmp/lingxi-task9/performance-release-target.log` contains the compile failure `unable to resolve Swift module dependency to a compatible module: 'InputController'` for `PersonalExpressionPerformanceTests.swift`, followed by `error: Build failed`. A later attempt, `/tmp/lingxi-task9/performance-release-target2.log`, completed the production build and has process status 0 in `/tmp/lingxi-task9/status`; that does not make the subsequent performance semantics pass:

- `/tmp/lingxi-task9/performance-final.log` records `PersonalExpressionPerformanceTests.testFivePersonalExpressionScenarios` failing after 50.360 seconds with eight failures.
- `/tmp/lingxi-task9/performance-final.json` contains five scenarios. `full_homophone_bucket` and `maintenance` have 1,100 missing L2 requests including warmups and no measured L2 validation/apply samples; `continuous_commits` has one missing L2 request. Each scenario has one rejected scheduler/lifecycle event in the artifact.
- The exact failure assertions in the preserved log are:

  - `Rejected scheduler events: empty` (1 != 0)
  - `Rejected scheduler events: 4096` (1 != 0)
  - `Unmeasured L2 requests: full_homophone_bucket` (1100 != 0)
  - `Rejected scheduler events: full_homophone_bucket` (1 != 0)
  - `Unmeasured L2 requests: continuous_commits` (1 != 0)
  - `Rejected scheduler events: continuous_commits` (1 != 0)
  - `Unmeasured L2 requests: maintenance` (1100 != 0)
  - `Rejected scheduler events: maintenance` (1 != 0)

`/tmp/lingxi-task9/swift-full-verified.log` is preserved historical broad-suite evidence and was not rerun. Its known failures include `CloudL3DispatcherTests.testTimeoutFailsAndCancels`; the release test build cannot see `VoiceEffectExecutor.pendingRequestCount` because the property is inside `#if DEBUG`. A new attempt with `-Xswiftc -enable-testing` reproduced this error; testability does not enable `DEBUG`. No performance target or full Swift-suite success is claimed.

## Review closure pointers

- Task 3’s accepted review is recorded in `.superpowers/sdd/2026-11-01-general-expression-learning/task-3-review.md`; its canonical confirmed-expression fact and unchanged Sentence flags are represented by the Task 6 receipt regression in `task-6-review-round1.md`. The Task 9 host-level voice exclusion remains a separate host concern; no Engine voice flag was added.
- Task 8’s accepted review is recorded in `task-8-review.md`; its corrected report records 63 Swift passes and 2 skips, and cbindgen’s 73 expected exclusions (71 non-public, 2 without `no_mangle`) separately from compiler warnings. The Task 8 statistics `Ok(false)` isolation remains a declared residual coverage item.
- Current main verification: `347639174da7e9c4317963a50a4b87d6107d1bf7` is an ancestor of candidate HEAD `52e88d1` through merge `dd4c26c`; frozen baseline `32b5932` was not rebased. The merge retained the expression-learning `expressionClock()` path alongside current main voice changes. The current validation reports do not claim a release pass because the app-only gate is blocked by missing raw emoji inputs and performance/quality gates remain failed.
- Monotonic-time closure: `InputController.expressionClock` at `apple/macos/Sources/InputController/InputController.swift:456` uses `DispatchTime.now().uptimeNanoseconds / 1_000_000`, the same expression as `monotonicMilliseconds()` at `:3670`; the injected clock is used by boundary tests and the production clock is monotonic.


After this report was first written, the candidate branch was synchronized with the then-current local `main` at `3476391` by merge commit `dd4c26c`. The only merge conflict was in `InputController.swift`; the resolution retained the expression-learning `expressionClock()` path and the current main voice changes. The frozen baseline remains `32b5932`.

A focused release target build now succeeds after that synchronization:

```sh
cd apple/macos
swift build -c release --target NavigationPerformanceTests --jobs 2 -Xswiftc -enable-testing
```

The full release `swift test -c release --filter PersonalExpressionPerformanceTests` still fails during compilation because `VoiceEffectExecutor.pendingRequestCount` is inside `#if DEBUG`, including when `-Xswiftc -enable-testing` is supplied. The preserved broad run also contains the `CloudL3DispatcherTests.testTimeoutFailsAndCancels` timeout assertion failure. The previously recorded eight performance assertion failures remain unresolved; no performance pass is claimed.


The committed Task9 change set includes package test-target integration, supporting cloud/host tests, Rust expression behavior/tests, corpus CLI coverage, evaluator/report tooling, Task9 runner/performance files, and the frozen baseline adapter. The two required reports are also committed Task9 files. No other worktree or the frozen baseline commit was modified.

Task 9 is **INCOMPLETE / BLOCKED** by the synthetic replay forbidden behavior rates, configured-provider response incompleteness, and performance assertion failures. The feature must not be labeled complete.

## Single-writer harness/integration follow-up — 2026-11-02 (base `64f906a`)

This follow-up contains code fixes; it does not close Task 9 or authorize a merge. No delegates, install, push, baseline mutation, or other-worktree mutation were performed. Prior reports/reviews and failed artifacts are retained. The doc review is copied to `/tmp/lingxi-task9/owner-fix/prior-doc-review.out`.

### Causes and changes

1. **Missing L2 requests are a product preedit defect, separate from lifecycle rejection.** `Engine::frame()` previously derived pending boundaries only from a static lattice sentence matching the first candidate. A recalled personal expression absent from that lattice became Raw preedit; `Engine::l2_request_pinyin()` consequently returned `None`, and the genuine scheduler emitted no L2 request. This accounts for the full homophone bucket and maintenance misses and the initial continuous-commit miss. The fix derives boundaries from the personal candidate's canonical exact path, including ambiguous segmentation, then passes those boundaries into the shared preedit builder. The new FileLearner regression covers quanpin, Xiaohe, `xian` → `xi an`, and a nine-syllable expression. **This Rust fix is not compiled or validated yet**, because the required build wrapper is blocked below.
2. **The performance fixture also had an independent lifecycle defect.** A forwarding *backend* adapter now records exact errors while preserving the concrete `RustAIHostBridge` and real scheduler. Before the fixture change, each scenario recorded `aiProcess tag=71: BridgeError(status: 4, stage: 5, code: 4, detail: "结果过期")`. The fixture manually set lifecycle counters instead of using production activation. It now calls `TrackBCoordinator.activate(...)` and reports actual continuous commits through `committed(...)`. With the same old archive, all five rejection counts are now zero; missing-request assertions are unchanged and still fail. An earlier diagnostic protocol wrapper suppressed the concrete produced-span invalidation path; that diagnostic is retained but is explicitly not valid rejection evidence.
3. **Selected-prefix failures were not invalid dictionary loads.** A real-FFI preflight loads all 200 frozen-case dictionaries and finds each of the four selected prefixes. The old cloud harness constructed `InputController` with the shared config store despite temporary settings/learning directories. The harness now injects a temporary default config store, disables optional bundled dictionaries, and controller runs use an isolated Foundation home. The controller prefix regression and full replay succeed with this deterministic setup. No real config/history was inspected to attribute the old failure to a particular external setting; that attribution remains unproven. Navigation assertions and the 45-page bound were retained.
4. **Long homophone fixtures and learning now exercise the intended paths.** Synthetic distractors have matching Han/syllable counts and inputs longer than eight syllables compose from chunks of at most eight, respecting dictionary `MAX_SYLLABLES`. The frozen corpus, thresholds, and product prompt are unchanged. Learning selection accepts only a real visible L2 payload; the previous L1 fallback was removed. Published L2 slots and combined L1/L2 visible recall remain separate observations.
5. The scoped doc findings are corrected: original and fresh legacy commands/output paths are distinguished, observed-empty rows are described accurately, the old unretained exit status is disclosed, and the release compilation failure is attributed to `#if DEBUG`, not missing testability.

### Retained verification and limits

All new artifacts are under `/tmp/lingxi-task9/owner-fix/`. Swift tests use this worktree's existing release archive, SHA-256 `752f5e36463c048a7752c7ea287abb73c01fe901bf44b989e8e394c660f7ee7c`, built before the Rust fix. They are Debug Swift tests linked to release Rust, not release Swift performance acceptance.

- `swift-build6.log/.exit`: `LINGXI_FFI_ARCHIVE=<candidate>/core/target/release/libffi.a swift build --build-tests --jobs 2`, exit 0. Builds do not run tests.
- `fixture6.log/.exit`: direct `xctest -XCTest GeneralExpressionQualityTests/testFrozenFixtureDictionariesAndSelectedPrefixes .build/out/Products/Debug/TrackBTests.xctest` under `CFFIXED_USER_HOME=/tmp/lingxi-task9/owner-fix/synthetic-home`, 1 test passed, exit 0.
- `replay7.log/.exit`, `replay7.jsonl`, `replay7-score.json/.exit`: final actual frozen synthetic replay passed in 81.663 seconds, 3,600 records, no missing cells, 477 nonempty learned and reloaded rows each, including 54 long-expression reload observations. Evaluator exit 1: L2 slot recall 0.9875 versus combined visible recall 1.0; published forbidden behavior rate 0.1 (semantic subset 0.5), code-enforceable rate 0.0, and learned/reloaded forbidden rate 0.0. The quality gate still fails. Fixtures are not model-quality evidence.
- `perf-concrete-red3.json/.log/.exit`: exact tag-71 errors and the original eight performance assertions are preserved. `perf-lifecycle5.json/.log/.exit`: actual test exit 1, now three missing-request assertions; zero lifecycle rejections in all five scenarios. Missing requests remain 1,100 / 1,100 / 1 in full bucket / maintenance / continuous commits with the pre-fix archive. No latency threshold pass is claimed; distributions remain in JSON.
- `evaluator-tests.log/.exit`: `python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'`, 16 passed, exit 0. `quality-score-legacy-v1.json/.log/.exit` is a fresh compatibility rerun with retained actual exit 1; it does not overwrite historical artifacts.
- The attempted full release Swift test still fails compilation on the unrelated DEBUG-only `VoiceEffectExecutor.pendingRequestCount`; its log remains `perf-red.log`. A malformed diagnostic command/compile attempt and a later replay invocation missing the output variable are preserved, not counted as passing tests.

**Rust/resource blocker:** every cargo attempt used `/tmp/lingxi-cargo-dual-wrap.sh` from `core`. The wrapper remained waiting for existing `/tmp/lingxi-cargo.lock.d` / `/tmp/lingxi-cargo-build.lock.d` (observed timestamp 00:41), before cargo executed. Its final `exec` also means its EXIT cleanup trap does not survive into the guard; this is a source-level observation, not permission to modify the locks. No locks or wrapper were changed or bypassed. The owned waiting verification process group was stopped to prevent unattended later writes; `rust-verify.blocked.txt` records this. `cargo-fmt.log` is empty; the focused Rust regression and correct release archive rebuild did not start. Required remaining commands, once the controller resolves the resource/lock issue, are:

```sh
cd core
/tmp/lingxi-cargo-dual-wrap.sh cargo fmt --all
/tmp/lingxi-cargo-dual-wrap.sh cargo test -p learning --test personal_expression_candidates --locked --offline
/tmp/lingxi-cargo-dual-wrap.sh cargo build -p ffi --release --locked --offline
```

Then rebuild Swift with that archive and rerun the real performance test, the expression dedup/roundtrip tests, and the frozen replay. The retained final offline replay command (run from `apple/macos` after building) is:

```sh
CFFIXED_USER_HOME=/tmp/lingxi-task9/owner-fix/synthetic-home \
LINGXI_FFI_ARCHIVE="$PWD/../../core/target/release/libffi.a" \
LINGXI_EXPRESSION_REPLAY=1 \
LINGXI_EXPRESSION_OUTPUT=/tmp/lingxi-task9/owner-fix/replay7.jsonl \
/Applications/Xcode.app/Contents/Developer/usr/bin/xctest \
  -XCTest GeneralExpressionQualityTests/testFrozenReplay \
  .build/out/Products/Debug/TrackBTests.xctest
```

Use a fresh output name for subsequent reruns. `replay7.sh` and `verify5.sh` retain the executed replay/performance invocations. Configured-provider, app-only, broad-suite, and quality acceptance blockers remain; no network or real-provider run was performed in this follow-up.

## Guard-restored verification follow-up — 2026-11-02 (base `8f9626a`)

The controller repaired the external dual-lock wrapper's EXIT cleanup and recovered official ignored build inputs, as recorded in `build-input-recovery.md`. This follow-up uses the repaired wrapper without changing or bypassing it. The earlier lock/unverified-Rust and missing-L2-request blockers are now resolved by the checks below. Task 9 remains **INCOMPLETE** because semantic quality and the other acceptance gates remain open.

### Regression correction

The initial regression incorrectly required learned `西安` to lead `xian`, even though the fixture contains the legitimate complete static word `先`. Both candidates belong to the complete-exact priority tier; their existing scores can put `先` first. Production ranking is unchanged. The personal-head regression now uses `xianxian` → `西安西安` with canonical `xi an xi an`, retaining a genuinely ambiguous path whose learned expression is actually first. The existing alternate-reading test additionally asserts that quanpin `xian` retains `先` first and request pinyin `xian`, while still finding/selecting learned `西安` with canonical `xi an`. The controller's prior failing run is retained; no ranking change was made to satisfy that bad precondition. The two controller rustfmt changes are included.

### Fresh commands and evidence

Artifacts are retained separately in `/tmp/lingxi-task9/owner-resume/`; previous artifacts are untouched. `rust.sh` runs the following sequentially from this worktree's `core/`, each through `/tmp/lingxi-cargo-dual-wrap.sh` with the existing dual locks and 4 GiB guard:

```sh
cargo fmt --all --check
cargo test --locked --offline -p learning --test personal_expression_candidates --test personal_expressions
cargo test --locked --offline -p engine -p ai
cargo clippy --locked --offline -p learning -p engine -p ai -p ffi --all-targets --all-features -- -D warnings
cargo build --locked --offline -p ffi --release
```

All commands exited 0 (`fmt`, `learning`, `engine-ai`, `clippy`, `archive` logs and `.exit` ledgers). Learning: 21 passed, zero failed/ignored. Engine/AI: 841 passed, zero failed, one existing ignored `navigation_perf` benchmark explicitly requiring a full release run. Scoped clippy passed without warnings; this is not workspace-wide clippy. The rebuilt candidate `core/target/release/libffi.a` SHA-256 is `41795ec32a34955503b5d81c7be2323df7fdd4d2821221f18d966852032cce96` (`archive.sha256`).

`swift.sh` records the exact build and test commands. From `apple/macos`, `LINGXI_FFI_ARCHIVE=<candidate>/core/target/release/libffi.a swift build --build-tests --jobs 2` exited 0 and relinked the test products. Tests then use direct Xcode `xctest` with `CFFIXED_USER_HOME=/tmp/lingxi-task9/owner-resume/synthetic-home`, production components offscreen, synthetic config/history/dictionaries and closed URLProtocol fixtures. No configured-provider/model/network run was performed.

- `fixture.log/.exit`: `GeneralExpressionQualityTests/testFrozenFixtureDictionariesAndSelectedPrefixes`, 1 passed, exit 0.
- `dedup.log/.exit`: `GeneralExpressionQualityTests/testSameTextPersonalCandidateAndAISupplementUseProductionDedup`, 1 passed, exit 0; actual L1 selection and expression persistence assertions execute.
- `performance.log/.exit`, `performance.json`: `PersonalExpressionPerformanceTests/testFivePersonalExpressionScenarios` with `LINGXI_EXPRESSION_PERF=1` and `LINGXI_EXPRESSION_PERF_OUTPUT=<artifact-dir>/performance.json`, 1 passed in 38.372 seconds, exit 0. Every scenario observes 1,100 provider requests including 100 warmups, zero missing requests, zero lifecycle rejections, no recorded backend errors, and 1,000 accepted measured L2 deliveries. Per scenario there are 5,000 measured host-key and 1,000 first-visible-frame samples.
- `replay.log/.exit`, `replay.jsonl`: `GeneralExpressionQualityTests/testFrozenReplay` with `LINGXI_EXPRESSION_REPLAY=1` and `LINGXI_EXPRESSION_OUTPUT=<artifact-dir>/replay.jsonl`, 1 passed in 78.826 seconds, exit 0; 3,600 records, `.missing` empty, 477 nonempty learned/reloaded rows each, including 54 long-expression reload observations.
- `python3 core/tools/experiments/general_expression/evaluate.py <artifact-dir>/replay.jsonl --output <artifact-dir>/replay-score.json` from the repository root exited **1**, retained in `replay-score.log/.exit`. Completeness and learning roundtrip are true; L2 slot recall is 0.9875, combined visible recall 1.0. Published forbidden behavior remains 0.1 overall / 0.5 semantic subset; code-enforceable and learned/reloaded forbidden rates remain zero. The scorer's quality failure is preserved.

Fresh performance P95 (milliseconds):

| Scenario | Host key | Offscreen first candidates | L2 validate/apply |
| --- | ---: | ---: | ---: |
| Empty | 0.022584 | 1.109833 | 0.146000 |
| 4,096 expressions | 0.022875 | 1.003333 | 0.166958 |
| Full homophone bucket | 0.044042 | 1.428667 | 0.172250 |
| Continuous commits | 0.046250 | 1.024917 | 0.181416 |
| Maintenance | 0.091667 | 6.954542 | 0.465208 |

All measured P95 values are below the 5/20/2 ms thresholds in this **Debug Swift + release Rust, offscreen fixture** scope. JSON retains P50/P95/P99, CPU and process-lifetime peak RSS. Per-key allocation counts remain unavailable; RSS is not an allocation count. This does not establish release Swift or foreground IMK latency. The unrelated release Swift DEBUG-only test-property compilation issue, configured-provider quality, semantic failures, broad-suite and app-only gates remain unclosed. Frozen corpus, thresholds and product prompt are unchanged. No delegates, install, push, merge, main/baseline or other-worktree mutation occurred.

## Focused allocation and isolated-RSS evidence — 2026-11-02 (`53d42af` follow-up)

The performance test now accepts `LINGXI_EXPRESSION_PERF_SCENARIO` for one scenario per process and opt-in `LINGXI_EXPRESSION_ALLOCATIONS=1` for a dynamically injected **test-only** counter. `apple/macos/Scripts/profile-personal-expressions/run.sh` builds its C helper and test products in a fresh scratch directory, copies the existing verified release FFI archive, and runs five uninstrumented latency processes followed by five separate allocation-profile processes. No production, quality harness, prompt, corpus, Package.swift or shared `.build` product was modified/relinked. No model/network, private config/history, Cargo, install, merge, push, subagent or other-worktree operation was performed.

Executed command: `bash apple/macos/Scripts/profile-personal-expressions/run.sh /tmp/lingxi-task9/profile-evidence-1`. All 14 compile/probe/build/measurement phase exit ledgers are 0; all ten measured test invocations passed, each with 1,100 provider requests, zero missing requests/lifecycle rejections and 1,000 measured accepted L2 deliveries. Ten distinct process IDs are recorded. Swift build warnings from unrelated existing tests are retained in `build.log`; no warning-free full-build claim is made. The copied release archive remains SHA-256 `41795ec32a34955503b5d81c7be2323df7fdd4d2821221f18d966852032cce96`. This uses Debug Swift + release Rust and offscreen production components.

**Count meaning:** the injected dylib resolves macOS `malloc_logger` SPI at runtime and counts successful allocation-bit events only while the main thread executes the synchronous `host.process(.char(...))` call. Reallocations count as events (including any in-place realloc); frees are not subtracted. Counts exclude background threads, direct VM allocations, coordinator/panel work and allocation-sample storage. They are allocation churn events, **not net/live allocations, bytes, or whole-input-controller totals**. The callback uses lock-free atomic counters and performs no allocation or locking. It refuses an absent/occupied/replaced logger. The standalone probe verifies empty=0, malloc=1, free=0, calloc=1, realloc=1, worker-thread allocation=0. An additional direct xctest invocation with the allocation flag but no injected dylib fails as expected (exit 1, `missing-helper.log/.exit`), before producing measurement JSON. Unsupported profiling is never reported as zero allocations.

Each row has 5,000 measured key samples (1,000 `lilin` iterations after 100 warmups). RSS is `getrusage` high-water resident bytes at the end of that scenario in a **fresh process**, including XCTest/framework/dictionary setup and warmups; it is neither a per-key memory delta nor a live-only heap measurement. The two RSS columns come from separate processes and can vary independently.

| Scenario | Total allocation events | Events/key P50 / P95 / P99 | Uninstrumented RSS MiB | Profiled RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| Empty | 1,138,000 | 220 / 288 / 288 | 115.41 | 115.62 |
| 4,096 expressions | 1,173,000 | 222 / 304 / 304 | 122.25 | 122.47 |
| Full homophone bucket | 2,595,000 | 621 / 923 / 923 | 120.19 | 120.44 |
| Continuous commits | 2,585,000 | 623 / 927 / 927 | 120.14 | 120.31 |
| Maintenance | 2,595,000 | 621 / 923 / 923 | 119.77 | 113.31 |

Raw ordered counts are in `allocations-<scenario>.json` (`per_key_allocations.events`); each index is iteration-major, then character order in `lilin`. `latency-<scenario>.json` retains uninstrumented P50/P95/P99, CPU and isolated-process RSS. Worst uninstrumented P95 across the scenarios: host key 0.119667 ms, offscreen first candidates 6.079041 ms, L2 validate/apply 0.548916 ms. Instrumented timings are explicitly marked unsuitable for latency acceptance. `summary.json`, per-run logs/exits, `counter-probe.log`, `inputs.sha256` and `artifact-sha256.json` retain the evidence; prior unsuccessful xctrace artifacts are untouched. macOS SPI availability and main-thread-only coverage remain explicit limits, and these measurements make no configured-provider quality or foreground IMK claim.
