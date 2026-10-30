# Lingxi Core Engine Connection Refactor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Connect the existing dictionary catalog, Engine lifecycle, candidate assembly, and AI/FFI identity seams while preserving current L1, mixed-input, shuangpin fallback, learning, and L2/L3 behavior.

**Architecture:** Keep `Lattice`, DAG, beam search, `Scorer`, `Lexicon`, and existing public Engine behavior intact. Add an explicit catalog snapshot materialization/adoption path that builds a complete `Base` before mutating `Engine`; then refactor candidate assembly behind private staged types (`CandidatePool`, policy selection, and resource insertion) without changing its output. Audit and test the existing Engine→AI→format→FFI mappings instead of merging their deliberately separate types.

**Tech Stack:** Rust workspace, Cargo, `thiserror`, existing `dict::LexiconCatalog`/`LexiconSnapshot`, `engine::Base`/`Engine`, existing engine/AI/FFI contract tests, graphify call/dependency evidence.

**Spec:** `docs/superpowers/specs/2026-10-30-core-engine-connection-refactor-design.md`

## Global Constraints

- All implementation stays in the `engine-overhaul` worktree; do not modify `main`.
- Preserve the Lattice invariant: node `j` depends only on `keys[..j]` and first-word context; incremental push must equal rebuild; placeholder arcs do not change context.
- Preserve `SpellingStats` as the shared contract between DAG, span limits, beam tie-breaks, Scorer, and candidate tiers.
- Preserve base/domain/user lookup order, WordId tagging, user-word epoch handling, and text-keyed learning.
- Preserve approved Chinese-first/English-later mixed-input ordering, full-span raw fallback, shuangpin single-key fallback, and English learning isolation.
- Preserve L2 key proof, generation/stamp, registration, and token validation; preserve L3 correction identity/revision and controlled commit paths.
- L1 key handling remains synchronous and free of AI, threads, clocks, network access, and disk I/O.
- Do not change `.lx` format, FFI ABI, learning file format, user configuration format, or public candidate semantics.
- Production code must not add `unwrap` or `expect`; key handling must not panic.
- Use the repository checks from `core/CLAUDE.md`: run package-focused checks from `core/`, and run `cargo fmt --all --check`, workspace Clippy with `-D warnings`, and workspace tests for final verification.
- Keep each implementation slice independently testable and commit it with a conventional commit message.

## Review Focus

- A catalog snapshot with one enabled base and multiple enabled domains must resolve the same files and candidate behavior as the legacy explicit-path load; test in Task 2 with a real temporary catalog.
- A snapshot with no base, multiple enabled bases, a missing payload, or a malformed payload must fail before Engine mutation and preserve the old Engine state; test in Task 2 with typed errors and state assertions.
- A successful snapshot adoption must invalidate a pending correction and L2 registration while preserving config and learner state; test in Task 2 through existing correction/L2 APIs.
- Candidate text duplicated across a sentence and ranked word, or across Chinese and English resources, must retain the approved source precedence and order; test in Task 3 with exact/complete/full-span cases.
- English and Emoji candidates must keep their intentional AI/FFI projection (`English`/`Emoji` are mapped to the existing AI categories) while Engine kind, key span, frame generation, and proof identity remain independently validated; test in Task 4 with the existing host L2 snapshot and wire fixtures.

---

### Task 1: Freeze the Existing Connection Contracts

**Files:**
- Create: `core/crates/engine/tests/predictions.rs`
- Create: `core/crates/engine/tests/reload_base_contract.rs`
- Modify: `core/crates/engine/Cargo.toml` to register the two explicit integration test targets
- Modify: `core/crates/dict/tests/lexicon_catalog.rs` only if a focused snapshot comparison assertion is needed
- Test references: `core/crates/engine/tests/{golden,mixed_input,shuangpin_input,learning,l2_commit_ownership}.rs`, `core/crates/dict/tests/lexicon_catalog.rs`, `core/crates/ffi/src/host/l2/tests.rs`

**Interfaces:**
- Consumes current `Engine::predictions(limit) -> Vec<Candidate>`, `Engine::reload_base(base: Base) -> Frame`, `LexiconCatalog::snapshot() -> Arc<LexiconSnapshot>`, and existing L2/correction registration APIs.
- Produces named regression tests that later tasks must keep green; no production API changes in this task.

- [ ] **Step 1: Add a focused static-prediction regression**

