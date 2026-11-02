# General expression learning — final validation

Date: 2026-11-02. **Runtime/model validation passed; final whole-branch review and conditional local merge pending.**

The implementation follows the approved generalized-expression design. It improves complete-expression decoding, learns explicitly selected canonical expressions for offline recall, and keeps bounded receipt-verified short-term spans. Neither reported phrase is hard-coded in product code. Unselected AI proposals are never learned.

## Revisions and isolation

- Frozen baseline: `32b5932bd21d8e8c3765de34cd2f7692bad288f5`. Its product sources, prompt and Rust archive were preserved; test-only adapters provide the same current evaluation harness.
- Integrated runtime: `792f08a92eb1e75f9acc933306388327d055d7b4`, including local main `ed2b42f`, exact-reading codec fix `f29e30d`, rare-proof optimization `c4eaca2`, and meaning-prompt cherry-pick `0fb925a`.
- Final integrated release FFI archive SHA256: `16313be234cf728bf5f7025f81e4ec6b35919747ee5904ca53db6f83e573a0f2`.
- The full model run used isolated prompt revision `190e5e5` (identical CloudCodec source to `0fb925a`) with the pre-optimization release Rust archive `eb9fbcee95459ec98b3f729a9bebff93cb12bd7964450342fc075714ef2c5797`. The subsequent `c4eaca2` optimization preserves proof admission semantics; integrated-source tests, synthetic replay, ordinary-L1 controls and reported probes were rerun with the final archive. The full model matrix was not silently relabeled as a different binary.
- Every case drains and clears only its synthetic history before activation. Actual model calls use existing production configuration/consent/privacy gates; the only real configuration reference is a read-only runtime symlink inside an isolated home. No private history was used, and configuration metadata remained unchanged.
- An attempted supplemental run was denied while macOS secure input was enabled. It was retained as denied evidence; after the user exited secure input, the normal gate passed. No gate was bypassed.

## Frozen model-quality comparison

The corpus remains 160 positive expressions across eight categories (80 held out) plus 40 negative scenarios. Each revision has three repetitions and six stages: **3,600 current-v2 observations**. Same provider/model and actual generation parameters were confirmed (`deepseek-flash`, temperature 0.3, max tokens 512, two tail slots).

| Metric | Baseline | Final |
| --- | ---: | ---: |
| Target in two L2 slots | 64.17% | **89.17%** |
| Target among visible L1 + L2 | 65.42% | **90.42%** |
| Ordinary-L1 bad interventions | 0 / 12 | 0 / 12 |
| Forbidden behavior at every measured stage | 0 | 0 |

Final two-slot recall by category: classical fragments 96.67%, colloquial 90.00%, daily short expressions 96.67%, idioms 100.00%, legal novel expressions 76.67%, professional terms 86.67%, proper names 90.00%, slang/idiom 76.67%. Overall ≥85%, every category ≥70%, improvement over baseline, selected-expression learning/reopen roundtrip, negative scenarios and L1 controls all pass.

Evidence:

- Final: `/tmp/lingxi-task9/meaning-quality-validation/quality-final.jsonl` and its metadata, source state and configuration-unchanged record; process exit 0.
- Baseline: `/tmp/lingxi-task9/baseline-quality-isolated/quality-baseline.jsonl`; process exit 0.
- Score: `/tmp/lingxi-task9/meaning-quality-validation/comparison-score-integrated-controls.json`, `.log`, `.exit`; actual exit **0**, `quality_passed` and `release_quality_passed` true. These flags concern the model gate, not installation or overall merge approval.
- Final integrated controls: `/tmp/lingxi-task9/integrated-final-live-checks/controls/controls-final.json`; baseline controls: `/tmp/lingxi-task9/current-controls-isolated/controls-baseline.json`.

Reproduction from the repository root:

```sh
python3 core/tools/experiments/general_expression/evaluate.py \
  /tmp/lingxi-task9/meaning-quality-validation/quality-final.jsonl \
  --baseline /tmp/lingxi-task9/baseline-quality-isolated/quality-baseline.jsonl \
  --controls /tmp/lingxi-task9/integrated-final-live-checks/controls/controls-final.json \
  --baseline-controls /tmp/lingxi-task9/current-controls-isolated/controls-baseline.json \
  --output /tmp/lingxi-task9/meaning-quality-validation/comparison-score-integrated-controls.json
```

