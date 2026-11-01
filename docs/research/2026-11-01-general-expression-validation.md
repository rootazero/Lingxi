# General expression validation — 2026-11-01

**Status: INCOMPLETE / BLOCKED**

This validation records the bounded Task 9 attempt in `/Volumes/TBU/Workspace/Lingxi/.worktrees/candidate-learning` at starting HEAD `79a890b9adf1ae55f6900aa400d986d953cd44ec` on branch `candidate-learning`. The known frozen baseline is `32b5932`; the initial integrated main was `89c6eac`, and current local main `3476391` was later synchronized by merge commit `dd4c26c`.

The attempt preserved all prior logs and artifacts in `/tmp/lingxi-task9`. The controller then applied a bounded fix wave without changing the frozen corpus or thresholds: the replay now records visible L1 plus L2 publication and selects only an actually accepted non-negative candidate; the evaluator separates code-enforceable and semantic negative predicates; exact OOV validation rejects known-character reading mismatches while preserving unknown-character OOV. No configured-provider result or release-quality pass is claimed.

## Current fix-wave evidence

- Python evaluator suite: 16/16 tests and `python3 -m py_compile evaluate.py` passed.
- Rust focused suites passed: engine `l2_commit_ownership` 24/24; AI `l2_provider_contract` 16/16; sentence candidates 6/6.
- Authorized replay passed `GeneralExpressionQualityTests.testFrozenReplay` with 0 failures in 83.516 seconds. `/tmp/lingxi-task9/replay-fix.jsonl` contains 3,600 complete rows, 600 per stage. It records 2,286 rows without a rejection reason, 558 `selection-not-attempted`, 558 `reopen-produced-no-personal-expression`, 126 local-reading-proof rejections, 60 decoder rejections, and 12 empty publication stages; learned and reloaded each contain 42 nonempty rows.
- `/tmp/lingxi-task9/replay-fix-score.json` is complete but still fails its quality gate: visible-target recall is 1.0, two-slot recall is 0.075 because visible L1 distractors precede the target, aggregate published forbidden behavior is 0.2, code-enforceable published negatives are 0.125, and semantic published negatives are 0.5. This is synthetic integration evidence only.
- After rebuilding the current candidate FFI archive with `/tmp/lingxi-cargo-dual-wrap.sh cargo build -p ffi --release --locked --offline --target-dir target`, the current-head replay `/tmp/lingxi-task9/replay-fix-current.jsonl` passed with 0 failures and produced 3,600 rows. Its score is complete but still fails: visible-target recall 1.0, two-slot recall 0.075, published forbidden behavior 0.1, code-enforceable published negatives 0.0, and semantic published negatives 0.5. This remains synthetic integration evidence, not a quality pass.
- The focused performance test records provider request counts and `provider-port-not-called` for missing requests, while disclosing that the production coordinator exposes rejection counts without rejection reasons. It still fails: `full_homophone_bucket` and `maintenance` each miss 1,100 requests, `continuous_commits` misses 1, and each scenario records one lifecycle rejection. Output: `/tmp/lingxi-task9/perf-fix.json` and `/tmp/lingxi-task9/perf-fix.log`.
- The app-only gate was attempted twice with `bash apple/macos/Scripts/build-input-method.sh --app-only` (the second with `--allow-dirty`). Both stopped before compilation because the candidate lacks `core/data/raw/unicode/cldr-zh.xml`, `cldr-en.xml`, and `emoji-test.txt`; the script reported `emoji resource generation failed` and did not compile or install. Copying ignored generated emoji outputs from the separate main worktree was checked by SHA256 but cannot satisfy the script because it always regenerates from the missing raw inputs. This gate remains blocked by the local build environment.


## Evidence that passed

| Check | Command or artifact | Outcome |
| --- | --- | --- |
| Evaluator unit tests | `python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'` | Exit 0; 16 tests passed. |
| L1 filter selection | `LINGXI_EXPRESSION_QUALITY=0 swift test --skip-build --filter GeneralExpressionL1ControlTests.testConfiguredOrdinaryL1Controls` from `apple/macos` | Exit 0; exact test selected, then skipped by the disabled authorization gate. Log: `/tmp/lingxi-task9/filter-control-task9.log`. |
| Replay filter selection | `LINGXI_EXPRESSION_REPLAY=0 swift test --skip-build --filter GeneralExpressionQualityTests.testFrozenReplay` from `apple/macos` | Exit 0; exact test selected, then skipped by the disabled replay gate. Log: `/tmp/lingxi-task9/filter-replay-task9.log`. |
| L1 control artifacts | `/tmp/lingxi-task9/controls-final.json`, `/tmp/lingxi-task9/controls-baseline.json` | Each has 12 complete observations, 0 bad interventions, and 12 observed provider responses. |
| Whitespace validation | `git diff --check` | Exit 0. |