Create `core/crates/engine/tests/predictions.rs` using the existing engine test fixtures. Assert that `Engine::predictions(limit)` returns only static LM successors, respects the requested limit, returns an empty vector without a valid context or LM, and does not expose a personal learner-only bigram as a prediction. Keep the current `Scorer` personal interpolation behavior out of this test; the test pins the separate prediction contract.

- [ ] **Step 2: Add a reload invalidation regression**

Create `core/crates/engine/tests/reload_base_contract.rs`. Build an Engine with a pending composition, prepare/install one correction or L2 registration using the existing public test helpers, call `reload_base` with a compatible replacement `Base`, and assert that composition, `last_commit`, correction registrations, and AI commit registrations are invalidated while Engine configuration and learner attachment remain available. Use the existing public inspection/selection failure APIs rather than adding test-only accessors.

- [ ] **Step 3: Run the focused baseline tests**

Run from `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core`:

```bash
cargo test -p engine --test predictions --test reload_base_contract
cargo test -p engine --test golden --test mixed_input --test shuangpin_input --test learning --test l2_commit_ownership
cargo test -p dict --test lexicon_catalog
```

Expected: the new reload test may fail specifically because current `reload_base` does not clear all registrations; that failure becomes the acceptance target for Task 2. Existing behavior tests must pass.

- [ ] **Step 4: Commit the contract baseline**

```bash
git add core/crates/engine/tests/predictions.rs core/crates/engine/tests/reload_base_contract.rs core/crates/dict/tests/lexicon_catalog.rs
git commit -m "test(core): freeze engine connection contracts"
```

---

### Task 2: Materialize and Adopt Catalog Snapshots Atomically

**Files:**
- Modify: `core/crates/dict/src/catalog.rs`
- Modify: `core/crates/engine/src/error.rs`
- Modify: `core/crates/engine/src/base.rs`
- Modify: `core/crates/engine/src/engine.rs`
- Modify: `core/crates/engine/src/engine/learning.rs` only if snapshot adoption needs the existing settle path exposed internally
- Modify: `core/crates/engine/Cargo.toml` to register `catalog_adoption` integration tests
- Modify: `core/crates/engine/tests/reload_base_contract.rs`
- Create: `core/crates/engine/tests/catalog_adoption.rs`
- Test: `core/crates/dict/tests/lexicon_catalog.rs`

**Interfaces:**
- Consumes `LexiconSnapshot::{list, enabled, enabled_ids, fingerprints}`, `LexiconManifest::{kind, id, data_path}`, `LexiconCatalog::root`, existing `Base::open_with_domains`, and `Engine::reload_base`.
- Produces:
  - `LexiconSnapshot::same_content(&self, other: &LexiconSnapshot) -> bool`, comparing manifests, payload fingerprints, and enabled IDs while ignoring catalog generation.
  - `Base::open_snapshot(root: &Path, snapshot: &LexiconSnapshot) -> Result<Base, Error>`, selecting exactly one enabled `LexiconKind::Base`, loading enabled `LexiconKind::Domain` entries in snapshot order, and reusing the existing `.tsv`/`.lx` and LM validation path.
  - `Engine::reload_snapshot(&mut self, root: &Path, snapshot: &LexiconSnapshot) -> Result<Frame, Error>`, with explicit host invocation, content no-op behavior, build-before-mutate atomicity, and one Engine revision/generation advance per successful changed adoption.
  - An internal Engine field recording the adopted snapshot content so legacy `reload_base(Base)` and snapshot adoption cannot silently confuse no-op detection.

- [ ] **Step 1: Add snapshot content equality coverage**

In `core/crates/dict/tests/lexicon_catalog.rs`, add assertions that changing only `LexiconSnapshot::generation()` does not count as content change, while changing an enabled ID, manifest, or payload fingerprint does. Keep the catalog’s existing `ReloadResult::changed` behavior unchanged.

- [ ] **Step 2: Implement `LexiconSnapshot::same_content`**

Add the method in `core/crates/dict/src/catalog.rs` using the same three fields already used by the private catalog `same_content` helper. Replace the private duplicate with the method so catalog reload and Engine adoption share one definition.

- [ ] **Step 3: Implement `Base::open_snapshot`**

