# Lingxi L1 CandidateEvidence Ranking Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace Lingxi’s sentence-first L1 assembly with one deterministic `CandidateEvidence` comparator so full-span words, segmented sentences, personal expressions, completions, and dictionary sources compete through the same explicit evidence contract while preserving the public `Candidate` and FFI shapes.

**Architecture:** Add a private engine-level evidence model under `core/crates/engine/src/candidates/evidence.rs`. Candidate-producing modules continue to generate their existing `Sentence`, `Ranked`, lexicon, and learner data, but convert those results into `CandidateEvidence` before a single global sort and text deduplication. Keep compatibility wrappers that map evidence back to the existing `Candidate` type; move personal-expression ordering into the same evidence pipeline instead of leaving a second post-assembly sorter.

**Tech Stack:** Rust workspace, `cargo test`/`cargo check`, existing Lingxi engine/lexicon/LM/learner modules, existing CLI real-resource probes, and the installed `base.lx` dictionary.

**Spec:** `docs/superpowers/specs/2026-11-03-keyboard-l1-candidate-ranking-design.md`

## Global Constraints

- L1 remains independent of AI, network, provider, L2, L3, L4, voice, and credential storage.
- Preserve public `Candidate`/FFI shapes, `Engine::candidates(&self, offset: usize, limit: usize) -> Vec<Candidate>`, learning persistence, atomic lexicon snapshots, and raw/decoded/display pinyin separation.
- Use one global comparator for word, sentence, personal-expression, completion, and dictionary-source evidence; do not add a separate complete-word rescue pass.
- Full coverage is strong evidence, but prefix/completion candidates remain eligible while input is incomplete; do not make full coverage an unconditional top rank.
- Candidate source budgets remain bounded and explicit; a full-span candidate within its source budget cannot be discarded only because another source was locally sorted first.
- Tie-breaks must be deterministic using existing word id/text/generation information; do not rely on hash-map iteration order or unstable floating-point comparisons.
- Do not add `any`, runtime networking, system APIs, new dependencies, hard-coded fixes for `是以`/`组合词`, or a new dictionary format.
- Remove the old sentence-first assembly path and duplicate local ordering logic after the unified path is working; leave no competing ranking pipeline.
- Run Rust tests from `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core`, never from repository root.
- Measure and report P50/P95/P99; do not claim the P95 baselines without actual measurements: key handling ≤5 ms, first L1 candidates visible ≤20 ms, local L2 apply ≤2 ms.

## Review Focus

1. **Complete exact word versus high-scoring segmentation:** `shiyi` must allow `是以` to outrank `是`+`一` when its unified evidence is stronger, while a weak full-span word must not be unconditionally promoted. Test in Task 2 with synthetic evidence and the real `base.lx` CLI probe.
2. **Exact multi-word sentence versus single-word source:** an all-exact full-span multi-word `Sentence` must receive coverage/exact/static evidence without being mislabeled as a word source. Test in Task 2.
3. **Incomplete prefix and completion behavior:** a longer completion may remain eligible before full coverage exists, but cannot win merely through ordinary score after a valid complete candidate covers the committed input. Test in Task 2 and Task 4.
4. **Personal-expression and learner ordering:** learner/personal evidence must enter the same comparator without changing learner persistence or duplicating static candidates. Test in Task 3 and the existing learning integration tests.
5. **Shuangpin, stale L2, and repeated frame generation:** shuangpin fallback must use the same comparator, and existing generation/order invariants must remain unchanged. Test in Task 4 with existing FFI/AI tests.

## File map and interfaces

