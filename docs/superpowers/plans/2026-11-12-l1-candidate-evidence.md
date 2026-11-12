# L1 Candidate Evidence Refactor Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Lingxi’s existing L1 pipeline reliably produce, rank, select, and commit the requested sentence, completion, mixed-input, typo-correction, initials, and English-display examples.

**Architecture:** Keep the incremental `Lattice` and raw-key composition as the sole L1 search and consumption path. Add fixture-driven production tests first, repair the owning candidate evidence or input layer only where a fixture fails, and fix English resource display at candidate assembly while retaining lowercase keys for lookup. Use one evidence sort/merge path for sentence, prefix, completion, correction, English, and raw candidates.

**Tech Stack:** Rust workspace, `pinyin`, `dict`, `engine`, `learning`, existing `EnglishIndex`, `CandidateEvidence`, `Lattice`, Cargo guarded by `apple/Scripts/cargo-guarded.sh`.

**Spec:** `docs/superpowers/specs/2026-11-12-l1-candidate-evidence-design.md`

## Global Constraints

- All code work stays in worktree branch `l1-candidate-refactor`; do not modify `main`.
- L1 remains independent of AI and immediately usable when AI is unavailable.
- Preserve the dependency direction `format → pinyin → dict → engine → learning`; do not introduce a reverse dependency or a second search pipeline.
- Rust core does not read clocks, create threads, or access the network; do not add Tokio or other runtime dependencies.
- The engine key path must not panic or return errors; use checked indexing for untrusted spans and selection indices.
- Original composition keys remain authoritative for partial selection, remaining suffixes, Enter, and raw fallback.
- Every Cargo command runs from `core/` through `/Volumes/TBU/Workspace/Lingxi/apple/Scripts/cargo-guarded.sh`.
- Tests run from package directories, never from the repository root.
- Do not commit external or restricted large dictionaries; use small auditable fixtures and existing generated local resources for full-data evaluation.
- Do not claim the v2.0 P95/P99 targets without measuring P50/P95/P99.

## Review Focus

- **Exact word versus completion:** `zhongg` must keep `中国` and the other requested completions visible, while an exact full word must not be displaced by a completion. Test in Task 1 and pin source/coverage ordering in Task 3.
- **Prefix selection and raw suffix:** selecting `想去字节` from `xiangquzijieshangban` must commit only that prefix and preserve the remaining raw keys. Test in Task 1 and verify against existing selection/commit contracts in Task 4.
- **Correction versus deliberate input:** `weixni` and `zhognguo` may expose corrected words, but Enter must still use original keys and a corrected candidate must retain its original span. Test in Task 1; repair correction only in Task 4 if recall fails.
- **Mixed initials in the middle:** `wanqky` and `yongzwen` must parse full-pinyin and initial-abbreviation edges in one path without allowing a weak abbreviation to suppress a precise candidate. Test in Task 1 and verify spelling evidence in Task 3.
- **English lookup key versus display spelling:** `wechat` and `github` must look up lowercase keys while showing and committing `WeChat` and `GitHub`, including prefix candidates. Test in Task 2.

---

### Task 1: Add requested production-path fixture tests

**Files:**
- Create: `core/crates/engine/tests/requested_examples.rs`
- Modify: `core/crates/engine/tests/mixed_input.rs` only if an existing test name/assertion must be generalized from lowercase English behavior
- Read-only reference: `core/crates/engine/tests/golden.rs`, `core/crates/engine/tests/engine_raw_commit.rs`, `core/crates/engine/tests/keyboard_correction.rs`, `core/crates/engine/tests/l1_edit_dag.rs`, `core/crates/engine/tests/mixed_input.rs`

**Interfaces:**
- Consumes: `engine::Engine`, `EngineConfig`, `Base`, `InputScheme`, `KeyEvent`, `CandidateKind`, `EnglishIndex`, and existing `engine::testkit::{user_dictionary, ...}` helpers.
- Produces: named integration tests that fail against the current implementation where the design contract is missing; no new production API.

- [ ] **Step 1: Write the fixture and key-driving helpers**

Create a small, deterministic `Base` containing only the user-provided Chinese words/phrases needed by the examples, with readings and frequencies chosen so the requested ordering is meaningful. Add English rows for `wechat`/`WeChat` and `github`/`GitHub`. Keep fixture construction local to the test file and use the existing `user_dictionary`/English resource format rather than introducing a new test dependency.

