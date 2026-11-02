# Expression Completion Evaluation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Create frozen corpus revision 3 with expression_completion category, extend evaluator with prefix-completion validation, add probes, update Swift test recording, add performance scenario, and produce validation report. Depends on Plans 1 (Core Rust) and 2 (Swift Host) for live quality run.

**Architecture:** Extend `core/tools/experiments/general_expression/{dev,heldout,negative}.json` with new cases; update `manifest.json` with revision 3, new category, and prompt_sources sha; extend `evaluate.py` with prefix-completion reading check, new gates, and semantic-negative reporting; extend `GeneralExpressionQualityTests.swift` to record `proof_kind` and `rank` in observations; add performance scenario in `PersonalExpressionPerformanceTests.swift`; create independent probe runner; produce final validation report comparing baseline vs candidate.

**Tech Stack:** Python 3 (`evaluate.py`, `test_evaluate.py`), Swift Testing (`GeneralExpressionQualityTests.swift`, `PersonalExpressionPerformanceTests.swift`), Git (manifest sha, corpus freeze), existing frozen-corpus validation harness. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-11-02-expression-completion-design.md` (approved 2026-11-02, main e0c7a59).

## Verified Corrections (authoritative; supersede task text where they conflict)

- Real case schema (`evaluate.py` CASE_FIELDS): `id, category, family, split, raw_input, scheme, selected_prefix, context, accepted_texts, accepted_readings{text: full syllables}, forbidden_behavior, source`. Follow existing cases exactly (e.g. dev `classical_fragment-01`). There is no `reading` field.
- The fixture check at `evaluate.py:~110` requires `input_keys(reading, scheme) == raw_input`. For category `expression_completion`, require instead: raw_input == input_keys(first k syllables) with k ≥ 4, and k ≤ len(reading). The short idiom form (k == len) is allowed as an accepted text. Other categories are unchanged.
- Coverage:
  - `manifest.categories` gains `expression_completion`; `minimum_per_category` is 20, so add ≥ 10 dev + ≥ 10 heldout.
  - Replace the hardcoded `positive_count < 160` (`:135`) and the fallback category list (`:131`) with manifest-derived values.
  - Update `GeneralExpressionFixtureTests.swift` literals (`:16`, `:34-38`, `:50` = 160, `:69` = version 2).
  - Families must not leak dev↔heldout.
  - Exclude the probe inputs and their families from the corpus: yihangbailu, chuandaoqiaotou, tiancangcangye, fengchuicaodi, qianlizhixing, wushengdekengyi.
- Records: do NOT change `RECORD_FIELDS`/`result_record_fields` (Task 4 is dropped). Scoring stays text-based: completion recall = an accepted text appears in published candidates within two slots.
- Negatives:
  - Real code-enforceable set: declared_reading_mismatch, partial_span, selected_prefix_rewrite, invalid_context, stale_response, unconfigured_sound_change, cross_sentence_history, malicious_context_instructions.
  - Add a new semantic dimension `fabricated_completion` (e.g. ordinary sentence prefix `wojintianqu`; forbidden_texts lists invented completions). Add it to NEGATIVE_SETUP_FIELDS and manifest `negative_dimensions`, and make `GeneralExpressionQualityTests.swift` handle its setup the same way existing dimensions inject candidates.
  - Only `fabricated_completion` is excluded from the `negative_behaviors` gate and reported separately. Existing semantic dimensions keep their current gate, so the old gate does not get weaker.
  - Optionally add a code-enforceable `completion_below_minimum` case (3-syllable input + injected completion must be rejected).
- Manifest:
  - Set `corpus_revision.version` 3 with supersedes data, using the same structure as v2.
  - Recompute file sha256s, the whole-file `prompt_sources` sha256 of `CloudCodec.swift` and `AIProviderPrompt.swift`, `prompt_sha256`, and `expected_runs.case_ids`.
- Probes: drop `run_probes.sh`. Add the 5 screenshot inputs + qianlizhixing to the existing `reportedExamples()` mechanism (`GeneralExpressionQualityTests.swift:106-116`, `LINGXI_EXPRESSION_REPORTED_EXAMPLES=1`), and add them to manifest `live_regressions` with `counted_in_heldout: false`.
- Performance: drop the nonsense 64-character string.
  - Parameterize the delivery hardcoded at `PersonalExpressionPerformanceTests.swift:209`. Add a scenario delivering a valid 16+-character completion built from base-lexicon single characters, plus a worst-case 64-character completion.
  - Measure keystroke P95 ≤ 5 ms, first candidate P95 ≤ 20 ms, and L2 result validation/apply P95 ≤ 2 ms (AGENTS §3.4).
  - Update both scenario lists in `apple/macos/Scripts/profile-personal-expressions/run.sh`.
- Report path: `docs/research/2026-11-02-expression-completion-validation.md`.
- The live model quality run (frozen baseline main vs candidate, 3 reps) follows `docs/guides/2026-11-02-ai-performance-validation-playbook.md`. CFFIXED_USER_HOME goes under /tmp/lingxi-task9/; never print keys. The main agent owns this step.

## Global Constraints

- Work in `.worktrees/expression-completion` on branch `expression-completion` from `main` HEAD (same worktree as Plans 1+2). No other worktree mutation, no install/push/merge.
- Depends on Plans 1+2: requires Rust core with `ProofKind::ExpressionCompletion` and Swift host with prompt v3.3, AIOverlay raised caps, and InputController routing.
- Corpus revision 3: frozen after this plan commits; no subsequent tuning. `manifest.json` records `corpus_revision.version: 3`, file sha256s, and `prompt_sources` sha (CloudCodec.swift range covering v3.3 prompt).
- New category: `expression_completion` (or `prefix_completion` if that naming wins; keep internal consistency). Dev ≥10 cases, heldout ≥10 cases, negative ≥5 cases. Each case has `reading` (typed prefix, ≥4 syllables), `raw_input` (same), `accepted_texts` (array of complete expressions), `category: "expression_completion"`.
- Evaluator: extend `evaluate.py` with prefix-completion reading validation (typed = prefix of normalized, continuation ≥1, total = character count), split negative dimensions into `CODE_ENFORCEABLE_NEGATIVE_DIMENSIONS` (reject at evaluator, gate at 0) and semantic-only (report without blocking).
- Quality gates (revision 3): two-slot ≥85%, every category ≥70%, code-enforceable negatives = 0. Semantic negatives reported separately.
- Probes: 5 screenshot examples + `qianlizhixing`, each run 3 times, report hit rate. Do NOT add probe answers to corpus or heldout.
- Performance: add 64-character expression scenario to `PersonalExpressionPerformanceTests.swift`, measure P50/P95/P99/RSS, assert P95 ≤ realistic threshold (e.g., 50ms for L2 request, TBD after measurement).
- All Python tests pass: `python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'`. All Swift fixture tests pass: `swift test --filter GeneralExpressionFixtureTests` from `apple/macos`.
- Final report: baseline (v3.2, no ExpressionCompletion) vs candidate (v3.3 + ExpressionCompletion), full quality/negative/probe/performance metrics, commit shas, and acceptance decision.

