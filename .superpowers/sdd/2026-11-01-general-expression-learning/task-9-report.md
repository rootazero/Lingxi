# Task 9 report — INCOMPLETE / BLOCKED

Date: 2026-11-01
Worktree: `/Volumes/TBU/Workspace/Lingxi/.worktrees/candidate-learning`
Branch: `candidate-learning`
Starting HEAD: `79a890b9adf1ae55f6900aa400d986d953cd44ec`
Known frozen baseline: `32b5932`; initially integrated main: `89c6eac`; current main synchronized by merge commit `dd4c26c` to `3476391`.

Task 9 remains incomplete. This attempt preserved the existing evidence and made only two bounded harness/documentation corrections:

- `core/tools/experiments/general_expression/README.md` now uses the exact control method filter `GeneralExpressionL1ControlTests.testConfiguredOrdinaryL1Controls`, matching the already exact replay and configured-quality filters.
- `core/tools/experiments/general_expression/evaluate.py` no longer has a trailing blank line that failed `git diff --check`.

No product behavior, frozen corpus, thresholds, evaluator quality semantics, or failure evidence was changed. No broad Swift suite or full quality matrix was rerun.

## Passed checks

- Evaluator unit tests:

  ```sh
  python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'
  ```

  Result: exit 0; 14 tests passed.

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

  Result: exit 1. The score is recorded at `/tmp/lingxi-task9/task9-quality-score-focused.json`; the command log is `/tmp/lingxi-task9/task9-quality-score-focused.log`. The score reports `complete: true` for structural row coverage, but `quality_passed: false` and `release_quality_passed: false`. Structural completeness does not turn empty or unobserved provider outcomes into model evidence.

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

## Configured-provider incompleteness

The configured-provider artifacts use model `deepseek-flash` at host `api.deepseek.com`; no credentials, request bodies, or user history are included in this report.

- `/tmp/lingxi-task9/quality-final.jsonl` has 3,600 structural rows, including 465 rows with `reject_reason: production-observed-empty`.
- `/tmp/lingxi-task9/quality-baseline.jsonl` has 3,600 structural rows, including 1,880 rows with `reject_reason: production-observed-empty`.
- `/tmp/lingxi-task9/quality-final.jsonl.metadata.json` and `/tmp/lingxi-task9/quality-baseline.jsonl.metadata.json` record `synthetic_fixture_proposals: false`, but the empty observed cells prevent usable configured-provider quality evidence.
- `/tmp/lingxi-task9/quality-final.jsonl.missing` and `/tmp/lingxi-task9/quality-baseline.jsonl.missing` are empty files. That does not remove the blocker: the unusable rows are present as `production-observed-empty`, and no missing provider response was fabricated or converted into a successful candidate result.

The configured-provider quality result therefore remains incomplete and failed closed. The comparison’s control summaries are complete with zero bad interventions, but that does not override the missing/empty provider evidence or the failed quality gate.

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

`/tmp/lingxi-task9/swift-full-verified.log` is preserved historical broad-suite evidence and was not rerun. Its known unrelated voice `pendingRequestCount` mismatch remains a failure. No performance target or full Swift-suite success is claimed.

## Post-report main synchronization

After this report was first written, the candidate branch was synchronized with the then-current local `main` at `3476391` by merge commit `dd4c26c`. The only merge conflict was in `InputController.swift`; the resolution retained the expression-learning `expressionClock()` path and the current main voice changes. The frozen baseline remains `32b5932`.

A focused release target build now succeeds after that synchronization:

```sh
cd apple/macos
swift build -c release --target NavigationPerformanceTests --jobs 2 -Xswiftc -enable-testing
```

The full release `swift test -c release --filter PersonalExpressionPerformanceTests` still fails while compiling the unrelated voice test target because `VoiceEffectExecutorTests.swift` references `VoiceEffectExecutor.pendingRequestCount`, which is absent from the current source. The previously recorded eight performance assertion failures remain unresolved; no performance pass is claimed.


The current dirty set is the existing Task9 change set: package test-target integration, supporting cloud/host tests, Rust expression behavior/tests, corpus CLI coverage, evaluator/report tooling, Task9 runner/performance files, and the frozen baseline adapter. The two required reports are also Task9 files. No other worktree or the frozen baseline commit was modified.

Task 9 is **INCOMPLETE / BLOCKED** by the synthetic replay forbidden behavior rates, configured-provider response incompleteness, and performance assertion failures. The feature must not be labeled complete.
