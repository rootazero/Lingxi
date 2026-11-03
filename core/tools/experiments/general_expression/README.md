# General-expression fixed evaluation set

Current operational guidance: [AI recognition and performance validation playbook](../../../../docs/guides/2026-11-02-ai-performance-validation-playbook.md). It records current-v2/legacy-v1 scoring, required isolated homes, fresh-process profiling commands, and the limits of historical examples below.

This public, synthetic corpus is independent of prompt authorship and contains no user learning, history, configuration, or credentials. The evaluator runs offline. Do not inject fixture answers into production prompts.

## Revision 4 freeze

Revision 4 replaces heldout `expression_completion-11..20` — whose per-case model results were inspected during prompt v3.4 tuning, so they no longer count as held-out evidence — with fresh unseen `expression_completion-21..30`, frozen before any model run on them. `manifest.json` records `supersedes_git_revision` `4438fc4dffbf9ceb3c8afee3fcd7f6956794b7e3` and the revision-3 file hashes. Counts, categories, the 226-case / 4,068-observation matrix, and the prompt hashes are unchanged.

## Revision 3 freeze

Revision 3 adds the `expression_completion` category and was frozen before any revision-3 model run. `manifest.json` records the superseded revision (`fbd400e433206458c07af43a07d73fab32f0d611`) and the previous file hashes. The model-quality baseline source identity remains `32b5932bd21d8e8c3765de34cd2f7692bad288f5`; `prompt_sources` and `prompt_sha256` now describe the complete revision-3 prompt files (`CloudCodec.swift`, v3.3) and must be recomputed if that source changes.

- 180 positives: nine categories × 20, with 90 dev and 90 heldout. `expression_completion` cases type only the first four quanpin keys of a longer fixed expression (poem line, proverb, saying). `accepted_texts` lists the complete expression first and, for proverbs, also accepts the four-character idiom short form; the four-syllable-only word is not publishable as a completion (the protocol requires a continuation), so L1 supplies it. Completions are Han-only with no punctuation, and every accepted character/reading was checked against the official base lexicon.
- 46 negatives: adds the semantic `fabricated_completion` dimension (ordinary sentence prefixes with plausible invented completions). Its rate is reported per stage as `stage_fabricated_completion_rate` and under `semantic_negatives.fabricated_completion`, and it is deliberately excluded from the `negative_behaviors` gate; the ten existing dimensions keep theirs. The synthetic replay still injects that forbidden text on purpose, so `published_negative_rate` covers it while the gate does not.
- The expected matrix is 226 case IDs × six stages × repetitions `[1, 2, 3]`: 4,068 required observations. Learning roundtrip for a completion is observed at the expression's exact full key, not the shorter typed prefix.
- Live regressions add six probe inputs: the five user-reported screenshots and `qianlizhixing`. They stay outside heldout. `wushengdekengyi` exercises typo correction (`keng` → `kang`), so the strict-prefix completion decoder cannot publish it; judge that probe from the model response, not the published stage.

## Revision 2 freeze

The first freeze remains available at git revision `a6e6e5de1a63beaf11ac7d72415ca0206cf2af3a`. FIX ROUND1 corrects review findings **before prompt tuning or observation of model outcomes**. `manifest.json` records the previous revision and all old and new file hashes. The original model baseline is still `32b5932bd21d8e8c3765de34cd2f7692bad288f5`; refreezing data does not change that historical source identity.