Add `Base::open_snapshot(root: &Path, snapshot: &LexiconSnapshot) -> Result<Base, Error>` in `core/crates/engine/src/base.rs`. Resolve each enabled manifest to `root/<id>/<file_name>` using the manifest’s validated `data_path` contract. Reject zero or multiple enabled base dictionaries with a typed `Error` variant; propagate missing/invalid payload errors without partially constructing a Base. Load the enabled base through the existing base loader and enabled domains through the existing `Dictionary::open`/`Dictionary::merge` path, preserving the rule that domain dictionaries do not contribute an LM. Do not alter `Base::open`, `Base::open_with_domain`, or `Base::open_with_domains` semantics.

- [ ] **Step 4: Extend Engine reload state and invalidate all registrations**

In `core/crates/engine/src/engine.rs`, add the minimal snapshot-content field required by `reload_snapshot`. Update `reload_base` so replacement clears the active composition, lattice, `last_commit`, correction registrations, and `ai_commits` entries/associations/target before settling; preserve config, learner, dirty/reset state, and existing public return type. Clear the stored catalog snapshot when a caller supplies a legacy `Base` directly. Do not change the existing `reload_base` signature.

- [ ] **Step 5: Implement `Engine::reload_snapshot` atomically**

Implement `Engine::reload_snapshot(&mut self, root: &Path, snapshot: &LexiconSnapshot) -> Result<Frame, Error>` as:

1. If the Engine has an adopted snapshot with equal content, return `self.frame()` without changing revision or state.
2. Build the complete `Base` with `Base::open_snapshot` before mutating any Engine field.
3. Call the internal/legacy reload path only after construction succeeds, then store a clone of the snapshot content and return the resulting frame.
4. Ensure every changed successful adoption advances the same revision used by the current L2 generation/stamp logic exactly once.
5. Ensure every construction failure leaves Base, composition, learner, config, correction registrations, AI registrations, and revision unchanged.

If the existing error enum cannot express invalid snapshot structure, add one typed `Error` variant with a stable message and preserve transparent `dict`/LM/I/O errors.

- [ ] **Step 6: Add real catalog adoption tests**

Create `core/crates/engine/tests/catalog_adoption.rs` with temporary catalog fixtures containing one base and zero or more domains. Cover: initial adoption, multiple enabled domains, disabling/re-enabling a domain, same-content no-op, changed-content generation advance, no enabled base, multiple enabled bases, missing payload, malformed payload, learner/config preservation, composition clearing, and stale correction/L2 registration rejection. Assert that failure does not mutate the old Engine by checking its preexisting candidate/frame state and revision through public behavior.

- [ ] **Step 7: Run Task 2 checks**

```bash
cargo fmt --all --check
cargo test -p dict --test lexicon_catalog
cargo test -p engine --test reload_base_contract --test catalog_adoption
cargo test -p engine --test l2_commit_ownership --test correction_selection --test learning
```

Expected: all pass; no catalog adoption test may require direct access to private Engine fields.

- [ ] **Step 8: Commit catalog adoption**

```bash
git add core/crates/dict/src/catalog.rs core/crates/engine/src/error.rs core/crates/engine/src/base.rs core/crates/engine/src/engine.rs core/crates/engine/src/engine/learning.rs core/crates/engine/tests/reload_base_contract.rs core/crates/engine/tests/catalog_adoption.rs core/crates/dict/tests/lexicon_catalog.rs
git commit -m "feat(core): adopt lexicon snapshots atomically"
```

---

### Task 3: Separate Candidate Pool, Policy, and Resource Insertion

**Files:**
- Modify: `core/crates/engine/src/candidates/assemble.rs`
- Modify: `core/crates/engine/src/candidates/mod.rs` only if a private module split is required by the final file size
- Modify: `core/crates/engine/src/engine.rs` only if the public assembly call signatures remain unchanged through a small adapter
- Modify: `core/crates/engine/src/candidates/assemble/mixed_input_tests.rs`
- Test: `core/crates/engine/tests/{golden,mixed_input,shuangpin_input}.rs`

**Interfaces:**
- Consumes existing `Sentence`, `Ranked`, `Lexicon`, `EnglishIndex`, `EmojiIndex`, `Candidate`, and the current `assemble_with_resources`/`assemble_shuangpin_fallback_with_resources` entry points.
- Produces private assembly stages with these exact responsibilities:
  - `CandidatePool<'a>` owns deduplicated L1 `CandidateSource<'a>` entries and retains text, candidate, exact/full-span evidence, and source precedence.
  - `CandidatePolicy` is a private enum with `Normal` and `ShuangpinFallback` variants; it controls only approved ordering/grouping differences.
  - `assemble_sources(...) -> CandidatePool<'_>` converts Sentence/Ranked inputs without discarding exact, complete, key span, raw/word part, user/domain, or spelling evidence needed by existing policy.
  - `insert_resources(...)` adds exact English, English completions, Emoji, and full-span raw entries after policy ordering, preserving existing resource deduplication.
  - Existing public assembly functions retain their current signatures and output behavior.