- **Create:** `core/crates/engine/src/candidates/evidence.rs` — private `CandidateEvidence` data, evidence enums, comparator, stable text deduplication, and focused comparator tests.
- **Modify:** `core/crates/engine/src/candidates/mod.rs` — register the private evidence module.
- **Modify:** `core/crates/engine/src/candidates/assemble.rs` — replace `CandidateSource`/`CandidatePool`/`OrderedCandidates` sentence-first assembly with evidence construction and bounded global ordering; retain public compatibility wrappers that return `Vec<Candidate>`.
- **Modify:** `core/crates/engine/src/engine.rs` — consume the internal evidence-returning assembly path, run personal-expression enrichment before the final evidence-to-candidate projection, and keep `pub fn candidates(&self, offset: usize, limit: usize) -> Vec<Candidate>` unchanged.
- **Modify:** `core/crates/engine/src/engine/personal_expressions.rs` — convert recalled personal expressions into evidence and remove the independent `priority.sort_by` ordering path.
- **Modify:** `core/crates/engine/src/candidates/assemble/mixed_input_tests.rs`, `core/crates/engine/src/candidates/prefix.rs`, and `core/crates/engine/src/candidates/sentence.rs` — preserve source-specific generation tests and add only tests that pin the new evidence boundary.
- **Modify:** `core/crates/engine/tests/*` — add engine-level ordering tests for complete words, segmented sentences, completion, learning, and stable ties without exposing evidence publicly.
- **Modify:** `core/crates/ffi/tests/real_resources.rs` only if an existing public ABI test is the smallest place to verify the real-resource candidate contract; do not change FFI wire types.
- **Modify:** `docs/research/2026-11-03-keyboard-l1-candidate-ranking-validation.md` — record real-resource outputs, hashes, commands, timing distributions, and residual risks after implementation.

The internal interface passed between tasks is:

```rust
pub(crate) struct CandidateEvidence {
    pub(crate) candidate: Candidate,
    pub(crate) coverage: CoverageEvidence,
    pub(crate) source: SourceEvidence,
    pub(crate) score: ScoreEvidence,
    pub(crate) stable: StableEvidence,
}

pub(crate) fn compare_evidence(a: &CandidateEvidence, b: &CandidateEvidence) -> std::cmp::Ordering;
pub(crate) fn sort_and_dedupe(entries: Vec<CandidateEvidence>) -> Vec<CandidateEvidence>;
```

`CoverageEvidence` records `key_span`, full coverage, exact reading, prefix/partial state, and candidate completion state. `SourceEvidence` records candidate kind plus static/user/personal/domain/secondary source quality without changing `CandidateKind`. `ScoreEvidence` carries the already-computed LM/learner/personal values with finite fallbacks. `StableEvidence` carries word id, text, and source generation/order. These types remain `pub(crate)` and do not cross FFI.

The assembly module will expose internal evidence variants with the same existing inputs:

```rust
pub(crate) fn assemble_evidence_with_resources(
    input: &str,
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    limit: usize,
) -> Vec<CandidateEvidence>;

pub(crate) fn assemble_shuangpin_fallback_evidence_with_resources(
    input: &str,
    sentences: &[Sentence],
    ranked: &[Ranked],
    lexicon: &Lexicon<'_>,
    limit: usize,
) -> Vec<CandidateEvidence>;
```

The existing public assembly functions remain compatibility wrappers that call the internal functions and map `CandidateEvidence::candidate`. The private personal-expression boundary becomes:

```rust
fn personal_candidates(
    &self,
    candidates: Vec<CandidateEvidence>,
    ranked: &[Ranked],
    sentences: &[Sentence],
) -> Vec<CandidateEvidence>;
```

The final public `Engine::candidates` method maps evidence to `Candidate` only after personal enrichment, sorting, and deduplication.

---

### Task 1: Add the internal evidence contract and comparator

**Files:**
- Create: `core/crates/engine/src/candidates/evidence.rs`
- Modify: `core/crates/engine/src/candidates/mod.rs`
- Test: unit tests in `core/crates/engine/src/candidates/evidence.rs`

**Interfaces:**
- Produces `CandidateEvidence`, `CoverageEvidence`, `SourceEvidence`, `ScoreEvidence`, `StableEvidence`, `compare_evidence`, and `sort_and_dedupe` with `pub(crate)` visibility.
- Consumes the existing `Candidate`, `CandidateKind`, `TextRef`, `WordId`, and existing score fields; it must not introduce a public type or a new dependency.

- [ ] **Step 1: Write failing comparator tests** for: full exact word versus segmented sentence; full exact multi-word sentence retaining `CandidateKind::Sentence`; partial completion versus complete candidate; secondary/domain source versus primary source; non-finite score fallback; and equal-evidence stable tie ordering.
- [ ] **Step 2: Run the focused engine tests and confirm they fail** because the evidence module and comparator do not exist.

Run from `/Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core`:

```bash
cargo test -p engine evidence
```

Expected: compilation/test failure identifying the missing internal evidence API.

