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
- The configured-provider metrics remain below threshold: final overall two-slot recall is 0.7625, legal-novel recall is 0.167, slang/idiom recall is 0.633, and learned recall is 0.733. The `.missing` files are empty because all expected observations, including empty results, are represented as rows.

The preserved-data evaluation command was:

```sh
python3 core/tools/experiments/general_expression/evaluate.py \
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
  --output /tmp/lingxi-task9/task9-quality-score-legacy-v1.json
```

The earlier compatibility report says it exited 1; its original log has no retained exit ledger. `/tmp/lingxi-task9/task9-quality-score-legacy-v1.json` reports structural `complete: true`, `record_schema: legacy-v1`, `visible_target_recall_available: false`, `quality_passed: false`, and `release_quality_passed: false`. The legacy path preserves the recall metrics of the historical L2 evaluation; current evaluator invalid-rate values are not directly comparable to the preserved pre-fix values. The observed empty results and failed quality thresholds remain real blockers.

## Performance result

The release-target build logs show two distinct outcomes. `/tmp/lingxi-task9/performance-release-target.log` contains the compile failure `unable to resolve Swift module dependency to a compatible module: 'InputController'` for `PersonalExpressionPerformanceTests.swift`, followed by `error: Build failed`. A later attempt, `/tmp/lingxi-task9/performance-release-target2.log`, completed the production build and has process status 0 in `/tmp/lingxi-task9/status`; that does not make the performance semantics pass:

- `/tmp/lingxi-task9/performance-final.log` records `PersonalExpressionPerformanceTests.testFivePersonalExpressionScenarios` failing after 50.360 seconds with eight assertions.
- `/tmp/lingxi-task9/performance-final.json` shows 1,100 missing L2 requests for `full_homophone_bucket`, 1,100 for `maintenance`, and 1 for `continuous_commits`; the two 1,100-request scenarios have no L2 validation/apply samples.
- The artifact records one rejected lifecycle/scheduler event per scenario.
- The exact eight failure messages are preserved in the SDD report at `.superpowers/sdd/2026-11-01-general-expression-learning/task-9-report.md` and in `/tmp/lingxi-task9/performance-final.log`.

`/tmp/lingxi-task9/swift-full-verified.log` remains historical broad-suite evidence and was not rerun. Its known failure includes `CloudL3DispatcherTests.testTimeoutFailsAndCancels`; the release test build cannot see `VoiceEffectExecutor.pendingRequestCount` because that property is inside `#if DEBUG`. A new release attempt with `-Xswiftc -enable-testing` reproduced the same compile error; testability does not enable `DEBUG`. No performance or broad Swift-suite success is claimed.

## Main synchronization and focused release build

After the bounded report was written, current local `main` at `3476391` was merged into the candidate by `dd4c26c`. The single `InputController.swift` conflict was resolved by retaining the expression-learning `expressionClock()` path alongside the current main voice changes. The frozen baseline was not rebased or modified.

The focused release target now compiles:

```sh
cd apple/macos
swift build -c release --target NavigationPerformanceTests --jobs 2 -Xswiftc -enable-testing
```

The full release test command still fails during compilation because `VoiceEffectExecutor.pendingRequestCount` is inside `#if DEBUG`, including when `-Xswiftc -enable-testing` is supplied. The preserved broad run also contains the `CloudL3DispatcherTests.testTimeoutFailsAndCancels` timeout assertion failure. The performance driver’s previously recorded eight semantic assertion failures remain, so this focused build result does not establish a performance pass.


The control artifacts and focused filter checks passed. The Task 9 acceptance gates did not pass:

1. Synthetic replay has forbidden behavior at learned/published/reloaded.
2. Configured-provider quality has recorded `production-observed-empty` provider attempts and remains below threshold.
3. The performance driver has missing L2 requests, rejected scheduler events, and unmeasured scenarios.

Task 9 therefore remains **INCOMPLETE / BLOCKED**. The feature must not be labeled complete.

## 2026-11-02 harness/integration follow-up (`64f906a` base)

The single-writer follow-up adds a product preedit fix and concrete harness corrections. Personal-expression heads that did not match a static lattice sentence were rendered Raw, so the L2 scheduler had no canonical request pinyin. The Engine fix uses the recalled expression's proven canonical boundaries; its new FileLearner regression covers quanpin, Xiaohe, alternate segmentation and nine syllables. This Rust change is **not yet compiled/verified**: the mandated dual-lock/4 GiB wrapper never reached cargo. The owned queued job was stopped, with no lock removal or bypass. A fresh release FFI archive and subsequent performance/dedup validation remain required.

The performance fixture's separate `tag=71` stale-result rejection is fixed by using production coordinator activation and reporting actual continuous commits. A forwarding backend adapter records exact errors without suppressing concrete-bridge lifecycle behavior. Against the same pre-fix release archive, all five scenarios now have zero rejected events; the three missing-request assertions still fail (1,100 full bucket, 1,100 maintenance, one continuous commit). This is diagnostic evidence, not a performance pass.

The real-FFI preflight establishes that all 200 fixture dictionaries load and all four selected prefixes exist. The controller harness now owns a temporary config store and excludes optional bundled English/emoji resources; headless test processes use an isolated Foundation home. The old external-config-dependent failure cannot be attributed to a particular user setting without inspecting prohibited real config/history. All four controller prefix setups now pass without changing assertions or the paging bound. Long homophone distractors compose from valid dictionary chunks of at most eight syllables. Learning now requires a real L2 selection payload, with no L1 fallback.