Add helpers with these responsibilities:

- `engine(correction: bool) -> Engine`, using `InputScheme::QuanPin` and explicit correction configuration;
- `type_keys(engine: &mut Engine, keys: &str) -> Frame`;
- `texts(engine: &Engine, frame: &Frame) -> Vec<String>`;
- `type_each_key(...) -> Vec<Vec<String>>` for the no-disappearance probe.

- [ ] **Step 2: Write the failing example assertions**

Add tests with these names and assertions:

```rust
#[test]
fn xiangquzijieshangban_keeps_sentence_and_prefix_candidates() { ... }

#[test]
fn selecting_xiangquzijieshangban_prefix_preserves_raw_suffix() { ... }

#[test]
fn hengxianghouxuanci_orders_sentence_prefix_and_character_candidates() { ... }

#[test]
fn zhongg_completion_remains_visible_as_keys_are_added() { ... }

#[test]
fn swapped_full_pinyin_recovers_weixni_and_zhognguo() { ... }

#[test]
fn mixed_full_pinyin_and_initials_recall_wanqky_and_yongzwen() { ... }

#[test]
fn initials_recall_bjdx_and_sz() { ... }
```

The first test asserts the first five resolved texts are exactly `想去字节上班`, `想去字节`, `想去字节商办`, `想去自解上班`, `想去`; it also asserts the full sentence covers the entire input and the prefix candidate covers only its phrase span. The `hengxianghouxuanci` test asserts the first six resolved texts are exactly `横向候选词`, `横向`, `横向后选词`, `横`, `哼`, `衡`.

The `zhongg` test asserts all of `中国`, `中共`, `忠告`, `中高`, `重工` are present and that the target remains present at every incremental state in which it is expected, without requiring an exact full-dictionary tail. The typo test asserts corrected Chinese text and original key span, then separately checks `Enter` commits the raw key sequence. The mixed and initials tests assert the requested Chinese text is present with the expected full key span; they do not force an unverified global rank until the fixture demonstrates the ranking.

- [ ] **Step 3: Add selection, suffix, and raw-coordinate assertions**

For `xiangquzijieshangban`, select the candidate whose resolved text is `想去字节`, assert the event produces no immediate commit, assert the remaining engine keys are the suffix `shangban`, and assert the next Space commits the selected prefix plus the suffix’s normal candidate result. For a corrected candidate, assert `Enter` returns the original raw input and does not silently commit the corrected text.

- [ ] **Step 4: Run the focused test file and record the first failures**

Run:

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test requested_examples -- --nocapture
```

Expected: the new tests compile; failures identify whether the missing behavior is English display, candidate recall, evidence ordering, correction integration, or fixture setup. Do not change production code before recording the first failing assertion.

- [ ] **Step 5: Commit the test contract**

```bash
git add core/crates/engine/tests/requested_examples.rs core/crates/engine/tests/mixed_input.rs
git commit -m "test(engine): cover requested pinyin examples"
```

Only commit the test file and any narrowly necessary test assertion update.

---

### Task 2: Preserve English resource display spelling through candidate assembly

**Files:**
- Modify: `core/crates/engine/src/candidates/assemble.rs:english_evidence, english_candidate`
- Modify: `core/crates/engine/src/english.rs:EnglishEntry` documentation comment
- Modify: `core/crates/engine/tests/mixed_input.rs:english fixtures and exact/prefix English tests`
- Test: `core/crates/engine/tests/requested_examples.rs:english_display_spelling_is_used_for_exact_and_prefix_candidates`

**Interfaces:**
- Consumes: `EnglishEntry<'_> { key, display, frequency }`, existing exact/prefix lookup and `CandidateEvidence`.
- Produces: candidates whose lookup and coverage use `entry.key`, while `Candidate.text`, `Engine::resolve`, Select, and Space commit use `entry.display`; no public signature changes.

- [ ] **Step 1: Add failing display assertions**

Extend the English fixture with `wechat → WeChat` and `github → GitHub`. Add exact and prefix cases that assert the resolved candidate text and commit are `WeChat` and `GitHub`, while raw input remains lowercase. Include a prefix case such as `githu` if the resource returns the completion.