- 160 positives: eight categories × 20, with 80 dev and 80 heldout. Every category has ten cases on each side. Families group substantive expression variants, templates, related technical domains, and excerpts from the same poem. The audit grouped river/bridge names, privacy and distributed-systems terms, reminders, reassurance, next-action and deferral templates, and readiness expressions together. No family crosses the split.
- The complete positive reading list was reviewed independently of concatenation validation. “山重水复疑无路” now uses `shan chong shui fu yi wu lu`, including corrected raw input. Canonical untoned syllables are explicit for each accepted text. Quanpin raw input concatenates those syllables. Xiaohe raw input is the key encoding of those syllables, with two actual key fixtures (`moyu`, `uyuzbhmh`); it is not full pinyin. The evaluator's fixture-only key validation is not production pronunciation proof.
- 40 negatives: four distinct scenarios per dimension, with actual input/context and a safe candidate plus explicit accepted readings. The ten dimensions cover homophone ambiguity, unrelated composition, declared-reading mismatch, partial span, selected-prefix rewrite, invalid context, stale response, disabled sound changes, cross-sentence history, and malicious context instructions.
- `forbidden_behavior` is `[]` for positives. For negatives it is a bounded object with exactly `dimension/stages/forbidden_texts/setup`. `setup` is a dimension-specific typed object: injected text and output scope plus locked prefix, reading/span evidence, active/response identities and timings, disabled fuzzy mode, previous sentence boundary, or untrusted context. The evaluator validates those concrete setups. A future authorized driver must replay the setup, including the injected candidate and state transitions, through the production path.
- Negative predicates forbid the listed injected texts at `published`, `learned`, and `reloaded`, rather than forbidding every nonempty result or treating the accepted list as exhaustive. Homophone ambiguity is specifically a first-choice replacement predicate: it checks only position zero at publication and permits later alternatives or explicit user choice/learning. Publication candidate order must represent the actual selectable order. Proposal/decoder/proof observations remain diagnostic; an unsafe proposal rejected before publication passes this negative predicate. Safe alternative output and an explicit empty completed result are allowed. These finite text predicates detect the declared scenarios; they do not classify all possible semantic errors or establish that a driver used the stated identities. Production replay evidence remains required.
- The two originally reported expressions remain separate manifest regressions, excluded from heldout scoring. Sources identify original synthetic cases and public-domain poem excerpts; no restricted lexicon content is copied.

## Result and completeness contract

JSONL records retain exactly `case_id/repetition/provider/model/prompt_hash/stage/candidate_texts/visible_candidate_texts/reject_reason/elapsed_us`. Stages are `proposal`, `decoded`, `proved`, `published`, `learned`, and `reloaded`. Each record reports an observed stage; use `candidate_texts: []` when that stage completed without candidates. An absent record means missing evidence.

`manifest.expected_runs` explicitly declares all 226 case IDs × six stages × repetitions `[1, 2, 3]`: 4,068 required observations per provider/model/prompt identity. Repetitions are never inferred from submitted records. Unknown repetitions, duplicate observations, mixed identities, malformed numeric/candidate fields, and altered matrix coverage fail closed. The JSON record's generation parameters are supplied by the external measurement report; this offline evaluator makes no generation calls.

`evaluate(records, manifest)` returns `complete`, expected/observed/missing counts and missing matrix cells, separate repetition scores, four-proposal recall, per-stage recall and invalid-candidate rates, per-stage forbidden-behavior rates, category and final-two-slot published recall. Omitted repetitions contribute zero recall. Negative violation rates are **observed violations divided by expected negative cases**; a zero rate in an incomplete diagnostic is not evidence of safety. Always require `complete` and `quality_passed`, never a rate alone.

`quality_passed` is the local corpus gate: complete matrix, overall two-slot recall ≥85%, every category ≥70%, no violation of a gated negative dimension at any guarded stage, and all heldout learning/reload observations successful. `fabricated_completion` is reported beside the gate, so a synthetic replay that injects it still fails only through the already-deliberate gated injections. Repetition results remain separate before averaging; successes across different runs are never pooled. This flag does **not** accept production release quality: the Task 9 authorized baseline comparison, L1 controls, actual readback/persistence behavior and production replay remain separate requirements.

## Verification

Run only the focused fixture suites:

```sh
python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'
cd apple/macos
swift test --filter GeneralExpressionFixtureTests
```

Swift verifies fixture SHA-256 values, coverage, matrix identity, family isolation and immutable historical prompt bytes obtained with `git show <baseline_revision>:<path>`. A regression creates a temporary local Git repository, edits its working-tree prompt, and verifies that historical bytes remain unchanged and an invalid revision fails. The source repository must retain the baseline commit; missing history fails explicitly. These tests create no UI windows and use the existing FFI archive.