Fresh final evidence under `/tmp/lingxi-task9/owner-fix/`:

| Check | Result and evidence |
| --- | --- |
| Swift build | `swift-build6.log/.exit`: exit 0; Debug Swift linked to the existing release Rust archive |
| Dictionary/controller prefix preflight | `fixture6.log/.exit`: 1 test passed, exit 0 |
| Frozen synthetic replay | `replay7.log/.exit`: 1 test passed in 81.663 seconds; 3,600 actual records, no missing cells |
| L2 selection/persistence | `replay7.jsonl`: 477 nonempty learned and reloaded observations each, including 54 reloaded observations longer than eight characters |
| Replay scoring | `replay7-score.json/.exit`: exit 1; slot recall 0.9875, combined visible recall 1.0; published forbidden behavior 0.1 (semantic subset 0.5), code-enforceable 0.0, learned/reloaded forbidden behavior 0.0; **quality still fails** |
| Performance lifecycle | `perf-lifecycle5.json/.log/.exit`: exit 1 with three missing-request assertions; lifecycle rejection counts all zero |
| Evaluator unit tests | `evaluator-tests.log/.exit`: 16 passed, exit 0 |
| Legacy compatibility reevaluation | `quality-score-legacy-v1.json/.log/.exit`: actual exit 1 retained; original artifacts not overwritten |
| Guarded Rust checks/build | `rust-verify.blocked.txt`: no cargo command executed; no fresh archive or Rust test pass |

All Swift evidence above uses the pre-change archive SHA-256 `752f5e36463c048a7752c7ea287abb73c01fe901bf44b989e8e394c660f7ee7c`. Earlier red/invalid diagnostic attempts and reviews are retained, including `prior-doc-review.out`; no model-quality, release-latency, full-suite, or app-only pass is claimed. The detailed causes, exact commands, limitations and restart commands are appended to `.superpowers/sdd/2026-11-01-general-expression-learning/task-9-report.md`. No real credentials, history, network run, install, push, merge, baseline change, or other-worktree mutation occurred in this follow-up.

## Guard-restored fresh-archive verification (`8f9626a` follow-up)

The repaired external wrapper now completes its dual-lock cleanup while retaining the 4 GiB guard. All cargo commands below ran through it from `core/`. The controller's initial failing regression exposed a test precondition error: a legitimate static `先` can outrank learned `西安` for `xian`. Ranking is unchanged. The regression now tests an actual personal head for ambiguous `xianxian` → `xi an xi an`; the alternate-reading test also verifies that `xian` retains static `先` first while learned `西安` remains selectable with its own canonical reading. Two controller rustfmt changes are included.

Fresh evidence is under `/tmp/lingxi-task9/owner-resume/`, with exact commands in `rust.sh` and `swift.sh` and retained logs/exit ledgers. The rebuilt candidate release FFI archive SHA-256 is `41795ec32a34955503b5d81c7be2323df7fdd4d2821221f18d966852032cce96`.

| Check | Fresh result |
| --- | --- |
| `cargo fmt --all --check` | Exit 0 |
| Focused learning candidate/expression binaries | 21 passed, zero failed/ignored |
| `cargo test --locked --offline -p engine -p ai` | 841 passed, zero failed; one existing ignored release-only `navigation_perf` benchmark |
| Scoped clippy, all targets/features, `-D warnings` | Learning/engine/AI/FFI passed, exit 0 |
| `cargo build --locked --offline -p ffi --release` | Exit 0; fresh archive above |
| Debug Swift build linked to fresh release Rust | Exit 0; test products relinked |
| Dictionary/controller prefix preflight and production dedup | One test each passed, exits 0 |
| Five-scenario performance | One test passed in 38.372 seconds; all five have 1,100 provider requests, zero missing/rejected events, 1,000 measured accepted L2 deliveries |
| Frozen synthetic replay | One test passed in 78.826 seconds; 3,600 rows, no missing cells; 477 learned/reloaded nonempty rows each, including 54 long reload observations |
| Replay scorer | Exit **1**; completeness/roundtrip true, slots 0.9875, combined visible 1.0; forbidden published 0.1 overall / 0.5 semantic subset, code-enforceable and learned/reloaded forbidden rates zero |

The worst observed P95 across the five scenarios is 0.091667 ms for host keys, 6.954542 ms for offscreen first candidates, and 0.465208 ms for L2 validate/apply, within 5/20/2 ms in this Debug Swift + release Rust fixture scope. `performance.json` retains each scenario's P50/P95/P99, CPU and process-lifetime peak RSS; per-key allocation counts remain unavailable. Runs use an isolated synthetic Foundation home, closed local transport fixtures and offscreen production components. No model/network call, real config/history access, delegates, main/other-worktree mutation, installation, push or merge occurred. The frozen corpus, thresholds and product prompt are unchanged.

The earlier unverified Rust and missing-request blockers are resolved. **Task 9 remains incomplete:** synthetic semantic quality still fails, configured-provider quality and broader/app-only acceptance remain open, and these measurements do not establish release Swift or foreground IMK latency. The unrelated DEBUG-only release Swift test-property compilation issue remains. Detailed commands, full P95 table and limits are appended to the Task 9 report.