- [ ] **Step 1: Add characterization assertions around current output**

Extend the existing assembly and mixed-input tests with explicit ordered text/kind assertions for: full-span Chinese before exact English, exact English before other non-full-span L1, raw fallback placement, Emoji insertion, normal assembly, and one-key shuangpin fallback. Keep these assertions at the existing test seams; do not duplicate the implementation in tests.

- [ ] **Step 2: Replace the boolean policy flag with a typed private policy**

In `core/crates/engine/src/candidates/assemble.rs`, replace `prioritize_full_span_chinese: bool` with a private `CandidatePolicy` value. Keep `assemble_with_resources` mapped to `CandidatePolicy::Normal` and `assemble_shuangpin_fallback_with_resources` mapped to `CandidatePolicy::ShuangpinFallback`. The policy must not introduce new ranking thresholds or infer source type from text.

- [ ] **Step 3: Extract the candidate pool stage**

Replace the current `Source`/`merged_entries` boundary with `CandidateSource` and `CandidatePool`. Keep the current stable text deduplication rule: when duplicate text appears, an exact word source may replace a non-exact source at the existing position; otherwise the first stable source remains. Preserve the conversion rules for Sentence, Word, Char, Raw, and Completion and retain all evidence needed by the policy.

- [ ] **Step 4: Extract policy ordering and resource insertion**

Make the assembly flow read as `assemble_sources → apply_policy → insert_resources → ensure_full_span_raw`. Keep English lookup and English completion gating exactly as today, keep Chinese full-span priority only where the existing fallback policy requires it, and keep Emoji insertion after the existing L1/English ordering. Avoid allocating a second full candidate list when the current data can be transformed in place.

- [ ] **Step 5: Keep normal and shuangpin paths on one implementation**

Ensure both public assembly entry points call the same source/policy/resource pipeline. The only policy difference is the already-approved full-span Chinese priority for the shuangpin fallback path. Do not change `rank`, `shuangpin_fallback_rank`, `merge`, `sentences`, `completions`, `SpellingStats`, or Lattice behavior.

- [ ] **Step 6: Run candidate regression checks**

```bash
cargo test -p engine --test golden --test mixed_input --test shuangpin_input
cargo test -p engine candidates::assemble
cargo test -p engine --test engine_prop --test lattice_prop
```

Expected: all candidate text order, kinds, spans, raw fallback, English/Emoji insertion, and shuangpin fallback assertions pass unchanged. If a difference appears, fix the staged assembly policy rather than changing Scorer or lattice logic.

- [ ] **Step 7: Commit candidate assembly**

```bash
git add core/crates/engine/src/candidates/assemble.rs core/crates/engine/src/candidates/mod.rs core/crates/engine/src/engine.rs core/crates/engine/src/candidates/assemble/mixed_input_tests.rs core/crates/engine/tests/golden.rs core/crates/engine/tests/mixed_input.rs core/crates/engine/tests/shuangpin_input.rs
git commit -m "refactor(engine): separate candidate assembly stages"
```

---

### Task 4: Lock the Engine-to-AI-to-FFI Candidate Contract

**Files:**
- Modify: `core/crates/ffi/src/host/l2.rs`
- Modify: `core/crates/ffi/src/ai_host/wake.rs` only if the mapping is currently duplicated and can be centralized without ABI change
- Modify: `core/crates/ffi/src/slice.rs` only if focused tests expose a projection mismatch
- Test: `core/crates/ffi/src/host/l2/tests.rs`
- Test: `core/crates/ffi/tests/ai_wire.rs`
- Test: `core/crates/ffi/src/ai_wire/l2_promotion_wire.rs`
- Test: `core/crates/ai/tests/{candidate,candidate_runtime,l2_sentence_candidates}.rs`

**Interfaces:**
- Consumes `engine::Candidate`/`CandidateKind`, `ai::CandidateItem`/`CandidateKind`/`CandidateSnapshot`, `format::ai_contract::CandidateIdentity`, and current FFI wire encoders/decoders.
- Produces a single private mapping helper in `core/crates/ffi/src/host/l2.rs` if useful:
  - `fn ai_candidate_kind(kind: engine::CandidateKind) -> ai::CandidateKind`