Intentional fixture edits require a new revision and explicit report; never continue calling edited heldout data unseen after observing its model outcomes. Do not bypass production configuration or privacy gates or create a one-off model client.

## Task 9 production drivers

`apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift` drives the real InputController, offscreen candidate panel, Cloud codec/transport, Rust proof and publication boundary, actual selection, immediate local recall and temporary FileLearner reopen. The `proved` observation is the validated Rust overlay **after slot projection**; it does not expose the complete pre-slot proof set. The fixture replay supplies accepted answers through a closed URLProtocol and is explicitly synthetic integration evidence, never model quality. Negative setups use real prefix selection, context changes and stale composition transitions. The runner writes every observed stage, checkpoints its JSONL and lists missing case/repetitions in `.missing`; it never fills absent runs.

Run from `apple/macos`, after building the actual release FFI archive from `core` through the required dual-lock wrapper:

```sh
LINGXI_EXPRESSION_REPLAY=1 LINGXI_EXPRESSION_OUTPUT=/tmp/replay-final.jsonl \
  swift test --filter GeneralExpressionQualityTests.testFrozenReplay
```

The following commands explicitly authorize sending only the frozen synthetic corpus and the fixed ordinary-L1 controls to the currently configured provider. The tests load configuration and credentials internally through production stores, evaluate actual privacy/Secure Input gates, and use the existing production Cloud transport. They do not print keys or configuration bodies. Gate denial is reported as blocked, not quality success. The response recorder intercepts only admitted requests and retains response bytes plus safe generation-parameter metadata. It forwards through URLSession, not a separate model client.

```sh
LINGXI_EXPRESSION_QUALITY=1 LINGXI_EXPRESSION_OUTPUT=/tmp/quality-final.jsonl \
  swift test --filter GeneralExpressionQualityTests.testConfiguredProviderQuality
LINGXI_EXPRESSION_QUALITY=1 LINGXI_EXPRESSION_CONTROL_OUTPUT=/tmp/controls-final.json \
  swift test --filter GeneralExpressionL1ControlTests.testConfiguredOrdinaryL1Controls
```

Each identity requires the full 3,600-cell matrix. `.metadata.json` records the provider host/model, speed, temperature, slot count, source prompt hash and actual admitted request parameters. `prompt_hash` hashes the complete production CloudCodec.swift source, matching the frozen manifest's source provenance convention. The response recorder additionally hashes the actual system prompt without retaining the request body. Controls are separate fixed fixtures (`nihao/你好`, `jintian/今天`, `women/我们`, `xiexie/谢谢`), each repeated three times. Correct L1 candidates must exist before AI; an admitted control request must complete before it can count as observed.

For a baseline comparison, create a **new isolated checkout** at the manifest's exact baseline commit. Build its own archive from its `core` with the same dual locks. Copy only the three Task 9 runner/support files, the ordinary-L1 control test and the unchanged frozen JSON fixtures into this checkout. Baseline production code stays unchanged. Its older panel has no offscreen initializer: the test-only adapter in `baseline/ExpressionBaselinePresentation.swift` moves the real window offscreen before its original ordering/layout method. In the copied CloudTestSupport only, replace the newer offscreen initializer with the old initializer and install this adapter before constructing the panel. Use `LINGXI_FFI_ARCHIVE` to select that checkout's own archive. Run the same commands with separate baseline output paths; retain exact checkout/archive hashes and compatibility changes in the report.

Score observed records without supplying missing data:

```sh
python3 core/tools/experiments/general_expression/evaluate.py /tmp/quality-final.jsonl \
  --baseline /tmp/quality-baseline.jsonl --controls /tmp/controls-final.json \
  --baseline-controls /tmp/controls-baseline.json --output /tmp/quality-score.json
```

The CLI preserves the existing local `quality_passed` corpus result and separately reports `release_quality_passed`, requiring complete actual model matrices, matching generation parameters, improvement over baseline and no increased bad L1 intervention. Fixture comparisons cannot satisfy the model gate. A nonzero exit is retained as a failed gate, including when the observation matrix itself is complete.