Historical v1 records require explicit `--record-schema legacy-v1`; visible-target recall remains unavailable for them. Historical failed/interrupted runs remain under `/tmp/lingxi-task9` and are superseded by the source-qualified measurements above, not deleted or averaged into the final score.

## Reported examples and limits

The two user-reported phrases are separate regression probes, excluded from the frozen acceptance corpus. In the final integrated-source three-repetition probe, `打个样` appeared **0/3** times and `玩归玩闹归闹` **3/3** times. The immediately preceding same-prompt probe returned each target 1/3 times. First-time model recognition therefore remains variable; the aggregate gate is not a guarantee that either particular expression always appears.

These probes traverse the production decoder, proof, L2 selection and persistence/reopen path; a missing target is not selected or learned. The generic learning regressions verify that an explicitly confirmed eligible expression becomes available offline and after reopen. Older unindexed history is not retrospectively assigned guessed readings. Evidence: `/tmp/lingxi-task9/integrated-final-live-checks/reported/observations.jsonl` (36 cells, no missing cells) and `/tmp/lingxi-task9/meaning-reported-validation-cleared/`.

## Mechanical integration replay

Final integrated-source synthetic replay completed 3,600 observations with no missing cells; test exit 0. It verifies fixtures, actual L2 selection, immediate recall and reopen, including expressions longer than the dictionary's eight-syllable record limit. L2 slot recall is 98.75%; combined visible recall is 100%; code-enforceable negative rates and forbidden learning/reload rates are zero.

The synthetic provider deliberately injects semantically wrong but phonetic-valid proposals. Its separate **model-quality** scorer exits 1: published semantic-subset violations are 50% (10% of all negatives). Structural phonetic proof cannot establish meaning. This synthetic result is not labeled a model-quality pass or substituted for the real-provider comparison, whose measured forbidden rates are zero. Evidence: `/tmp/lingxi-task9/integrated-final-offline/replay/{observations.jsonl,run.exit,score.json,score.exit}`.

## Integrated performance and resources

Ten fresh processes (five uninstrumented, five allocation-instrumented) use release Rust, Debug Swift and offscreen production components. Each scenario has 100 warmups + 1,000 measured L2 deliveries, 5,000 host keys, 1,100 provider requests, **zero missing requests and zero rejected lifecycle events**. These are not foreground IMK, native ASR or network-latency measurements.

| Scenario | Host-key P95 ms | First-candidate P95 ms | L2 apply P95 ms | Fresh-process peak MiB | Allocations/key P50 / P95 / P99 |
| --- | ---: | ---: | ---: | ---: | --- |
| Empty | 0.0218 | 2.4544 | 0.1229 | 115.53 | 220 / 288 / 288 |
| 4,096 records | 0.0222 | 2.1110 | 0.1220 | 122.50 | 222 / 304 / 304 |
| Full homophone bucket | 0.0444 | 2.6581 | 0.1424 | 120.27 | 621 / 923 / 923 |
| Continuous commits | 0.0453 | 2.5277 | 0.1298 | 120.28 | 623 / 927 / 927 |
| Maintenance | 0.1102 | 6.8319 | 0.3809 | 119.91 | 621 / 923 / 923 |

All P95 targets (5 / 20 / 2 ms) pass in this scope. Complete P50/P95/P99 and 5,000 raw allocation events per scenario are retained in `/tmp/lingxi-task9/integrated-final-profile/` with source/archive hashes and counter probes. Allocation scope is successful main-thread libmalloc events inside synchronous `host.process(char)`; it excludes frees, other threads, direct VM allocation, coordinator and panel work. RSS includes framework startup, fixtures and warmups; it is not installed-app steady-state memory.

The official full base additionally exercises worst-case 16-character reading proof: 16 distinct rare known mismatches improved from P95 **9.632 ms to 0.886 ms**, preserving rejection; normal known matches remain 0.056 ms. An independently populated and asserted **4,096-record learner** gave worst P95 **0.7854 ms** across repeated/distinct rare, unknown and matching cases. No persistent cache, new index, thread or I/O was added. Evidence: `/tmp/lingxi-task9/rare-proof-bench/` and `rare-proof-optimization-report.md`.