- [ ] **Step 3: Implement `CandidateEvidence` and its evidence enums** in `core/crates/engine/src/candidates/evidence.rs`.
  - Keep candidate ownership internal and preserve the original `Candidate` unchanged.
  - Encode coverage and candidate state separately so a full exact `Sentence` gets coverage evidence without a word-source flag.
  - Normalize non-finite score fields to deterministic fallback values at construction/comparison boundaries.
  - Compare in this order: safety/validity and input state; full coverage/exact reading/source quality; model and learner scores within the same evidence class; then word id/text/generation order.
  - Use `total_cmp`/explicit `Ordering` and never compare hash-map iteration order.
- [ ] **Step 4: Implement `sort_and_dedupe(entries: Vec<CandidateEvidence>) -> Vec<CandidateEvidence>`** so sorting happens before text deduplication and the strongest deterministic evidence survives each duplicate text.
- [ ] **Step 5: Run the focused tests and confirm they pass.**

```bash
cargo test -p engine evidence
```

Expected: PASS, including all comparator and stable-dedup tests.

- [ ] **Step 6: Commit the isolated evidence contract.**

```bash
git add core/crates/engine/src/candidates/mod.rs core/crates/engine/src/candidates/evidence.rs
git commit -m "refactor(engine): add unified candidate evidence ranking"
```

### Task 2: Replace sentence-first assembly with bounded global evidence ordering

**Files:**
- Modify: `core/crates/engine/src/candidates/assemble.rs`
- Modify: `core/crates/engine/src/candidates/assemble/mixed_input_tests.rs`
- Modify: `core/crates/engine/src/candidates/prefix.rs` and `core/crates/engine/src/candidates/sentence.rs` only where source-local sorting currently discards candidates before the evidence pool
- Test: `core/crates/engine/src/candidates/assemble/mixed_input_tests.rs`

**Interfaces:**
- Consumes Task 1’s `CandidateEvidence` and comparator.
- Produces `assemble_evidence_with_resources(...)` and `assemble_shuangpin_fallback_evidence_with_resources(...)` with the exact signatures in the file map; public `assemble_with_resources(...)` and `assemble_shuangpin_fallback_with_resources(...)` remain `Vec<Candidate>` wrappers.

- [ ] **Step 1: Add failing assembly tests** for `shiyi`-shaped evidence where `是以` can beat `是`+`一`, `zuheci`-shaped evidence where `组合词` can beat `组合`+`此`, a weak full-span candidate that remains below a stronger sentence, a full exact multi-word sentence, partial completion, and duplicate text from sentence/word sources.
- [ ] **Step 2: Run the focused assembly tests and capture the current sentence-first failure.**

```bash
cargo test -p engine assemble
```

Expected: the new tests fail because `assemble_sources` chains sentence entries before ranked entries.

- [ ] **Step 3: Implement evidence constructors for sentence and ranked candidates.**
  - Convert `sentence_source` and `ranked_source` into evidence records without changing sentence/lattice scoring.
  - Preserve static `Word`/`Char` identity for single-word paths; preserve owned `CandidateKind::Sentence` for multi-word exact paths.
  - Carry source quality, exact reading, full span, partial/completion state, and existing scores into evidence.
- [ ] **Step 4: Replace `assemble_sources` and the old source-chain structures** with explicit bounded source collection followed by `sort_and_dedupe`.
  - Keep the existing per-source search budgets, make them visible in the pool construction, and ensure full-span candidates inside each budget are admitted before global sorting.
  - Remove `CandidateSource`, `CandidatePool`, `OrderedCandidates`, `taken`-first precedence, and any duplicate local comparator that competes with `compare_evidence`.
  - Keep resource insertion and raw-input behavior intact, but express resource/source quality in evidence instead of source-chain position.
- [ ] **Step 5: Run focused assembly tests and confirm the unified ordering passes.**

```bash
cargo test -p engine assemble
```

Expected: PASS, with deterministic evidence ordering and no public `Candidate` shape changes.

- [ ] **Step 6: Run the engine package check.**

```bash
cargo check -p engine
```

Expected: PASS.

- [ ] **Step 7: Commit the assembly integration.**

```bash
git add core/crates/engine/src/candidates/assemble.rs core/crates/engine/src/candidates/assemble/mixed_input_tests.rs core/crates/engine/src/candidates/prefix.rs core/crates/engine/src/candidates/sentence.rs
git commit -m "fix(engine): globally rank sentence and word candidates"
```

