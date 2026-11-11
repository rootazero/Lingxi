# Productive Short Phrase L1 Evaluation

- **Date:** 2026-11-08
- **Source head:** `c97073fab3fad2fe3e60239accb8441ba5bc3b37`
- **Status:** `SEARCH PASS / DATA MECHANISM PASS / FORMAL SIX-PROBE GATE BLOCKED`
- **Scope:** generalized productive composition; no prefix rule, phrase allowlist, or special handling for `已输入` / `未输入`.

## Evidence

### Search path

The bounded-history change keeps up to two distinct output histories for the same terminal word and effective context, while preserving the existing total beam width, normal/tail split, sentence generation, and `CandidateEvidence` ranking. Equivalent output histories consume one state quota. Different context placeholders and different legal readings remain distinct.

Offline tests passed:

```text
cargo test -p engine lattice::                         30 passed
cargo test -p engine --test productive_phrases          2 passed
cargo test -p engine --test lattice_prop                1 passed
cargo test -p engine --test candidate_ranking           10 passed
cargo test -p engine --test golden                      25 passed
cargo test -p engine --test shuangpin_input             18 passed
cargo test -p ffi --test l1_productive_phrases          3 passed; 1 ignored (required resources absent)
cargo test -p ffi --test l1_ranking_resources            3 passed
```

The generalized integration fixture excludes complete target phrases and checks two compositions sharing a terminal word reach the first five L1 candidates and retain stable order after incremental rebuild. This is a structural regression, not a claim about live production resources.

The bounded-history implementation retains at most two distinct histories per effective state while
keeping the existing total beam width and normal/tail split. It does not add a prefix rule or a fixed
1+2 preference, so the same mechanism applies to unseen productive short expressions.

### Four-cell status

| Cell | Status | Evidence |
|---|---|---|
| Existing search + existing data | PASS (offline structural only) | engine/lattice/candidate/shuangpin tests; no formal resources |
| Search change + existing data | BLOCKED | formal base/domain resources absent |
| Existing search + retained-vocabulary data | PASS (synthetic mechanism only) | vocabulary consistency and frozen recipe tests |
| Search change + retained-vocabulary data | BLOCKED | no licensed official rebuild and no formal resources |

The table intentionally separates search and data effects. It is not a claim that either change alone
improves the six reported phrases in the production bundle.

### Vocabulary/counting mechanism

The original-vocabulary route was compared with a frozen retained-vocabulary route using an original synthetic corpus (`待归档`, repeated 12 times):

1. The full vocabulary contains a high-weight three-character entry plus its shorter compositional entries.
2. The old `count → pack` route segments all corpus occurrences as the complete three-character entry, then removes that entry during final packing.
3. The retained-vocabulary route removes the three-character entry before counting, then packs without a second membership filter.

The test passed with identical final retained members. The old route has no `<s> → 待` or `待 → 归档` evidence; the retained-vocabulary route has both the sentence-start and bigram evidence, and the packed language model exposes both transitions. This reproduces the vocabulary/counting mismatch mechanism without using production counts or claiming that the synthetic corpus represents real-world frequency.

Test:

```text
cargo test -p lx-build --test vocabulary_consistency  # 2 passed
```

## Blocked gates and limitations

- The formal six-probe acceptance test requires absolute `LINGXI_L1_BASE` and `LINGXI_L1_DOMAIN` resources. Those external `.lx` resources were not available in this worktree, so the acceptance test fails closed with `real resources are required; set LINGXI_REQUIRE_REAL_RESOURCES=1 and provide LINGXI_L1_BASE/LINGXI_L1_DOMAIN`; no six-probe pass is claimed.
- No official counts were rebuilt and no `.lx` artifacts or corpus were added to the repository.
- P50/P95/P99 performance, peak memory, and installed macOS IME acceptance were not measured in this offline task. Rust LLVM coverage passed independently at 91.87% line / 94.52% branch.
- The Swift production replay suite remains active in non-secure hosts but explicitly skips its four panel-dependent tests when Carbon secure input is enabled, because production intentionally hides candidate panels in secure fields. The current host therefore executed 4 tests with 4 skips and 0 failures; this is an environment block, not replay evidence or a live-provider quality claim.
- The data mechanism result authorizes designing a retained-vocabulary export/recount pipeline, but it does not by itself prove that the official licensed data will improve all six probes. Any such pipeline must freeze and verify final membership and pronunciation identity before counting.

## Exploratory QA and Verification Results

| Contract and source | Exact probe / evidence | Expected → observed | Outcome |
|---|---|---|---|
| Generalized L1 history search | guarded engine suites: candidate ranking, golden, lattice property, productive phrases, Xiaohe input | existing contracts → 10 + 25 + 1 + 2 + 18 passed | pass |
| Retained-vocabulary mechanism | guarded lx-build frozen recipe, vocabulary consistency, retained export, report | deterministic frozen members/bytes and stage counters → 2 + 2 + 6 + 2 passed | pass |
| L1 production resource gate | guarded `l1_productive_phrases` | missing required absolute `.lx` resources → explicit failure, not a false pass | blocked |
| L2 semantic evaluator | `python3 -m pytest core/tools/experiments/general_expression/test_evaluate.py -q` plus current/baseline CLI smoke | 28 tests/67 subtests and CLI comparison complete → passed | pass |
| Swift offline replay | isolated synthetic HOME, live-provider flags unset, `GeneralExpressionProductivePhraseTests` | 4 panel tests → 4 skipped under Carbon secure input, 0 failures | blocked by environment |

Coverage limits: official licensed `.lx` resources, live model quality, P50/P95/P99 latency, peak memory, and installed IME acceptance were not run. Full workspace Cargo tests pass with the resource-only six-probe acceptance test explicitly opt-in; that acceptance gate itself remains blocked until the absolute resource paths are supplied. No external state, credentials, model request, or network call was used.