- Keeps the intentional projections explicit: Engine `English` and `Emoji` retain their Engine/FFI kinds, while the AI snapshot maps them to its existing `Word`/`Raw` categories; identity/proof validation remains owned by `format` and Engine registration.

- [ ] **Step 1: Add mapping contract tests**

In `core/crates/ffi/src/host/l2/tests.rs`, assert the mapping for every Engine candidate kind, including `English`, `Emoji`, and `Completion`, plus preservation of candidate text, key span, stable snapshot rank, and candidate ID assignment. Assert that the AI snapshot does not mint Engine proof or token fields.

- [ ] **Step 2: Centralize only duplicated kind conversion**

If the current inline matches are equivalent, add the private `ai_candidate_kind` helper and use it from the L2 snapshot builder. Do not merge Engine and AI enums, add public conversion traits, or alter the FFI ABI. If a second mapping in `wake.rs` is semantically different because it handles provider display, keep it separate and document the reason.

- [ ] **Step 3: Add identity and wire round-trip coverage**

Extend existing FFI wire tests with a valid L1 identity and L2 identity containing nonzero frame/generation/span/proof fields, then assert encode/decode equality and rejection of mismatched generation, source, span, or token binding. Reuse existing `CandidateIdentity::validate`, L2 stamp, and proof tests; do not create a second validator.

- [ ] **Step 4: Verify learning and selection ownership**

Add or extend a host selection test proving that an AI/FFI candidate selection returns to Engine local validation and the normal commit/learning path. Assert the wire/AI metadata cannot independently cause learning or commit without Engine acceptance.

- [ ] **Step 5: Run cross-layer checks**

```bash
cargo test -p ffi --lib host::l2
cargo test -p ffi --test ai_wire
cargo test -p ai --test candidate --test candidate_runtime --test l2_sentence_candidates
cargo test -p ffi --test l2_commit_ledger
```

Expected: all existing L2/L3 proof, generation, selection, and wire fixtures remain green; no public ABI or serialized tag changes occur.

- [ ] **Step 6: Commit the cross-layer contract**

```bash
git add core/crates/ffi/src/host/l2.rs core/crates/ffi/src/ai_host/wake.rs core/crates/ffi/src/slice.rs core/crates/ffi/src/host/l2/tests.rs core/crates/ffi/tests/ai_wire.rs core/crates/ffi/src/ai_wire/l2_promotion_wire.rs core/crates/ai/tests/candidate.rs core/crates/ai/tests/candidate_runtime.rs core/crates/ai/tests/l2_sentence_candidates.rs core/crates/ffi/tests/l2_commit_ledger.rs
git commit -m "test(ffi): lock candidate identity projections"
```

---

### Task 5: Document and Test the Existing Prediction Seam

**Files:**
- Modify: `core/crates/engine/src/engine.rs`
- Modify: `core/crates/lm/src/model.rs` only if the existing successor contract needs a clarifying doc comment
- Modify: `core/crates/engine/tests/predictions.rs`
- Modify: `docs/superpowers/specs/2026-10-30-core-engine-connection-refactor-design.md` only if implementation discovers a factual wording correction

**Interfaces:**
- Consumes existing `Engine::predictions(limit) -> Vec<Candidate>` and `LanguageModel::successors(previous, limit)`.
- Produces no new public prediction API, no personal-n-gram prediction behavior, no trigram behavior, and no async worker/runtime.

- [ ] **Step 1: Make the current boundary explicit in code documentation**

Keep the existing `Engine::predictions` signature and state that it is a bounded static-bigram successor query, independent of `Scorer` personal interpolation and host-side debounce/cancellation. Clarify that async scheduling belongs to the host and is outside core.

- [ ] **Step 2: Complete prediction regression coverage**

Finish the Task 1 tests for no context, no LM, limit handling, static successor order, and learner-only bigram exclusion. Ensure the test uses real `LanguageModel`/Engine behavior rather than a copy of the query algorithm.

- [ ] **Step 3: Run the focused prediction checks**

```bash
cargo test -p engine --test predictions
cargo test -p engine --test scorer_personal
cargo test -p lm
```

Expected: current prediction behavior is unchanged and the plan explicitly leaves personal predictions/trigram/async scheduling to a future approved design.

- [ ] **Step 4: Commit the prediction seam**

