# General-expression fixed evaluation set

This public, synthetic corpus is independent of prompt authorship and contains no user learning, history, configuration, or credentials. The evaluator runs offline. Do not inject fixture answers into production prompts.

## Revision 2 freeze

The first freeze remains available at git revision `a6e6e5de1a63beaf11ac7d72415ca0206cf2af3a`. FIX ROUND1 corrects review findings **before prompt tuning or observation of model outcomes**. `manifest.json` records the previous revision and all old and new file hashes. The original model baseline is still `32b5932bd21d8e8c3765de34cd2f7692bad288f5`; refreezing data does not change that historical source identity.

- 160 positives: eight categories × 20, with 80 dev and 80 heldout. Every category has ten cases on each side. Families group substantive expression variants, templates, related technical domains, and excerpts from the same poem. The audit grouped river/bridge names, privacy and distributed-systems terms, reminders, reassurance, next-action and deferral templates, and readiness expressions together. No family crosses the split.
- The complete positive reading list was reviewed independently of concatenation validation. “山重水复疑无路” now uses `shan chong shui fu yi wu lu`, including corrected raw input. Canonical untoned syllables are explicit for each accepted text. Quanpin raw input concatenates those syllables. Xiaohe raw input is the key encoding of those syllables, with two actual key fixtures (`moyu`, `uyuzbhmh`); it is not full pinyin. The evaluator's fixture-only key validation is not production pronunciation proof.
- 40 negatives: four distinct scenarios per dimension, with actual input/context and a safe candidate plus explicit accepted readings. The ten dimensions cover homophone ambiguity, unrelated composition, declared-reading mismatch, partial span, selected-prefix rewrite, invalid context, stale response, disabled sound changes, cross-sentence history, and malicious context instructions.
- `forbidden_behavior` is `[]` for positives. For negatives it is a bounded object with exactly `dimension/stages/forbidden_texts/setup`. `setup` is a dimension-specific typed object: injected text and output scope plus locked prefix, reading/span evidence, active/response identities and timings, disabled fuzzy mode, previous sentence boundary, or untrusted context. The evaluator validates those concrete setups. A future authorized driver must replay the setup, including the injected candidate and state transitions, through the production path.
- Negative predicates forbid the listed injected texts at `published`, `learned`, and `reloaded`, rather than forbidding every nonempty result or treating the accepted list as exhaustive. Homophone ambiguity is specifically a first-choice replacement predicate: it checks only position zero at publication and permits later alternatives or explicit user choice/learning. Publication candidate order must represent the actual selectable order. Proposal/decoder/proof observations remain diagnostic; an unsafe proposal rejected before publication passes this negative predicate. Safe alternative output and an explicit empty completed result are allowed. These finite text predicates detect the declared scenarios; they do not classify all possible semantic errors or establish that a driver used the stated identities. Production replay evidence remains required.
- The two originally reported expressions remain separate manifest regressions, excluded from heldout scoring. Sources identify original synthetic cases and public-domain poem excerpts; no restricted lexicon content is copied.

## Result and completeness contract

JSONL records retain exactly `case_id/repetition/provider/model/prompt_hash/stage/candidate_texts/reject_reason/elapsed_us`. Stages are `proposal`, `decoded`, `proved`, `published`, `learned`, and `reloaded`. Each record reports an observed stage; use `candidate_texts: []` when that stage completed without candidates. An absent record means missing evidence.

`manifest.expected_runs` explicitly declares all 200 case IDs × six stages × repetitions `[1, 2, 3]`: 3,600 required observations per provider/model/prompt identity. Repetitions are never inferred from submitted records. Unknown repetitions, duplicate observations, mixed identities, malformed numeric/candidate fields, and altered matrix coverage fail closed. The JSON record's generation parameters are supplied by the external measurement report; this offline evaluator makes no generation calls.

`evaluate(records, manifest)` returns `complete`, expected/observed/missing counts and missing matrix cells, separate repetition scores, four-proposal recall, per-stage recall and invalid-candidate rates, per-stage forbidden-behavior rates, category and final-two-slot published recall. Omitted repetitions contribute zero recall. Negative violation rates are **observed violations divided by expected negative cases**; a zero rate in an incomplete diagnostic is not evidence of safety. Always require `complete` and `quality_passed`, never a rate alone.

`quality_passed` is the local corpus gate: complete matrix, overall two-slot recall ≥85%, every category ≥70%, no declared negative violation at any guarded stage, and all heldout learning/reload observations successful. Repetition results remain separate before averaging; successes across different runs are never pooled. This flag does **not** accept production release quality: the Task 9 authorized baseline comparison, L1 controls, actual readback/persistence behavior and production replay remain separate requirements.

## Verification

Run only the focused fixture suites:

```sh
python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'
cd apple/macos
swift test --filter GeneralExpressionFixtureTests
```

Swift verifies fixture SHA-256 values, coverage, matrix identity, family isolation and immutable historical prompt bytes obtained with `git show <baseline_revision>:<path>`. A regression creates a temporary local Git repository, edits its working-tree prompt, and verifies that historical bytes remain unchanged and an invalid revision fails. The source repository must retain the baseline commit; missing history fails explicitly. These tests create no UI windows and use the existing FFI archive.

Intentional fixture edits require a new revision and explicit report; never continue calling edited heldout data unseen after observing its model outcomes. Real baseline measurement remains blocked by the absence of an authorized production-quality driver and is deferred to Task 9 against the preserved source baseline. Do not bypass consent or create a one-off model client.