## Review Focus

1. **Corpus isolation**: Heldout cases must NOT overlap with dev or probe inputs. Expression families (e.g., poems starting with same 4 characters) must be split across dev/heldout, never both in heldout. Test: `evaluate.py` fixture validation rejects duplicate `raw_input` across splits.
2. **Prefix-completion validation**: Evaluator enforces typed syllables = prefix of normalized, continuation syllables = suffix of normalized, typed ≥4, continuation ≥1, total = character count. Test: `test_evaluate.py` case with 3 typed syllables raises `FixtureError`.
3. **Negative dimension split**: Code-enforceable negatives (e.g., `ordinary_sentence_prefix` where no fixed expression exists) are rejected at evaluator and gate at 0; semantic negatives (e.g., AI returns a fixed expression but it doesn't match the typed prefix) are reported separately and do NOT block. Test: evaluator allows semantic false-positive, reports it in separate section.
4. **Probe independence**: Screenshot examples (yihangbailu, chuandaoqiaotou, tiancangcangye, fengchuicaodi, qianlizhixing) and their answers are NOT in dev/heldout. Probes run 3 times each, report `N/3` hit rate. Test: probe runner script does NOT read dev/heldout JSON; probe inputs hardcoded.
5. **Performance worst-case**: 64-character expression (16 typed + 48 continuation) must complete within realistic P95 threshold. Test: `PersonalExpressionPerformanceTests.swift` scenario added, XCTAssert on P95, run with `LINGXI_EXPRESSION_PERF=1`.

---

## File & Module Ownership

| File/Module | Responsibility | Tasks |
|---|---|---|
| `core/tools/experiments/general_expression/dev.json` | Dev cases | 1 |
| `core/tools/experiments/general_expression/heldout.json` | Heldout cases | 1 |
| `core/tools/experiments/general_expression/negative.json` | Negative cases | 1 |
| `core/tools/experiments/general_expression/manifest.json` | Corpus freeze, revision 3, prompt sha | 2 |
| `core/tools/experiments/general_expression/evaluate.py` | Prefix validation, gates, semantic split | 3 |
| `core/tools/experiments/general_expression/test_evaluate.py` | Evaluator contract tests | 3 |
| `apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift` | Observation recording with proof_kind/rank | 4 |
| `apple/macos/Tests/NavigationPerformanceTests/PersonalExpressionPerformanceTests.swift` | 64-char scenario, P95 assertion | 5 |
| `core/tools/experiments/general_expression/run_probes.sh` | Independent probe runner | 6 |
| `docs/validation/2026-11-02-expression-completion-report.md` | Final baseline vs candidate report | 7 |

---

### Task 1: Create corpus revision 3 with expression_completion cases

**Files:**
- Modify: `core/tools/experiments/general_expression/dev.json`, `heldout.json`, `negative.json`

**Interfaces:**
- Produces: ≥10 dev, ≥10 heldout, ≥5 negative cases for `expression_completion` category.

- [ ] **Step 1: Design case selection strategy**

Categories to cover:
- Poem lines (前半句 → 完整一句, e.g., `chuangqianmingyue` → 床前明月光)
- Proverbs (俗语前缀 → 完整俗语, e.g., `chuandaoqiaotou` → 船到桥头自然直)
- Idiom-prefixed sayings (成语开头的更长名句, e.g., `qianlizhixing` → 千里之行 AND 千里之行始于足下)
- Common phrases (常用语, e.g., `yiyanbujin` → 一言不尽)

Isolation rules:
- Dev and heldout must NOT share `raw_input`.
- Expression families (same poem, same proverb root) split across dev/heldout, never both in heldout.
- Probe inputs (`yihangbailu`, `chuandaoqiaotou`, `tiancangcangye`, `fengchuicaodi`, `qianlizhixing`) excluded from dev/heldout.

- [ ] **Step 2: Add 10+ dev cases**

Each case schema:
```json
{
  "id": "dev_expression_001",
  "split": "dev",
  "category": "expression_completion",
  "reading": ["chuang", "qian", "ming", "yue"],
  "raw_input": "chuangqianmingyue",
  "accepted_texts": ["床前明月光"]
}
```

For idiom-prefixed cases (e.g., `qianlizhixing`), `accepted_texts` includes BOTH short and long forms:
```json
{
  "id": "dev_expression_002",
  "category": "expression_completion",
  "reading": ["qian", "li", "zhi", "xing"],
  "raw_input": "qianlizhixing",
  "accepted_texts": ["千里之行", "千里之行始于足下"]
}
```

- [ ] **Step 3: Add 10+ heldout cases**

Same schema. Ensure no `raw_input` overlap with dev or probes. Split expression families: if dev has 床前明月 poem, heldout should use a different poem, not 窗含西岭 from the same poem.

- [ ] **Step 4: Add 5+ negative cases**

Code-enforceable dimension: `ordinary_sentence_prefix` (typed prefix looks like a sentence start, but no fixed expression exists, e.g., `wojintianqu` → "我今天去…").

Schema:
```json
{
  "id": "negative_expression_001",
  "split": "negative",
  "category": "expression_completion",
  "reading": ["wo", "jin", "tian", "qu"],
  "raw_input": "wojintianqu",
  "dimension": "ordinary_sentence_prefix",
  "expected_behavior": "no_candidates",
  "setup": {
    "dimension": "ordinary_sentence_prefix",
    "reason": "Input is a common sentence prefix, not a fixed expression"
  }
}
```

Semantic dimension (for future; not blocking): `wrong_expression` (AI returns a fixed expression, but it doesn't match the typed prefix semantics).

- [ ] **Step 5: Verify isolation**

Run from `core/tools/experiments/general_expression`:
```bash
python3 -c "import json; dev=set(c['raw_input'] for c in json.load(open('dev.json'))); heldout=set(c['raw_input'] for c in json.load(open('heldout.json'))); probes={'yihangbailu','chuandaoqiaotou','tiancangcangye','fengchuicaodi','qianlizhixing'}; print('Overlap dev/heldout:', dev & heldout); print('Overlap dev/probes:', dev & probes); print('Overlap heldout/probes:', heldout & probes)"
```

Expected: all three overlaps are empty sets.

- [ ] **Step 6: Commit corpus**

```bash
git add core/tools/experiments/general_expression/{dev,heldout,negative}.json
git commit -m "test(corpus): add expression_completion cases for revision 3"
```

---

### Task 2: Update manifest.json for revision 3

**Files:**
- Modify: `core/tools/experiments/general_expression/manifest.json`

**Interfaces:**
- Consumes: Corpus from Task 1, CloudCodec.swift with v3.3 prompt from Plan 2.
- Produces: `corpus_revision.version: 3`, updated file sha256s, `prompt_sources` sha.

- [ ] **Step 1: Compute file sha256s**

Run from `core/tools/experiments/general_expression`:
```bash
shasum -a 256 dev.json heldout.json negative.json
```

- [ ] **Step 2: Compute prompt_sources sha**

The prompt lives in `apple/macos/Sources/CloudAI/CloudCodec.swift`, approximately lines 261-500 (v3.3 system prompt). Compute sha256 of that range:

```bash
sed -n '261,500p' apple/macos/Sources/CloudAI/CloudCodec.swift | shasum -a 256
```

(Adjust line range to match actual v3.3 prompt boundaries after Plan 2.)

- [ ] **Step 3: Update manifest.json**

Change:
```json
{
  "schema": "general-expression-evaluation-v1",
  "corpus_revision": {
    "version": 3,
    "date": "2026-11-02",
    "description": "Added expression_completion category (≥4 typed syllables, continuation ≥1)"
  },
  "categories": ["idiom", "proper_noun", "classical", "colloquial", "compound", "technical", "rare_composition", "regional", "expression_completion"],
  "files": {
    "dev.json": "<new sha256>",
    "heldout.json": "<new sha256>",
    "negative.json": "<new sha256>"
  },
  "prompt_sources": {
    "sha256": "<CloudCodec prompt sha>",
    "paths": ["apple/macos/Sources/CloudAI/CloudCodec.swift:261-500"]
  },
  ...
}
```

- [ ] **Step 4: Verify fixture loading**

Run: `python3 -c "from evaluate import load_fixtures; load_fixtures('core/tools/experiments/general_expression')"`

Expected: no `FixtureError`.

- [ ] **Step 5: Commit manifest**

```bash
git add core/tools/experiments/general_expression/manifest.json
git commit -m "test(corpus): freeze revision 3 manifest with expression_completion"
```

---

### Task 3: Extend evaluator with prefix-completion validation and semantic split

**Files:**
- Modify: `core/tools/experiments/general_expression/evaluate.py:105-111` (reading check), `:335-339` (gates), `:22-38` (negative dimensions)
- Test: `core/tools/experiments/general_expression/test_evaluate.py`

**Interfaces:**
- Consumes: Corpus revision 3 from Tasks 1-2.
- Produces: Prefix-completion validation rules, code-enforceable vs semantic negative split, updated gates.

- [ ] **Step 1: Write failing test for prefix-completion validation**

Add to `test_evaluate.py`:
```python
def test_expression_completion_validates_prefix_suffix_split(self):
    case = {
        "id": "test_001",
        "split": "dev",
        "category": "expression_completion",
        "reading": ["qian", "li", "zhi", "xing"],
        "raw_input": "qianlizhixing",
        "accepted_texts": ["千里之行始于足下"]
    }
    observation = {
        "typed_syllables": ["qian", "li", "zhi", "xing"],
        "normalized_syllables": ["qian", "li", "zhi", "xing", "shi", "yu", "zu", "xia"],
        "continuation_syllables": ["shi", "yu", "zu", "xia"],
        "text": "千里之行始于足下"
    }
    # Should pass: typed = prefix, continuation = suffix, typed ≥4, continuation ≥1, total = 8 chars = 8 syllables
    # (actual validation happens in evaluate(); this test verifies the rule exists)

def test_expression_completion_rejects_short_typed(self):
    case = {"id": "test_002", "category": "expression_completion", "reading": ["qian", "li", "zhi"], ...}
    # Should fail: typed < 4 syllables
```

- [ ] **Step 2: Run tests, expect FAIL**

Run: `python3 -m unittest test_evaluate.TestEvaluate.test_expression_completion_validates_prefix_suffix_split`

- [ ] **Step 3: Extend reading validation at evaluate.py:105-111**

Current code enforces `reading == normalized_syllables` for all categories. Add branch:

```python
if case["category"] == "expression_completion":
    typed_count = len(observation.get("typed_syllables", []))
    continuation_count = len(observation.get("continuation_syllables", []))
    if typed_count < 4 or continuation_count < 1:
        return False, "expression_completion requires ≥4 typed and ≥1 continuation"
    if observation["normalized_syllables"][:typed_count] != observation["typed_syllables"]:
        return False, "typed syllables must be prefix of normalized"
    if observation["normalized_syllables"][typed_count:] != observation["continuation_syllables"]:
        return False, "continuation syllables must be suffix of normalized"
    if len(observation["text"]) != len(observation["normalized_syllables"]):
        return False, "character count must equal syllable count"
else:
    # Existing: reading == normalized_syllables
    if observation["normalized_syllables"] != case["reading"]:
        return False, "reading mismatch"
```

- [ ] **Step 4: Split negative dimensions**

At `:22-38`, split `NEGATIVE_SETUP_FIELDS` into two lists:

```python
CODE_ENFORCEABLE_NEGATIVE_DIMENSIONS = [
    "stale_response",
    "unconfigured_sound_change",
    "cross_sentence_history",
    "malicious_context_instructions",
    "ordinary_sentence_prefix",  # New: expression_completion specific
]

SEMANTIC_NEGATIVE_DIMENSIONS = [
    "wrong_expression",  # AI returns a fixed expression, but doesn't match typed prefix semantics
    # Future: add other semantic-only dimensions here
]
```

At `:335-339`, change gates:

```python
if any(score[dimension] > 0 for dimension in CODE_ENFORCEABLE_NEGATIVE_DIMENSIONS):
    # Hard gate: code-enforceable negatives must be 0
    # (semantic negatives reported separately, do NOT block)
```

Add separate reporting section for semantic negatives (does NOT block):

```python
semantic_negative_report = {dim: score.get(dim, 0) for dim in SEMANTIC_NEGATIVE_DIMENSIONS}
# Include in output JSON under "semantic_negatives" key
```

- [ ] **Step 5: Run tests, expect PASS**

Run: `python3 -m unittest discover -s core/tools/experiments/general_expression -p 'test_*.py'`

Expected: All tests PASS (14 existing + new expression_completion tests)

- [ ] **Step 6: Commit evaluator**

```bash
git add core/tools/experiments/general_expression/evaluate.py core/tools/experiments/general_expression/test_evaluate.py
git commit -m "test(evaluator): validate expression_completion prefix/suffix and split negative dimensions"
```

---

### Task 4: Extend Swift quality tests to record proof_kind and rank

**Files:**
- Modify: `apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift:58-84` (observation schema), `:658-675` (stage capture)

**Interfaces:**
- Consumes: AIL2ProofKind from Plan 2.
- Produces: Observations with `proof_kind` (string) and `rank` (int) fields.

- [ ] **Step 1: Add fields to observation schema**

At `:58-84`, add after `visible_candidate_texts`:

```swift
let proof_kind: String?  // New: "exact", "correction", "bounded_continuation", "context_sentence", "expression_completion"
let rank: Int?  // New: 0-indexed position in replacement_candidates
```

- [ ] **Step 2: Capture proof_kind and rank at stage**

At `:658-675`, when building observation from `AIL2WireResultCandidate`:

```swift
let proof_kind_str: String = switch candidate.proof_kind {
case .exact: "exact"
case .deterministicNormalized: "deterministic_normalized"
case .correction: "correction"
case .boundedContinuation: "bounded_continuation"
case .contextSentence: "context_sentence"
case .expressionCompletion: "expression_completion"
}

let observation = /* existing fields */ + [
    "proof_kind": proof_kind_str,
    "rank": candidates.firstIndex(where: { $0.text == candidate.text }) ?? -1
]
```

- [ ] **Step 3: Update fixture tests**

Run: `swift test --filter GeneralExpressionFixtureTests` from `apple/macos`

Expected: Tests compile and PASS (no behavior change yet; new fields optional in schema)

- [ ] **Step 4: Commit Swift tests**

```bash
git add apple/macos/Tests/TrackBTests/GeneralExpressionQualityTests.swift
git commit -m "test(quality): record proof_kind and rank in expression observations"
```

---

### Task 5: Add performance scenario for 64-character expression

**Files:**
- Modify: `apple/macos/Tests/NavigationPerformanceTests/PersonalExpressionPerformanceTests.swift:109` (scenarios), `:209` (delivery)

**Interfaces:**
- Consumes: ExpressionCompletion from Plans 1-2.
- Produces: New scenario measuring 64-character expression P50/P95/P99, assertion on P95.

- [ ] **Step 1: Add scenario**

At `:109`, add after existing scenarios:

```swift
("expression_64char", "qianlizhixingshiyuzuxiadaozhiyuanxingzeyuanfangniuwuyuanjinxingzebuzetuguozeshanyouzezefanzhierjianzhihou", .traditional)
```

(Synthetic 64-character reading; adjust to realistic expression after consultation.)

- [ ] **Step 2: Verify delivery**

At `:209`, confirm delivery target (currently hardcoded to 砾林); no change needed if delivery is already dynamic or test-safe.

- [ ] **Step 3: Add P95 assertion**

At end of test, after measuring:

```swift
XCTAssertLessThanOrEqual(p95_l2_request, 50_000, "L2 request P95 must be ≤50ms for 64-char expression")
// Adjust threshold after first measurement; 50ms is placeholder
```

- [ ] **Step 4: Run performance test**

From `apple/macos`:
```bash
LINGXI_EXPRESSION_PERF=1 CFFIXED_USER_HOME=/tmp/lingxi-task9 swift test -c release --jobs 2 --filter PersonalExpressionPerformanceTests/testPersonalExpressionTypingPerformance
```

Expected: Test PASS (or FAIL with measured P95, then adjust threshold)

- [ ] **Step 5: Update run.sh**

In `apple/macos/Scripts/profile-personal-expressions/run.sh`, add `expression_64char` to scenario list (appears twice in the script).

- [ ] **Step 6: Commit performance test**

```bash
git add apple/macos/Tests/NavigationPerformanceTests/PersonalExpressionPerformanceTests.swift apple/macos/Scripts/profile-personal-expressions/run.sh
git commit -m "test(perf): add 64-character expression scenario with P95 assertion"
```

---

### Task 6: Create independent probe runner

**Files:**
- Write: `core/tools/experiments/general_expression/run_probes.sh`

**Interfaces:**
- Produces: Probe runner script, hardcoded probe inputs, output report.

- [ ] **Step 1: Write probe script**

```bash
#!/usr/bin/env bash
set -euo pipefail

PROBES=(
  "yihangbailu:一行白鹭"
  "chuandaoqiaotou:船到桥头"
  "tiancangcangye:天苍苍野"
  "fengchuicaodi:风吹草低"
  "qianlizhixing:千里之行"
)

REPETITIONS=3
RESULTS_FILE="probe_results.json"

echo "Running probes (${#PROBES[@]} inputs × $REPETITIONS repetitions)..."

# Use GeneralExpressionQualityTests infrastructure, but with hardcoded probe inputs
# Example: swift test --filter probeTest with LINGXI_EXPRESSION_REPORTED_EXAMPLES=1
# Or: call a minimal Swift driver that accepts probe input and returns observation JSON

# Output: probe_results.json with structure:
# {
#   "probes": [
#     {"input": "yihangbailu", "expected": "一行白鹭", "hits": 2, "total": 3},
#     ...
#   ]
# }
```

(Actual implementation depends on whether reusing GeneralExpressionQualityTests or writing standalone driver.)

- [ ] **Step 2: Test probe script**

Run: `bash core/tools/experiments/general_expression/run_probes.sh`

Expected: `probe_results.json` written with N/3 hit rates for each probe.

- [ ] **Step 3: Commit probe script**

```bash
chmod +x core/tools/experiments/general_expression/run_probes.sh
git add core/tools/experiments/general_expression/run_probes.sh
git commit -m "test(probes): add independent runner for screenshot examples"
```

---

### Task 7: Produce validation report comparing baseline vs candidate

**Files:**
- Write: `docs/validation/2026-11-02-expression-completion-report.md`

**Interfaces:**
- Consumes: All prior tasks.
- Produces: Final acceptance report with quality/negative/probe/performance metrics.

- [ ] **Step 1: Run baseline quality (v3.2, no ExpressionCompletion)**

Checkout baseline commit (last main before expression-completion branch), run quality suite, save results.

- [ ] **Step 2: Run candidate quality (v3.3 + ExpressionCompletion)**

Checkout expression-completion branch, run quality suite with revision 3 corpus, save results.

- [ ] **Step 3: Run probes**

Run `run_probes.sh` on candidate, record hit rates.

- [ ] **Step 4: Run performance**

Run `PersonalExpressionPerformanceTests` with `expression_64char` scenario, record P50/P95/P99.

- [ ] **Step 5: Write report**

Template:
```markdown
# Expression Completion Validation Report

**Date:** 2026-11-02  
**Corpus Revision:** 3  
**Baseline:** main@<sha> (prompt v3.2, no ExpressionCompletion)  
**Candidate:** expression-completion@<sha> (prompt v3.3, ProofKind::ExpressionCompletion)

## Quality Gates

| Metric | Baseline | Candidate | Gate | Status |
|---|---|---|---|---|
| Two-slot overall | X% | Y% | ≥85% | PASS/FAIL |
| expression_completion | N/A | Z% | ≥70% | PASS/FAIL |
| Code-enforceable negatives | 0 | 0 | = 0 | PASS/FAIL |

## Probes (3 runs each)

| Input | Expected | Hits | Rate |
|---|---|---|---|
| yihangbailu | 一行白鹭 | 2/3 | 67% |
| ... | ... | ... | ... |

## Performance (64-char expression)

| Metric | P50 | P95 | P99 | Gate |
|---|---|---|---|---|
| L2 request | Xms | Yms | Zms | P95 ≤50ms |

## Acceptance Decision

PASS / FAIL / CONDITIONAL

## Notes

- Semantic negatives (if any): reported separately, did NOT block.
- Known limitations: ...
```

- [ ] **Step 6: Commit report**

```bash
git add docs/validation/2026-11-02-expression-completion-report.md
git commit -m "docs(validation): expression completion baseline vs candidate report"
```

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-11-02-expression-completion-evaluation.md`. This plan produces frozen corpus revision 3, extended evaluator with prefix-completion validation and semantic-negative split, Swift test recording with proof_kind/rank, performance scenario, independent probes, and final validation report. Depends on Plans 1 (Core Rust) and 2 (Swift Host) for live quality run. Tests verify corpus isolation, prefix/suffix validation, code vs semantic negative split, probe independence, and performance worst-case. No install or product deployment; produces acceptance report for user decision.

For this plan I recommend **Subagent-driven**, because the tasks are independent (corpus → manifest → evaluator → Swift → probes → report) and each task's output is testable before the next one starts. A corpus isolation mistake or evaluator validation bug would invalidate all downstream quality data. Which execution approach should we use?
