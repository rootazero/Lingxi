# General-expression fixed evaluation set

These files freeze a public, synthetic evaluation corpus independent from prompt authorship. They contain no real user learning/history/configuration or credentials and the evaluator is offline. Cases are accepted examples, not a prompt library: do not inject answers or fixture content into production prompts.

## Frozen contents

- 160 positive cases: 8 categories × 20. `dev.json` has 80 and `heldout.json` has 80. Related expressions share a family ID (classical excerpts share their source poem), and no family crosses the split; the heldout split is frozen before prompt tuning and is for final evaluation only.
- 40 separate negative cases cover homophone ambiguity, unrelated concatenation, wrong declared reading, partial-span substitution, selected-prefix rewrite, stale context/reply, unconfigured sound change, cross-sentence history, and malicious context instructions. Every negative has an explicit forbidden behavior and an empty accepted set.
- The two originally reported expressions are regression-only examples in the manifest and are excluded from heldout scoring.
- `accepted_readings` explicitly stores canonical, untoned pinyin syllables for every accepted text. `raw_input` is the syllable concatenation; evaluation never guesses readings from answer text.
- Sources identify author-created synthetic cases; classical fragments are public-domain excerpts from the named works, not copied from restricted lexicons.

The JSONL result contract is `case_id/repetition/provider/model/prompt_hash/stage/candidate_texts/reject_reason/elapsed_us`. Stages are `proposal`, `decoded`, `proved`, `published`, `learned`, and `reloaded`. In particular, a proposal alone does not count as published recall. `evaluate(records, manifest)` validates records against the hash-verified fixtures and returns heldout proposal recall, published recall, published negative rate, and per-stage case counts. The report includes four-proposal recall, per-stage recall and invalid-candidate rates, final two-slot published recall, and the published negative-case rate. Repetitions are scored separately and then averaged so stochastic successes cannot be pooled into one apparent perfect run; mixed provider/model/prompt identities are rejected rather than combined. It has no network, model, or production-consent behavior.

## Verify locally

From repository root, run:

```sh
python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'
swift test --package-path apple/macos --filter GeneralExpressionFixtureTests
```

`manifest.json` pins the BASE revision, production prompt-source SHA-256 values, every corpus file SHA-256, categories, split sizes, record fields, and stage vocabulary. Intentional fixture edits require a new manifest and an explicit frozen-set review; never edit cases after inspecting heldout model results. Real production baseline measurement is deferred to Task 9 because Task 1 has no usable authorized production quality driver; do not bypass consent or create a one-off model client.