### Task 3: Fold personal-expression ordering into the same comparator

**Files:**
- Modify: `core/crates/engine/src/engine/personal_expressions.rs`
- Modify: `core/crates/engine/src/engine.rs`
- Modify: `core/crates/engine/src/engine/learning.rs` only if an internal evidence value must be threaded without changing persistence
- Test: existing personal-expression tests and new engine tests under `core/crates/engine/tests`

**Interfaces:**
- Consumes `Vec<CandidateEvidence>` from Task 2 and existing `Ranked`/`Sentence` inputs.
- Produces `fn personal_candidates(&self, candidates: Vec<CandidateEvidence>, ranked: &[Ranked], sentences: &[Sentence]) -> Vec<CandidateEvidence>`; public `Engine::candidates(&self, offset: usize, limit: usize) -> Vec<Candidate>` remains unchanged.

- [ ] **Step 1: Add failing tests** proving that personal expressions can contribute learner/personal evidence, duplicate static candidates are not emitted twice, equal personal scores use deterministic ties, and learner updates still persist through the existing learning path.
- [ ] **Step 2: Run the existing engine personal/learning tests and the new tests.**

```bash
cargo test -p engine personal
cargo test -p engine learning
```

Expected: the new tests fail or expose the current independent `priority.sort_by` path.

- [ ] **Step 3: Convert `Recalled` rows and personal-expression candidates into `CandidateEvidence`.**
  - Preserve canonical dictionary ownership and private `CandidateKind::PersonalExpression { token_id }` identity.
  - Put personal probability, learner weight, uses/tick, exactness, source tier, and stable token/text fields into the evidence record.
  - Keep learner lifecycle, synchronization, persistence, and update/replay behavior unchanged.
- [ ] **Step 4: Remove the independent personal `priority` ordering path** and call `sort_and_dedupe` after personal evidence is appended to the existing evidence pool.
- [ ] **Step 5: Update `Engine::candidates` and shuangpin fallback** to map evidence to public candidates only after personal enrichment and global sorting.
- [ ] **Step 6: Run the focused engine tests and type-check.**

```bash
cargo test -p engine personal
cargo test -p engine learning
cargo check -p engine
```

Expected: PASS; no persistence or public candidate type regressions.

- [ ] **Step 7: Commit the personal-expression integration.**

```bash
git add core/crates/engine/src/engine.rs core/crates/engine/src/engine/personal_expressions.rs core/crates/engine/src/engine/learning.rs core/crates/engine/tests
git commit -m "fix(engine): rank personal expressions through candidate evidence"
```

### Task 4: Add end-to-end L1, shuangpin, and stale-result regression coverage

**Files:**
- Modify: `core/crates/engine/tests/*`
- Modify: `core/crates/ffi/tests/real_resources.rs` only for a minimal public-ABI assertion if needed
- Modify: existing candidate/FFI test files where the established test harness already owns the behavior

**Interfaces:**
- Consumes the unchanged public `Candidate` output and existing FFI/AI generation guards.
- Produces regression evidence that the internal comparator does not alter L2 protocol or public wire layout.

- [ ] **Step 1: Add deterministic engine integration tests** for full-span versus segmentation, weak full-span fallback, prefix/completion, primary versus secondary/domain source, stable repeated runs, user learning, and shuangpin fallback.
- [ ] **Step 2: Run the package-local engine integration suite.**

```bash
cargo test -p engine
```

Expected: PASS, including the existing candidate-ranking and learning tests.

- [ ] **Step 3: Run the existing FFI real-resource and stale-result tests** without changing the protocol.

```bash
cargo test -p ffi --test real_resources
cargo test -p ffi host::l2
```

Expected: PASS; old generations remain rejected, L2 does not reorder the L1 baseline, and public candidates remain serializable.