Run:

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test mixed_input exact_english -- --nocapture
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test requested_examples english_display_spelling_is_used_for_exact_and_prefix_candidates -- --nocapture
```

Expected: current exact lowercase behavior fails at the display assertion, confirming the owning layer.

- [ ] **Step 2: Change candidate construction at the resource boundary**

In `english_candidate(entry: &EnglishEntry<'_>, key_len: usize) -> Candidate`, construct `TextRef::Owned(entry.display.to_owned())`. In `english_evidence`, keep `entry.key` for exact matching against `raw_keys`, generation ordering, lookup and coverage; use `entry.display` for the stable candidate text used by candidate resolution and resource deduplication. Preserve the existing raw fallback and Chinese-before-English policy.

Update the `EnglishEntry` comment in `core/crates/engine/src/english.rs` so it states that `key` is the folded lookup identity and `display` is the spelling shown and committed by normal candidates.

- [ ] **Step 3: Run English and mixed-input regressions**

Run:

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test mixed_input
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test requested_examples english_display_spelling_is_used_for_exact_and_prefix_candidates
```

Expected: all English candidates preserve dictionary display spelling; lowercase exact English, Chinese-before-English ordering, selected-Chinese plus remaining-English, and raw fallback tests remain green.

- [ ] **Step 4: Commit the resource-boundary fix**

```bash
git add core/crates/engine/src/candidates/assemble.rs core/crates/engine/src/english.rs core/crates/engine/tests/mixed_input.rs core/crates/engine/tests/requested_examples.rs
git commit -m "fix(engine): preserve English display spelling"
```

---

### Task 3: Repair candidate evidence and completion ordering at the failing owner

**Files:**
- Inspect and modify only the failing owner among: `core/crates/engine/src/candidates/completion.rs`, `core/crates/engine/src/candidates/prefix.rs`, `core/crates/engine/src/candidates/sentence.rs`, `core/crates/engine/src/candidates/evidence.rs`, `core/crates/engine/src/candidates/evidence/sort.rs`, `core/crates/engine/src/candidates/assemble.rs`
- Test: `core/crates/engine/tests/requested_examples.rs`
- Test: existing focused modules under `core/crates/engine/src/candidates/` and `core/crates/engine/tests/domain_completion.rs`

**Interfaces:**
- Consumes: existing `Sentence`, `Ranked`, `CandidateEvidence`, `CoverageEvidence`, `SourceEvidence`, `ScoreEvidence`, `StableEvidence`, `merge`, `completions`, and `assemble_with_resources_evidence` signatures.
- Produces: stable unified ordering and deduplication without adding a second candidate pipeline or changing `Engine` public APIs.

- [ ] **Step 1: Classify each Task 1 failure before editing**

For every failed target, use the smallest diagnostic needed:

- target absent from all evidence → inspect `quanpin`, `dag`, `lattice`, `prefix`, or `completion` recall;
- target present in internal source but absent after assembly → inspect `CandidateEvidence` creation, `merge_evidence`, `sort_and_dedupe`, or resource insertion;
- target present but ordered incorrectly → inspect `CoverageEvidence`, completion penalty, spelling penalty, source tier, and final comparator;
- target appears then disappears across incremental input → inspect completion eligibility and full-path selection, then add a regression at the exact transition;
- duplicate or wrong `CandidateKind` → inspect source ownership and stable identity merge.

Do not increase beam widths or correction budgets until the evidence path has been identified.

- [ ] **Step 2: Add the narrowest failing unit regression**

For the identified owner, add a unit test beside the implementation that asserts the smallest invariant, such as:

- a full exact word outranks a completion covering the same input;
- a legal completion remains emitted after a shorter intermediate key state;
- an abbreviation in the middle of a mixed path carries its abbreviation penalty but does not remove the exact path;
- sentence and prefix candidates with the same text retain the stronger static identity and correct `CandidateKind`;
- a corrected proof is merged without replacing a zero-correction proof.

Use the existing structs and helper constructors. Do not expose a new public API just to test an internal invariant.

- [ ] **Step 3: Implement the minimal evidence or recall correction**

Keep the current ownership boundaries:

- `completion.rs` remains responsible only for legal full-exact completion candidates;
- `prefix.rs` remains responsible for prefix lookup and correction lookup limits;
- `sentence.rs` remains responsible for lattice trace projection;
- `evidence.rs`/`evidence/sort.rs` remains the single source of coverage, source, score, identity, and text ordering;
- `assemble.rs` remains the cross-source merge and resource insertion boundary.

Any new tunable belongs in the owning crate’s `constants.rs`/`EngineConfig`, not as an inline magic number. Preserve raw full-span fallback and exact Chinese precedence.

- [ ] **Step 4: Run focused and requested-example tests**

Run:

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo test -p engine --lib candidates
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test domain_completion
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test requested_examples -- --nocapture
```

Expected: the new target order/recall assertions pass, and existing candidate evidence/completion behavior remains green.

- [ ] **Step 5: Commit the evidence repair**

```bash
git add core/crates/engine/src/candidates core/crates/engine/tests/requested_examples.rs core/crates/engine/tests/domain_completion.rs
 git commit -m "fix(engine): stabilize l1 candidate evidence"
```

The staged file list must contain only the owner identified by the failure classification and its tests.

---

### Task 4: Repair correction or mixed-input wiring only if target tests prove a gap

**Files:**
- Inspect and modify only if needed: `core/crates/pinyin/src/quanpin.rs`, `core/crates/pinyin/src/correction.rs`, `core/crates/engine/src/dag.rs`, `core/crates/engine/src/lattice/arcs.rs`, `core/crates/engine/src/scorer.rs`, `core/crates/engine/src/config.rs`
- Test: `core/crates/pinyin/src/quanpin.rs` or `core/crates/pinyin/src/correction.rs` unit tests for local edge/generator invariants
- Test: `core/crates/engine/tests/keyboard_correction.rs`, `core/crates/engine/tests/l1_edit_dag.rs`, `core/crates/engine/tests/lattice_prop.rs`, `core/crates/engine/tests/requested_examples.rs`

**Interfaces:**
- Consumes: existing `pinyin::correction::{CorrectionBudget, CorrectionSpan}`, `engine::dag::paths_from`, `Lattice`, `SpellingStats`, and `EngineConfig::edge_options`.
- Produces: the same public input and commit behavior, with one validated correction per path and original key coordinates preserved.

- [ ] **Step 1: Reproduce the missing correction or mixed path independently**

If a requested word is absent, assert the relevant edge/path before changing scoring:

- `weixni` must produce a validated `CorrectionSpan` for `wei xin` at the original input span;
- `zhognguo` must produce a validated `CorrectionSpan` for `zhong guo` at the original input span;
- `wanqky` and `yongzwen` must contain a path composed of full-pinyin and abbreviation edges with the expected span;
- `bjdx` and `sz` must produce abbreviation edges at every required syllable position.

If the path exists but ranks below the visible limit, return to Task 3 rather than changing the correction generator.

- [ ] **Step 2: Add a minimal unit regression for the failing layer**

Pin the exact edge/span, `SpellingKind`, original bounds, correction count, or mixed spelling counts. Keep the test independent of the full candidate ranking so the failure remains local.

- [ ] **Step 3: Implement the smallest correction**

Reuse the existing swap-first, neighbor-key, insertion/deletion generator and shared budget. Preserve `MAX_CORRECTION_PROBES = 512`, `MAX_CORRECTION_SPANS = 32`, one correction edge per path, and raw-coordinate bounds unless a measured fixture demonstrates a concrete need to change one of them. Do not make correction candidates outrank exact candidates by changing a global penalty without a regression proving the tradeoff.

- [ ] **Step 4: Run correction, lattice-property, and requested-example tests**

Run:

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo test -p pinyin quanpin
../apple/Scripts/cargo-guarded.sh cargo test -p pinyin correction
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test keyboard_correction
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test l1_edit_dag
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test lattice_prop
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test requested_examples -- --nocapture
```

Expected: correction and mixed examples pass without changing existing raw Enter, one-edit, or lattice invariants.

- [ ] **Step 5: Commit only if this task changed production code**

```bash
git add core/crates/pinyin core/crates/engine/src/dag.rs core/crates/engine/src/lattice core/crates/engine/src/scorer.rs core/crates/engine/src/config.rs core/crates/engine/tests core/crates/pinyin/src
 git commit -m "fix(engine): wire requested correction paths"
```

If the existing correction and mixed-input implementation passes unchanged, record that result in the final report and do not create a no-op commit.

---

### Task 5: Add incremental stability probe and remove proven dead code

**Files:**
- Modify: `core/crates/engine/tests/requested_examples.rs` or create `core/crates/engine/tests/candidate_probe.rs` if the helper is reusable beyond the requested fixtures
- Modify: only files containing helpers proven unused after the preceding changes
- Test: `core/crates/engine/tests/lattice_prop.rs` and requested example probe tests

**Interfaces:**
- Consumes: `Engine::handle`, `Engine::resolve`, `Frame`, candidate `key_span` and `CandidateKind`.
- Produces: a fixture-driven “appears then disappears” check and a clean reference graph for removed helpers; no runtime probe dependency.

- [ ] **Step 1: Implement the bounded per-key probe**

For each target input, type one byte at a time and record resolved candidate texts and spans. Assert that once `中国` is recalled for the intended `zhongg` completion state it is not lost at the next valid continuation without an evidence change that explains the loss. Apply the same check to the sentence target where the fixture expects it to remain visible.

- [ ] **Step 2: Run the probe and property regressions**

Run:

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test requested_examples candidate_probe -- --nocapture
../apple/Scripts/cargo-guarded.sh cargo test -p engine --test lattice_prop
```

Expected: no target candidate appears and then disappears unexpectedly; incremental and full rebuild results remain equivalent.

- [ ] **Step 3: Scan for dead paths before deleting anything**

Use `rg` and `cargo check` to prove each candidate helper or obsolete branch has no callers outside tests, `explain`, FFI, or host-facing interfaces. Delete only code replaced by the unified evidence path. Keep compatibility APIs that remain referenced.

- [ ] **Step 4: Run formatting and focused checks**

```bash
cd core
../apple/Scripts/cargo-guarded.sh cargo fmt --all --check
../apple/Scripts/cargo-guarded.sh cargo clippy -p pinyin -p engine --all-targets --all-features -- -D warnings
../apple/Scripts/cargo-guarded.sh cargo test -p engine
```

- [ ] **Step 5: Commit cleanup and probe**

```bash
git add core/crates/engine/tests core/crates/engine core/crates/pinyin
git commit -m "test(engine): add incremental candidate probe"
```

---

### Task 6: Measure, review, and validate the complete branch

**Files:**
- Modify: `core/crates/engine/tests/l1_track_a_p99.rs` only if the existing benchmark cannot report the separate metrics required by the design
- Create: `.superpowers/sdd/2026-11-12-l1-candidate-refactor/` evidence files if that ignored evidence convention is used by the repository
- Review: all branch changes against `main`

**Interfaces:**
- Consumes: completed L1 candidate implementation and existing track-A performance harness.
- Produces: reproducible test/performance evidence and a reviewable branch ready for integration; no product behavior beyond prior tasks.

- [ ] **Step 1: Run the complete Rust verification sequence**

From `core/`, run the repository-required checks through the guarded script:

```bash
../apple/Scripts/cargo-guarded.sh cargo fmt --all --check
../apple/Scripts/cargo-guarded.sh cargo clippy --all-targets --all-features -- -D warnings
../apple/Scripts/cargo-guarded.sh cargo test --workspace
```

Run coverage and audit if the repository environment supports them:

```bash
../apple/Scripts/cargo-guarded.sh cargo llvm-cov --workspace --fail-under-lines 80
../apple/Scripts/cargo-guarded.sh cargo audit
```

- [ ] **Step 2: Run the existing Track A performance test and report percentiles**

Use the existing `l1_track_a_p99` harness, extending only its reporting if needed, and record P50/P95/P99 for key handling, L1 candidate generation/first frame, and any candidate application work measured by the harness. Report raw values, sample count, device/environment, and failures; do not convert targets into claims.

- [ ] **Step 3: Review the branch against `main`**

Run:

```bash
git diff --check main...HEAD
git diff --stat main...HEAD
git status --short --branch
git log --oneline --decorate main..HEAD
```

Confirm that only the design, tests, owning L1 modules, and evidence artifacts changed; confirm no generated data, secrets, restricted dictionary, or unrelated platform code was added.

- [ ] **Step 4: Perform an independent final review**

Use a fresh read-only reviewer on the complete branch. The review must specifically check raw-coordinate preservation, exact-versus-completion ordering, English display identity, correction budget invariants, learning/commit behavior, and dead-code cleanup. Resolve every high-confidence finding before integration.

- [ ] **Step 5: Commit any final review fixes and report limitations**

Use a conventional commit such as:

```bash
git commit -m "fix(engine): complete l1 candidate wiring"
```

The final report must list tests and measured percentiles, changed files, remaining edge cases, and explicitly state what was not tested or not changed.