The `Executed 0 tests` lines in the Swift logs belong to unrelated test bundles enumerated by SwiftPM. The target methods are independently shown as selected with `Executed 1 test, with 1 test skipped`.

## Synthetic replay result

The replay uses `synthetic-closed-URLProtocol` and `frozen-answer-fixture`, so it tests production integration and persistence mechanics only. It cannot establish model quality.

- `/tmp/lingxi-task9/replay-final.jsonl` and `/tmp/lingxi-task9/replay-baseline.jsonl` each contain 3,600 rows: 600 at each of `proposal`, `decoded`, `proved`, `published`, `learned`, and `reloaded`.
- `/tmp/lingxi-task9/replay-score.json` reports `complete: true`, `quality_passed: false`, `release_quality_passed: false`, `model_evidence: false`, `higher_two_slot_recall: false`, and `same_actual_generation_parameters: false`.
- Forbidden behavior remains at 0.2 for `learned`, `published`, and `reloaded`; it is 0.0 for `proposal`, `decoded`, and `proved`.

The focused score command was:

```sh
python3 core/tools/experiments/general_expression/evaluate.py \
  /tmp/lingxi-task9/replay-final.jsonl \
  --output /tmp/lingxi-task9/task9-replay-score-focused.json
```

It exited 1. The result is preserved at `/tmp/lingxi-task9/task9-replay-score-focused.json`.

These 0.2 rates are release blockers. They remain recorded as failures.

## Second fix-round focused verification

Python evaluator tests passed 15/15 with `py_compile`; Cargo format check, engine `l2_commit_ownership` 24/24, AI provider contract 16/16, sentence candidates 6/6, engine clippy, and a fresh release FFI archive build passed through the documented wrapper. Exact validation now restores the raw key-path proof before local reading checks and covers unknown-Han OOV `你龘` plus known-character mismatch `号你`.

The updated Swift replay failed closed before producing a complete matrix. The four selected-prefix negative fixtures (`negative-17` through `negative-20`) failed to obtain an offscreen `FrameSnapshot` across three repetitions at `GeneralExpressionQualityTests.swift:269`; the test ended with 13 failures and `Incomplete replay: 600 case/repetition setups`. `/tmp/lingxi-task9/replay-fix-round2.jsonl` is empty and its `.missing` file contains 600 entries. The prior complete synthetic replay remains the last usable replay artifact, and its score remains below the quality gate. No quality or release pass is claimed.

## Configured-provider result

The configured-provider artifacts use `deepseek-flash` at `api.deepseek.com`. This report contains no credentials, request bodies, or user history.

- `/tmp/lingxi-task9/quality-final.jsonl` and `/tmp/lingxi-task9/quality-baseline.jsonl` each have 3,600 structural rows.
- The final artifact contains 465 `production-observed-empty` rows; the baseline contains 1,880.
- The metadata files record `synthetic_fixture_proposals: false`, and each `production-observed-empty` row is a recorded provider attempt with an empty observed result. The final artifact has 465 such rows and the baseline has 1,880; no absent response was filled with a synthetic result.
- The preserved artifacts use the legacy v1 record schema and do not contain visible L1 candidates. They can be scored only through the explicit `--record-schema legacy-v1` path; that path reports the original L2 metrics and marks visible-target recall unavailable. New v2 observations are required before making any L1-visible recall claim.
- The configured-provider metrics remain below threshold: final overall two-slot recall is 0.7625, legal-novel recall is 0.167, slang/idiom recall is 0.633, and learned recall is 0.733. The `.missing` files are empty because the misses are represented as observed rows.

The preserved-data evaluation command was:

```sh
python3 core/tools/experiments/general_expression/evaluate.py \
  --record-schema legacy-v1 \
  /tmp/lingxi-task9/quality-final.jsonl \
  --baseline /tmp/lingxi-task9/quality-baseline.jsonl \
  --controls /tmp/lingxi-task9/controls-final.json \
  --baseline-controls /tmp/lingxi-task9/controls-baseline.json \
  --output /tmp/lingxi-task9/task9-quality-score-focused.json
```

The historical artifacts use the legacy v1 record schema. To re-score them, use the explicit compatibility mode:

```sh
python3 core/tools/experiments/general_expression/evaluate.py --record-schema legacy-v1 \
  /tmp/lingxi-task9/quality-final.jsonl \
  --baseline /tmp/lingxi-task9/quality-baseline.jsonl \
  --controls /tmp/lingxi-task9/controls-final.json \
  --baseline-controls /tmp/lingxi-task9/controls-baseline.json \
  --output /tmp/lingxi-task9/task9-quality-score-focused.json
```

It exited 1. `/tmp/lingxi-task9/task9-quality-score-legacy-v1.json` reports structural `complete: true`, `record_schema: legacy-v1`, `visible_target_recall_available: false`, `quality_passed: false`, and `release_quality_passed: false`. The legacy path preserves the recall metrics of the historical L2 evaluation; current evaluator invalid-rate values are not directly comparable to the preserved pre-fix values. The observed empty results and failed quality thresholds remain real blockers.

## Performance result

The release-target build logs show two distinct outcomes. `/tmp/lingxi-task9/performance-release-target.log` contains the compile failure `unable to resolve Swift module dependency to a compatible module: 'InputController'` for `PersonalExpressionPerformanceTests.swift`, followed by `error: Build failed`. A later attempt, `/tmp/lingxi-task9/performance-release-target2.log`, completed the production build and has process status 0 in `/tmp/lingxi-task9/status`; that does not make the performance semantics pass:

- `/tmp/lingxi-task9/performance-final.log` records `PersonalExpressionPerformanceTests.testFivePersonalExpressionScenarios` failing after 50.360 seconds with eight assertions.
- `/tmp/lingxi-task9/performance-final.json` shows 1,100 missing L2 requests for `full_homophone_bucket`, 1,100 for `maintenance`, and 1 for `continuous_commits`; the two 1,100-request scenarios have no L2 validation/apply samples.
- The artifact records one rejected lifecycle/scheduler event per scenario.
- The exact eight failure messages are preserved in the SDD report at `.superpowers/sdd/2026-11-01-general-expression-learning/task-9-report.md` and in `/tmp/lingxi-task9/performance-final.log`.

`/tmp/lingxi-task9/swift-full-verified.log` remains historical broad-suite evidence and was not rerun. Its known failure includes `CloudL3DispatcherTests.testTimeoutFailsAndCancels`; the release test command also lacks `-Xswiftc -enable-testing`, which is why `VoiceEffectExecutorTests.swift` cannot access the internal `pendingRequestCount` property. No performance or broad Swift-suite success is claimed.

## Main synchronization and focused release build

After the bounded report was written, current local `main` at `3476391` was merged into the candidate by `dd4c26c`. The single `InputController.swift` conflict was resolved by retaining the expression-learning `expressionClock()` path alongside the current main voice changes. The frozen baseline was not rebased or modified.

The focused release target now compiles:

```sh
cd apple/macos
swift build -c release --target NavigationPerformanceTests --jobs 2 -Xswiftc -enable-testing
```

The full release test command still fails before the performance test completes because it does not pass `-Xswiftc -enable-testing`; `VoiceEffectExecutorTests.swift` cannot access the internal `VoiceEffectExecutor.pendingRequestCount`, and the preserved run also contains the `CloudL3DispatcherTests.testTimeoutFailsAndCancels` timeout assertion failure. The performance driver’s previously recorded eight semantic assertion failures remain, so this focused build result does not establish a performance pass.


The control artifacts and focused filter checks passed. The Task 9 acceptance gates did not pass:

1. Synthetic replay has forbidden behavior at learned/published/reloaded.
2. Configured-provider quality has recorded `production-observed-empty` provider attempts and remains below threshold.
3. The performance driver has missing L2 requests, rejected scheduler events, and unmeasured scenarios.

Task 9 therefore remains **INCOMPLETE / BLOCKED**. The feature must not be labeled complete.