- [ ] **Step 4: Re-run the exact real-resource CLI probes** from the package directory.

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core
cargo run -q -p cli -- query shiyi --dict /Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx --scheme quanpin --limit 20 --explain
cargo run -q -p cli -- query zuheci --dict /Volumes/TBU/Workspace/Lingxi/core/data/out/base.lx --scheme quanpin --limit 20 --explain
```

Expected: the outputs are deterministic; `是以`/`组合词` can move ahead of the reported segmented paths when their unified evidence wins, and no hard-coded case-specific branch exists.

- [ ] **Step 5: Commit regression coverage and confirmed public behavior.**

```bash
git add core/crates/engine/tests core/crates/ffi/tests
git commit -m "test(engine): cover unified candidate ranking regressions"
```

### Task 5: Measure performance, remove obsolete paths, document evidence, and review

**Files:**
- Modify: `core/crates/engine/src/candidates/assemble.rs` and any touched engine files to remove dead imports/helpers after tests pass
- Modify: `docs/research/2026-11-03-keyboard-l1-candidate-ranking-validation.md`
- Review: complete branch diff against `origin/main`

**Interfaces:**
- Consumes the tested implementation and existing `core/crates/ffi/examples/installed_dictionary_latency.rs` measurement surface.
- Produces validation documentation and a clean branch ready for independent review.

- [ ] **Step 1: Run formatting and package checks.**

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking/core
cargo fmt --check
cargo check -p engine -p ffi -p cli
```

Expected: PASS.

- [ ] **Step 2: Run the focused latency example with the real dictionary** using its existing `--help`-documented arguments; record command, resource hash, sample count, and P50/P95/P99. Do not infer performance from a fixture dictionary.
- [ ] **Step 3: Run the canonical repository check from the repository root only after package-local checks pass.**

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/keyboard-ranking
bun run check
```

Expected: PASS, or a clearly documented pre-existing/environment-only failure.

- [ ] **Step 4: Write `docs/research/2026-11-03-keyboard-l1-candidate-ranking-validation.md`** with the exact real-resource CLI outputs, base hash `31d530c19534491850ae8ffe4d635bea3a13b57562f2986a8c549d942e51fe7a`, test commands/results, latency distributions, changed/removed ranking paths, and residual risks. State explicitly which claims are measured and which are not.
- [ ] **Step 5: Review the diff against `origin/main`.** Confirm no generated FFI shape changed, no L2/L3/L4/voice/provider files were widened unnecessarily, no obsolete sentence-first comparator remains, and no ignored resource or credential file is staged.
- [ ] **Step 6: Run `git diff --check`, inspect status, and commit the validation documentation and cleanup.**

```bash
git diff --check origin/main...HEAD
git status --short
git add core/crates/engine docs/research/2026-11-03-keyboard-l1-candidate-ranking-validation.md
git commit -m "docs(engine): validate unified candidate ranking"
```

- [ ] **Step 7: Request an independent read-only final review** focused on comparator correctness, public API compatibility, stale L2 invariants, learner semantics, and performance evidence. Address findings before delivery.

## Self-review

- **Spec coverage:** Tasks 1–2 implement the unified evidence model, source budgets, global sort, full-span behavior, and dead-code removal. Task 3 integrates personal learning without changing persistence. Task 4 covers L1/L2 compatibility, shuangpin, real resources, and deterministic regressions. Task 5 covers P50/P95/P99 evidence, canonical checks, documentation, cleanup, and independent review. Non-goals are protected by the global constraints and the final diff review.
- **Step scan:** Each task has failing-test, implementation, passing-test, verification, and commit steps. No task asks an implementer to invent a public API; internal signatures are fixed in the file map.
- **Type consistency:** `CandidateEvidence` is `pub(crate)` and owns the unchanged `Candidate`; assembly and personal-expression functions pass `Vec<CandidateEvidence>`; only the final engine boundary maps back to `Vec<Candidate>`. The public `Engine::candidates` signature and FFI output remain unchanged.
- **Review focus:** All five review-focus cases are assigned to Tasks 1–4 and repeated in Task 5’s final review. The real-resource cases are explicitly separated from fixture-only evidence.
- **Proportion:** The plan changes one internal ranking boundary, one personal-expression integration point, and their tests. It does not plan a model rewrite, dictionary rewrite, protocol rewrite, or unrelated product work.

## Execution notes

The implementation should use the user-requested subagent-driven workflow only where work can be isolated: one writer owns the core evidence/assembly files at a time, while a separate read-only reviewer or real-resource validation lane checks independent behavior. Do not run two writers against the same worktree. Every subagent result must be reviewed and integrated by the main agent; a claimed completion is not acceptance.