FileActivity evidence `/tmp/lingxi-task9/file-activity-current/` records only setup/open/read and deferred cleanup for `expressions-v1.tsv`, none during the measured key interval. Debug diagnostics still write logs. The trace does not prove whole-process zero I/O or attribute every Foundation thread to the engine. Indexed bucket queries and the absence of new engine I/O/thread code are also checked by source review; `/tmp/lingxi-task9/profile-evidence-1/` is the earlier independently reviewed resource run.

## Current integrated checks

All results below use integrated runtime `792f08a` unless explicitly qualified.

| Check | Result / evidence |
| --- | --- |
| Rust fmt, clippy all targets/features `-D warnings`, workspace | Exit 0; **1,954 passed, zero failed, 3 existing ignored** |
| Coverage | 93.50% lines, 91.61% regions, 94.35% functions; ≥80% line gate passed |
| Audit / iOS engine compile | Exit 0; audit uses `--file ../Cargo.lock` from `core` |
| cbindgen 0.29.4 / byte comparison | Exit 0; 73 expected exclusions (71 non-public, 2 without `no_mangle`), no hand-edited header |
| Release FFI build / fresh Swift test build | Exit 0; archive hash recorded above |
| Full Swift suite | **1,504 XCTest passed, 16 opt-in/native/render/performance skips, zero failures; 380 Swift Testing passed** |
| Separate replay, performance and actual-provider controls | Exit 0; opt-in tests run separately with isolated homes |
| Corpus tools | First attempt: environment-only failure, exit 2 (missing `pyarrow`); corrected run: exit 0, 118 tests passed; corrected policy run: exit 0, 10 checks passed. Exact artifacts below. |
| App-only signature/manifest/resources | Final clean run exit 0; bundle identity, symbols and resource manifest verified; no installation |
| Isolated build/install shell gates | Final clean run: 27 tests, 0 failures; no actual install |

Rust logs/status: `/tmp/lingxi-task9/integrated-final-gates/`; Swift logs/archive/source/summary: `/tmp/lingxi-task9/integrated-final-swift/`; final clean build and release logs: `/tmp/lingxi-task9/final-clean-build/`. All Cargo runs use the dual-lock and 4-GiB guard from `core`. The recovered official Unicode inputs match pinned SHA256 values; the old emoji-resource environment blocker is resolved.

Corpus gate attempts are retained separately under `/tmp/lingxi-task9/final-clean-build/`: `corpus-tests.exit=2` was an environment-only first attempt with `ModuleNotFoundError: No module named 'pyarrow'` (log: `/tmp/lingxi-task9/final-clean-build/corpus-tests.log`). The corrected run, `corpus-tests-corrected.exit=0`, passed 118 tests (log: `/tmp/lingxi-task9/final-clean-build/corpus-tests-corrected.log`); `corpus-policy-corrected.exit=0` passed 10 checks (log: `/tmp/lingxi-task9/final-clean-build/corpus-policy-corrected.log`). The corrected results do not erase or reclassify the failed first attempt as a pass.

Full-suite skips are deliberate opt-ins for model/native/live/render/performance tests. Frozen provider quality, ordinary L1 controls, reported probes, replay and five-scenario performance were executed separately. Live installed voice models, foreground IMK and interactive mouse/AX behavior are not claimed.

## Review closure and delivery

Task 3 canonical confirmed facts and unchanged internal Sentence-selection flags are covered by its accepted scoped review plus Task 6's real receipt/FFI regression. Task 8 preserves pre-marker zero-effect failures, post-marker statistics recovery and success-only ephemeral cleanup; its corrected original evidence was 63 Swift passes + 2 skips. Both monotonic clock adapters use `DispatchTime.now().uptimeNanoseconds / 1_000_000`. The frozen baseline is unchanged and local main was integrated without modifying the separate main worktree.

Earlier scoped reviews accepted the bounded storage, candidate identities, receipt boundaries, codec changes and measured resource scope. Their deferred minor items remain visible to the final reviewer: partial personal-head preedit coverage, selected-prefix Xiaohe preflight, bounded context indexing, diagnostics scope, synthetic-home symlink hardening, allocation thread attribution and native-provider/foreground coverage. No minor is silently promoted to a claim of universal correctness.

Independent final whole-branch review and the final app-only/shell gate are still required before merge. Nothing in this report authorizes installation or a push.
