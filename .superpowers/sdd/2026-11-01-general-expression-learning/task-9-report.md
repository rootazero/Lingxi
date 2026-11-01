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

The command exited 1. The new output reports `record_schema: legacy-v1`, `visible_target_recall_available: false`, `complete: true`, `quality_passed: false`, and `release_quality_passed: false`. Recall metrics match the preserved historical L2 evaluation; current evaluator invalid-rate values are not directly comparable to the pre-fix artifact.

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

The configured-provider quality result therefore remains failed closed. The comparison’s control summaries are complete with zero bad interventions, but that does not override the observed provider misses or the failed quality gate.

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

`/tmp/lingxi-task9/swift-full-verified.log` is preserved historical broad-suite evidence and was not rerun. Its known failures include `CloudL3DispatcherTests.testTimeoutFailsAndCancels`; the release test command also lacks `-Xswiftc -enable-testing`, which is why `VoiceEffectExecutorTests.swift` cannot access the internal `pendingRequestCount` property. No performance target or full Swift-suite success is claimed.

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

The full release `swift test -c release --filter PersonalExpressionPerformanceTests` still fails before the performance test completes: the release test build does not pass `-Xswiftc -enable-testing`, so `VoiceEffectExecutorTests.swift` cannot access the internal `VoiceEffectExecutor.pendingRequestCount`; the preserved run also contains the `CloudL3DispatcherTests.testTimeoutFailsAndCancels` timeout assertion failure. The previously recorded eight performance assertion failures remain unresolved; no performance pass is claimed.


The committed Task9 change set includes package test-target integration, supporting cloud/host tests, Rust expression behavior/tests, corpus CLI coverage, evaluator/report tooling, Task9 runner/performance files, and the frozen baseline adapter. The two required reports are also committed Task9 files. No other worktree or the frozen baseline commit was modified.

Task 9 is **INCOMPLETE / BLOCKED** by the synthetic replay forbidden behavior rates, configured-provider response incompleteness, and performance assertion failures. The feature must not be labeled complete.