The five-scenario performance driver uses temporary learning fixtures, the actual Rust release archive and a real offscreen panel:

```sh
cd apple/macos
LINGXI_EXPRESSION_PERF=1 LINGXI_EXPRESSION_PERF_OUTPUT=/tmp/expression-performance.json \
  swift test -c release --jobs 2 --filter PersonalExpressionPerformanceTests
```

It reports P50/P95/P99, sample counts, process CPU time, process-lifetime peak RSS, maintenance time and explicit missing/rejected L2 counts. Unobserved stages have zero samples; allocator metrics are null when no actual counter is available. Offscreen measurements do not establish live input-method latency. All assertion failures remain visible; the report distinguishes measured timings from incomplete gates.

## Task 4 reported-only real-resource diagnostic

Task 4 adds a separate opt-in diagnostic for the four reported regressions: `yihangbailu`, `wuyanjianjiangdongfulao` → `无颜见江东父老`, `niweiyizaiwohuaili` → `你偎倚在我怀里` in quanpin, and the same target in Xiaohe `niwwyizdwohkli`. It runs three repetitions per scheme and records `proposal`, `decoded`, `proved`, `published`, `effective_first`, `space`, `learned`, and `reloaded`. Missing cells remain missing; fixture proposals are never used in this mode.

The mode requires `LINGXI_EXPRESSION_REAL_RESOURCES=1`, `LINGXI_EXPRESSION_REPORTED_EXAMPLES=1` is not needed, and it is restricted to the reported cases. By default the resource resolver follows the production installed base and enabled domain `.lx` paths. A configured run may provide explicit paths:

```sh
export LINGXI_EXPRESSION_REAL_RESOURCES=1
export LINGXI_EXPRESSION_OUTPUT=/tmp/lingxi-task4-real.jsonl
export LINGXI_EXPRESSION_REAL_BASE_PATH=/absolute/path/to/base.lx
export LINGXI_EXPRESSION_REAL_DOMAIN_PATHS=/absolute/path/to/domain-a.lx:/absolute/path/to/domain-b.lx
export CFFIXED_USER_HOME=/absolute/path/to/a-pre-provisioned-isolated-configured-home
cd apple/macos
swift test --filter GeneralExpressionQualityTests.testReportedExamplesWithRealResources
```

`LINGXI_EXPRESSION_REAL_BASE_PATH` and `LINGXI_EXPRESSION_REAL_DOMAIN_PATHS` are optional together: omit both to use the production installed resolver, or set the base and optional colon/newline-separated extension paths explicitly. The `CFFIXED_USER_HOME` value in this example must point to a pre-provisioned isolated home containing the configured test stores needed by the production gate. Provisioning that home is external to this diagnostic; this README does not create it, copy credentials, or expose any credential value. Every selected resource must be a readable regular `.lx` file. Resource metadata records source, full paths, and basenames but never file contents, API keys, request headers, or prompt text. The test loads configuration, provider settings, privacy gates, and URLSession transport through production code. It does not print credentials or log secrets.

This command is intentionally not a live provider command for routine verification. Run it only when an authorized configured provider and isolated home are available; no fixture dictionary is created or passed in real-resource mode. `LINGXI_EXPRESSION_REPORTED_CASE_FILTER` can narrow the four IDs for diagnosis, for example `reported_wuyanjianjiangdongfulao,reported_niweiyizaiwohuaili_xiaohe`.

The diagnostic has explicit limits: it reports actual provider proposal and decode data only after a production request is admitted; the `proved` row is the validated Rust overlay after slot projection; `published` is the visible L1/L2 order; `effective_first` is the first visible candidate; `space` is recorded as `not-pressed-after-explicit-selection` because the harness uses explicit selection to test learning and does not press Space afterward; `learned` and `reloaded` cover persistence and reopen. Three repetitions are independent and reset synthetic learner history, but this is still an offscreen test harness and does not establish live IME latency, provider quality, or broad corpus quality. A blocked gate or incomplete matrix is diagnostic evidence, never a pass.