```bash
git add core/crates/engine/src/engine.rs core/crates/lm/src/model.rs core/crates/engine/tests/predictions.rs
git commit -m "docs(core): clarify static prediction seam"
```

---

### Task 6: Evidence-Based Cleanup, Active Documentation, and Final Verification

**Files:**
- Modify only active documentation whose current guidance still contradicts the approved v2 behavior, starting with `core/CLAUDE.md` and `docs/superpowers/specs/2026-09-19-core-engine-design.md` if the stale text is normative there
- Modify/remove code exports only after call-graph and compiler evidence identifies an unused public/internal symbol
- Do not rewrite historical decision/spec/plan documents merely because they mention superseded ideas; preserve their historical record and add a current supersession pointer where needed
- Test/inspect: `core/crates/engine/src/lib.rs`, graphify output, Cargo metadata, all changed package tests

**Interfaces:**
- Consumes the completed Tasks 1–5 contracts and the existing graphify/call-graph evidence.
- Produces only cleanup that is proven safe by references, compiler diagnostics, Clippy, and tests; no speculative deletion.

- [ ] **Step 1: Re-run structural evidence after refactoring**

Run `graphify update /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul --force --no-cluster` from the worktree, inspect references to any candidate assembly symbols changed in Task 3, and run `cargo metadata --no-deps --format-version 1` to confirm no forbidden runtime dependency was added. Compare the public module surface in `core/crates/engine/src/lib.rs` against real external references before changing visibility.

- [ ] **Step 2: Remove only proven dead code or stale exports**

For each candidate, require no non-test references, no public API/FFI use, and a passing package build after removal. Keep compatibility exports when their removal would change the public contract; record the reason in the final report. Do not delete `Lattice`, DAG, Scorer, Lexicon, proof, or learning seams because they look unused from a single file.

- [ ] **Step 3: Update active stale guidance**

Remove or supersede only normative references that describe the old SentenceScorer/L2 re-ranking or independent sentence-association behavior. Add links to the current v2/L2 proof semantics and this design/plan where appropriate. Leave historical documents intact unless they are explicitly labeled current guidance.

- [ ] **Step 4: Run the final verification set**

From `/Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul/core`:

```bash
cargo fmt --all --check
cargo clippy --all-targets --all-features -- -D warnings
cargo test --workspace
git -C /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul diff --check
git -C /Volumes/TBU/Workspace/Lingxi/.worktrees/engine-overhaul status --short --branch
```

If the repository’s memory guard requires a preflight, check available memory before each workspace-wide Cargo invocation and defer the command when it is below the documented threshold. Record actual P50/P95/P99 results only if the affected benchmark is run; do not claim an unmeasured performance target.

- [ ] **Step 5: Commit cleanup and documentation**

```bash
git add core docs
git commit -m "chore(core): clean stale engine guidance"
```

Use the actual scope of the final diff if the commit contains proven dead-code removal as well.

- [ ] **Step 6: Prepare the delivery report**

Report the worktree branch, commit list, changed files, preserved contracts, actual commands/results, any intentionally untouched historical docs or public exports, and residual risks. Do not claim catalog host integration, prediction expansion, benchmark compliance, or dead-code removal unless the corresponding code and test evidence exists.

## Dependency and Parallelism

- Task 1 is the baseline gate.
- Tasks 2 and 3 are independent after Task 1 and may run in separate worktrees because Task 2 owns `dict/src/catalog.rs`, `engine/src/base.rs`, `engine/src/engine.rs`, while Task 3 owns `engine/src/candidates/assemble.rs` and candidate tests. Merge Task 2 first if Task 4 needs its new Engine adoption API.
- Task 4 follows Tasks 2 and 3 because it validates the final candidate and generation behavior at the FFI boundary.
- Task 5 can run after Task 1, but merge it before final documentation so the plan’s prediction boundary is reflected in the final code.
- Task 6 is last and must inspect the integrated branch.

## Rollback Points

- If catalog materialization changes file selection or base/domain semantics, revert Task 2 while retaining its failing/characterization tests and revise the snapshot adapter; do not weaken the tests to preserve the old disconnected path.
- If candidate output changes, revert only the staged policy extraction in Task 3 and leave lattice/scoring untouched.
- If identity tests reveal a real field loss, fix the narrow conversion boundary in Task 4; do not merge the Engine/AI/format types.
- If final cleanup cannot prove a symbol is dead, leave it in place and document the evidence gap.
