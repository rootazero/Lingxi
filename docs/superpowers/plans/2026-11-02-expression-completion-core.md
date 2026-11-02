# Expression Completion Core (Rust) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add `ProofKind::ExpressionCompletion` (wire tag 5) to Rust core with sentence-tier validation limits, engine per-character reading checks, ranking as the lowest tier, and L2.B promotion exclusion.

**Architecture:** Extend `ProofKind` enum with a 6th variant, reuse `ContextSentence` validation and syllable caps (64/64/256), add engine branch with strict per-character lexicon lookups, use negative `proof_rank` to enforce last-tier placement, raise wire codec candidate-list caps to SENTENCE uniformly (per-kind validation then enforces the kind limits), exclude from promotion decisions in `host/l2.rs`.

**Tech Stack:** Rust workspace, existing `format`, `engine`, `ai`, `ffi` crates; no new dependencies. Tests via `cargo test`, guard with `/tmp/lingxi-cargo-dual-wrap.sh`.

**Spec:** `docs/superpowers/specs/2026-11-02-expression-completion-design.md` (approved 2026-11-02, main e0c7a59).

## Verified Corrections (authoritative; supersede task text where they conflict)

- Task code blocks are sketches. Use the real helpers and types in each crate; read the surrounding code first. Do not invent helpers.
- Engine tests (`core/crates/engine/src/engine/l2/tests.rs`) must use characters/readings that exist in the fixture lexicon built by the existing helpers (`fuzzy_engine`, `registered_engine`, `domain_engine`, `DOMAIN_SYLLABLES`, ...). Use real syllables; for rejection tests, use a real syllable whose character is absent from the lexicon, or a known character with a wrong reading. The rejection case must test one bad character inside an otherwise valid ≥4+≥1 completion.
- `rank_validated_candidates`/`proof_rank` are private in `core/crates/ai/src/l2_contract.rs`. Test ranking via an in-module `#[cfg(test)]` test or through the public `revalidate_locally`/rebuild path. Do not make them public just for tests.
- Also check the remaining L2_TEXT caps on every path a completion candidate travels: `l2_contract.rs:86` BoundedLocalCandidate, `:748/:765` `L2ProviderWord::local_claim`, and the overlay writer in `core/crates/ffi/src/ai_wire/l2_overlay.rs`. Raise to SENTENCE caps only where a completion candidate passes, while existing kinds keep their per-kind limits via `validate()`.
- Add an ExpressionCompletion case (tag 5) to the cross-language golden overlay fixture (`l2_overlay.rs:300-350` golden_overlay_decisions_match_the_shared_cross_language_fixture and its shared fixture file). Plan 2 consumes the same fixture on the Swift side.
- `ai_contract.rs:284-311`: BoundedContinuation and ContextSentence share a match arm. Add a separate ExpressionCompletion arm. `typed_count >= 4` counts only the unselected input syllables (`typed_syllables`).
- Promotion exclusion test: use the existing `promote_claim` helper at `core/crates/ffi/src/host/l2/tests.rs:1333`, and assert that a decision targeting a completion text is cleared.
- Timing: `host/l2.rs:785-791` only filters `sentence_candidate`. A completion comes through `replacement_candidates`, so Rust has no timing change. The host-side gate is in Plan 2.
- Learning: `core/crates/engine/src/commit.rs:123` `confirmed_expression` returns None above 16 chars/64 bytes. Commit still works and learning is skipped. Keep this and add a test that committing a >16-char completion succeeds.

## Global Constraints

- Work in `.worktrees/expression-completion` on new branch `expression-completion` from `main` HEAD. No other worktree mutation, no install/push/merge.
- Minimum typed syllables ≥ 4, minimum continuation ≥ 1. Text = Han characters only (`is_han`), character count = syllable count.
- Use `SENTENCE_TEXT_SCALARS` (64), `SENTENCE_TEXT_BYTES` (256), `SENTENCE_MAX_SYLLABLES` (64) as caps, matching `ContextSentence`.
- Engine per-character check: every character must have its declared syllable as a valid single-character reading in the local lexicon, via `lexicon().find(slice::from_ref(syllable), &character.to_string())`. Reject if any character fails this check.
- Ranking: change `proof_rank` return type from `u8` to `i8` and return `-1` for ExpressionCompletion, so it sorts last regardless of confidence.
- L2.B promotion: explicitly exclude ExpressionCompletion from promotion targets in `ffi/host/l2.rs:1034-1042`, parallel to ContextSentence exclusion.
- Timing gate: ExpressionCompletion does NOT require `timing_eligible`. Host-side CloudCodec already gates ContextSentence at `validate_and_parse_raw_response:444` and `timing_eligible_candidates:785-791` (only sentence_candidate removed, replacement_candidates flow through); Rust has no timing check for ContextSentence either, so no Rust change needed (verified in spec §调度与门禁豁免 and core researcher del_mvyxa1b7_zc02).
- Wire codec: raise candidate-list caps from L2_TEXT to SENTENCE in both write_candidate_list and read_candidate_list (all candidates, regardless of proof_kind). Per-kind validation then enforces the kind limits.
- All changes compile with `cargo build -p <crate>`, pass `cargo test -p <crate>`, `cargo fmt --all --check`, `cargo clippy --all-targets --all-features -- -D warnings`. Run via `/tmp/lingxi-cargo-dual-wrap.sh` (dual lock + 4 GiB guard).
- cbindgen regeneration at end: `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h`, then `git diff --exit-code core/crates/ffi/include/`.

## Review Focus

1. **Per-character reading strictness**: Any character whose lexicon single-reading lookup fails must cause validation failure. A candidate with one unknown or mismatched character must be rejected, not accepted as OOV. Test: `expression_completion_rejects_character_with_no_lexicon_reading` in `engine/src/engine/l2/tests.rs`.
2. **Prefix/suffix consistency**: `typed_syllables[..]` must equal `normalized_syllables[..typed_count]`, and `continuation_syllables` must equal `normalized_syllables[typed_count..]`. Total syllable count must equal character count. Test: `expression_completion_rejects_mismatched_prefix_or_suffix` in `format/tests/ai_contract.rs`.
3. **Ranking last-tier enforcement**: A high-confidence ExpressionCompletion must never outrank any Exact/Correction/BoundedContinuation/ContextSentence, regardless of confidence. Test: `ranks_expression_completion_last_despite_high_confidence` in `ai/tests/l2_provider_contract.rs`.
4. **Promotion exclusion**: Attempting to promote an ExpressionCompletion target must clear the claim (like ContextSentence does at `host/l2.rs:1034`). Test would require FFI-level integration; unit-test the exclusion logic by inspecting claim after `resolve_l2_promotion`.
5. **Wire round-trip with tag 5 and raised caps**: Encode ProofKind::ExpressionCompletion → wire tag 5, decode tag 5 → ProofKind::ExpressionCompletion. Both directions must preserve all fields when within sentence caps. Test: `expression_completion_round_trip` in `ffi/src/ai_wire/l2_codec.rs` (tests module).

---

## File & Module Ownership

| File/Module | Responsibility | Tasks |
|---|---|---|
| `core/crates/format/src/ai_contract.rs` | ProofKind enum, wire digest tag, validate() dispatcher | 1, 2 |
| `core/crates/format/src/parse_proof.rs` | ReadingSpan syllable cap check by proof_kind | 2 |
| `core/crates/format/tests/ai_contract.rs` | Validation contract tests | 1 |
| `core/crates/engine/src/engine/l2.rs` | Engine validation dispatcher, per-character reading check | 3 |
| `core/crates/engine/src/engine/l2/tests.rs` | Engine proof tests | 3 |
| `core/crates/ai/src/l2_contract.rs` | Ranking + proof_rank | 4 |
| `core/crates/ai/tests/l2_provider_contract.rs` | Provider response ranking tests | 4 |
| `core/crates/ffi/src/ai_wire/l2_codec.rs` | Wire tag encode/decode, raise candidate-list caps | 5 |
| `core/crates/ffi/src/ai_wire/l2_codec/tests.rs` | Wire round-trip tests | 5 |
| `core/crates/ffi/src/host/l2.rs` | L2.B promotion exclusion | 6 |
| `core/crates/ffi/include/lingxi_track_a.h` | C FFI header (regenerated) | 7 |

---

### Task 1: Add ProofKind::ExpressionCompletion with wire tag 5

**Files:**
- Modify: `core/crates/format/src/ai_contract.rs:20-30` (enum), `:369-375` (digest_for)
- Test: `core/crates/format/tests/ai_contract.rs`

**Interfaces:**
- Produces: `ProofKind::ExpressionCompletion` variant, wire tag `5` in `digest_for` match.

- [ ] **Step 1: Write failing test**

Add to `core/crates/format/tests/ai_contract.rs`:
```rust
#[test]
fn expression_completion_proof_kind_exists() {
    use lingxi_format::ai_contract::ProofKind;
    let _kind = ProofKind::ExpressionCompletion;
}
```

- [ ] **Step 2: Run test, expect FAIL**

Run: `/tmp/lingxi-cargo-dual-wrap.sh cargo test -p format -- expression_completion_proof_kind_exists`

- [ ] **Step 3: Add variant**

In `ai_contract.rs:20-30`, add `ExpressionCompletion` after `ContextSentence`.

- [ ] **Step 4: Add digest tag**

In `ai_contract.rs:369-375`, add case: `ProofKind::ExpressionCompletion => 5,`

- [ ] **Step 5: Run test, expect PASS**

- [ ] **Step 6: Commit**

```bash
git add core/crates/format/src/ai_contract.rs core/crates/format/tests/ai_contract.rs
git commit -m "feat(format): add ProofKind::ExpressionCompletion with wire tag 5"
```

---

### Task 2: Extend validate() with ExpressionCompletion branch using sentence caps

**Files:**
- Modify: `core/crates/format/src/ai_contract.rs:250-320` (validate dispatcher), `core/crates/format/src/parse_proof.rs:43` (syllable cap check)
- Test: `core/crates/format/tests/ai_contract.rs`

**Interfaces:**
- Consumes: `ProofKind::ExpressionCompletion` from Task 1.
- Produces: Validation rules: ≥4 typed syllables, ≥1 continuation, sentence-tier caps, prefix/suffix consistency, Han-only text, character count = syllable count.

- [ ] **Step 1: Write failing tests**

Add to `core/crates/format/tests/ai_contract.rs`:
```rust
#[test]
fn expression_completion_validates_with_sentence_caps() {
    let claim = L2CandidateClaim {
        text: "千里之行始于足下".into(),
        typed_syllables: vec!["qian".into(), "li".into(), "zhi".into(), "xing".into()],
        normalized_syllables: vec!["qian".into(), "li".into(), "zhi".into(), "xing".into(),
                                    "shi".into(), "yu".into(), "zu".into(), "xia".into()],
        continuation_syllables: vec!["shi".into(), "yu".into(), "zu".into(), "xia".into()],
        key_span: ByteSpan { start: 0, end: 100 },
        proof_digest: [1; 32],
        proof_kind: ProofKind::ExpressionCompletion,
        source: CandidateSource::L2Candidate,
    };
    assert!(claim.validate().is_ok());
}

#[test]
fn expression_completion_rejects_mismatched_prefix_or_suffix() {
    let mut claim = L2CandidateClaim { /* 千里之行始于足下 valid structure */ };
    claim.typed_syllables = vec!["qian".into(), "li".into(), "zhi".into()]; // Only 3
    claim.normalized_syllables = vec!["qian".into(), "li".into(), "zhi".into(), "xing".into()];
    claim.continuation_syllables = vec!["xing".into()];
    assert!(claim.validate().is_err(), "Must reject typed < 4");
}
```

- [ ] **Step 2: Run tests, expect FAIL**

- [ ] **Step 3: Add validation branch**

In `ai_contract.rs:296-308`, after ContextSentence:
```rust
ProofKind::ExpressionCompletion => {
    if typed_count < 4 || continuation_count == 0
        || typed_count + continuation_count != base_count
        || self.normalized_syllables[..typed_count] != self.typed_syllables
        || self.normalized_syllables[typed_count..] != self.continuation_syllables
    {
        return Err(ContractError::Proof);
    }
}
```

At `:252-283`, change sentence check to: `self.proof_kind == ProofKind::ContextSentence || self.proof_kind == ProofKind::ExpressionCompletion`

- [ ] **Step 4: Update parse_proof syllable_path cap**

In `parse_proof.rs:43`, add ExpressionCompletion to the sentence condition.

- [ ] **Step 5: Run tests, expect PASS**

- [ ] **Step 6: Commit**

---

### Task 3: Engine validation with per-character single-reading check

**Files:**
- Modify: `core/crates/engine/src/engine/l2.rs:218-411` (validate_l2_exact_coverage dispatcher)
- Test: `core/crates/engine/src/engine/l2/tests.rs`

**Interfaces:**
- Consumes: `ProofKind::ExpressionCompletion` with validated structure from Task 2.
- Produces: Engine-level proof: `exact_path_exists` on typed_syllables, per-character single-reading lookup on full text, rejection of any unknown/mismatched character.

- [ ] **Step 1: Write failing tests**

Add to `core/crates/engine/src/engine/l2/tests.rs`:
```rust
#[test]
fn expression_completion_accepts_all_known_character_readings() {
    let mut engine = fuzzy_engine(FuzzyMask::empty());
    let (keys, stamp, _) = registered_engine(engine.clone());
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: "床前明月光".into(),
        typed_syllables: vec!["chuang".into(), "qian".into(), "ming".into(), "yue".into()],
        normalized_syllables: vec!["chuang".into(), "qian".into(), "ming".into(), "yue".into(), "guang".into()],
        continuation_syllables: vec!["guang".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::ExpressionCompletion,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    assert!(engine.prove_l2_candidate(&claim, &stamp).is_ok());
}

#[test]
fn expression_completion_rejects_character_with_no_lexicon_reading() {
    let mut engine = fuzzy_engine(FuzzyMask::empty());
    let (_, stamp, _) = registered_engine(engine.clone());
    let mut claim = /* same structure, text="㐀罕见字", syllables="qi han jian zi", typed=4 */;
    claim.proof_digest = claim.digest_for(&stamp);
    assert!(engine.prove_l2_candidate(&claim, &stamp).is_err());
}
```

- [ ] **Step 2: Run tests, expect FAIL**

- [ ] **Step 3: Add engine branch**

In `engine/l2.rs:218`, after ContextSentence branch:
```rust
ProofKind::ExpressionCompletion => {
    let typed_ids = /* parse typed_syllables */;
    if !crate::correction::exact_path_exists(self, self.keys(), &typed_ids)? {
        return Err(L2TokenError::Reading);
    }
    let syllables = /* parse normalized_syllables */;
    if !candidate.text.chars().zip(&syllables).all(|(character, syllable)| {
        self.lexicon().find(std::slice::from_ref(syllable), &character.to_string()).is_some()
    }) {
        return Err(L2TokenError::Reading);
    }
    Ok(syllables)
}
```

- [ ] **Step 4: Run tests, expect PASS**

- [ ] **Step 5: Commit**

---

### Task 4: Ranking last tier

**Files:**
- Modify: `core/crates/ai/src/l2_contract.rs:405-424` (rank_validated_candidates, proof_rank)
- Test: `core/crates/ai/tests/l2_provider_contract.rs`

**Interfaces:**
- Consumes: `ProofKind::ExpressionCompletion` from prior tasks.
- Produces: Sorting with ExpressionCompletion always last, regardless of confidence.

- [ ] **Step 1: Write failing test**

Add to `core/crates/ai/tests/l2_provider_contract.rs`:
```rust
#[test]
fn ranks_expression_completion_last_despite_high_confidence() {
    use format::ai_contract::{ValidatedL2Candidate, L2CandidateClaim, ProofKind, CandidateSource};
    use format::parse_proof::ParseProof;
    // Construct two ValidatedL2Candidates: one Exact with 50% confidence, one ExpressionCompletion with 95%.
    // Call rank_validated_candidates (or construct via rebuild path).
    // Assert Exact ranks before ExpressionCompletion.
    let exact = ValidatedL2Candidate::from_local_proof_with_confidence(
        /* claim with ProofKind::Exact */, &stamp, &proof, 5000
    ).unwrap();
    let completion = ValidatedL2Candidate::from_local_proof_with_confidence(
        /* claim with ProofKind::ExpressionCompletion */, &stamp, &proof, 9500
    ).unwrap();
    let mut candidates = vec![(completion, 0), (exact, 1)];
    rank_validated_candidates(&mut candidates);
    assert_eq!(candidates[0].0.proof_kind, ProofKind::Exact);
    assert_eq!(candidates[1].0.proof_kind, ProofKind::ExpressionCompletion);
}
```

- [ ] **Step 2: Run test, expect FAIL**

- [ ] **Step 3: Change proof_rank return type to i8**

In `l2_contract.rs:417`, change signature to `fn proof_rank(kind: ProofKind) -> i8` and add case: `ProofKind::ExpressionCompletion => -1,`

- [ ] **Step 4: Run test, expect PASS**

- [ ] **Step 5: Commit**

---

### Task 5: Wire codec with tag 5 and raised candidate-list caps

**Files:**
- Modify: `core/crates/ffi/src/ai_wire/l2_codec.rs:412-438` (write_candidate_list), `:550-591` (read_candidate_list), `:429-433` (write tag), `:568-572` (read tag)
- Test: inline in `l2_codec.rs` tests module (~:793)

**Interfaces:**
- Consumes: `ProofKind::ExpressionCompletion` from prior tasks.
- Produces: Wire tag `5` encode/decode, raised candidate-list caps to SENTENCE (all candidates), round-trip preservation.

- [ ] **Step 1: Write failing test**

Add to `l2_codec.rs` tests (~:793):
```rust
#[test]
fn expression_completion_round_trip() {
    let claim = L2CandidateClaim {
        text: "一行白鹭上青天".into(),
        typed_syllables: vec!["yi".into(), "hang".into(), "bai".into(), "lu".into()],
        normalized_syllables: vec!["yi".into(), "hang".into(), "bai".into(), "lu".into(),
                                    "shang".into(), "qing".into(), "tian".into()],
        continuation_syllables: vec!["shang".into(), "qing".into(), "tian".into()],
        key_span: ByteSpan { start: 0, end: 50 },
        proof_digest: [2; 32],
        proof_kind: ProofKind::ExpressionCompletion,
        source: CandidateSource::L2Candidate,
    };
    // construct validated, encode, decode, assert proof_kind and text preserved
}
```

- [ ] **Step 2: Run test, expect FAIL**

- [ ] **Step 3: Raise candidate-list caps**

In `write_candidate_list` (:412-438), change text cap from `L2_TEXT_BYTES` to `SENTENCE_TEXT_BYTES`, and typed/normalized/continuation cap from `L2_TEXT_SCALARS` to `SENTENCE_TEXT_SCALARS`. Same in `read_candidate_list` (:550-591).

- [ ] **Step 4: Add wire tag 5**

In `:429`, add case `ProofKind::ExpressionCompletion => 5,`. In `:568`, add case `5 => ProofKind::ExpressionCompletion,`.

- [ ] **Step 5: Run test, expect PASS**

- [ ] **Step 6: Commit**

---

### Task 6: L2.B promotion exclusion

**Files:**
- Modify: `core/crates/ffi/src/host/l2.rs:1028-1046` (promotion claim clearing)

**Interfaces:**
- Consumes: `ProofKind::ExpressionCompletion` from prior tasks.
- Produces: Decision claim cleared if target is an ExpressionCompletion, parallel to ContextSentence logic.

- [ ] **Step 1: Add ExpressionCompletion to promotion exclusion**

In `host/l2.rs:1034`, change condition to: `candidate.proof_kind == ProofKind::ContextSentence || candidate.proof_kind == ProofKind::ExpressionCompletion`

- [ ] **Step 2: Verify compilation**

Run: `/tmp/lingxi-cargo-dual-wrap.sh cargo build -p ffi`

- [ ] **Step 3: Commit**

---

### Task 7: Regenerate cbindgen header

**Files:**
- Modify: `core/crates/ffi/include/lingxi_track_a.h` (regenerated)

- [ ] **Step 1: Regenerate cbindgen header**

Run: `cbindgen --config core/crates/ffi/cbindgen.toml --crate ffi --output core/crates/ffi/include/lingxi_track_a.h`

- [ ] **Step 2: Verify no changes**

Run: `git diff --exit-code core/crates/ffi/include/`

- [ ] **Step 3: Run full test suite**

Run: `/tmp/lingxi-cargo-dual-wrap.sh cargo test --workspace`

- [ ] **Step 4: Run fmt and clippy**

Run: `/tmp/lingxi-cargo-dual-wrap.sh cargo fmt --all --check && /tmp/lingxi-cargo-dual-wrap.sh cargo clippy --all-targets --all-features -- -D warnings`

- [ ] **Step 5: Commit if header changed**

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-11-02-expression-completion-core.md`. This plan produces a Rust-only implementation of `ProofKind::ExpressionCompletion` with sentence-tier caps, strict engine validation, last-tier ranking, and promotion exclusion. Tests verify validation rules, ranking behavior, and wire round-trip. No Swift dependencies; independent of Plans 2 (Host) and 3 (Evaluation).

For this plan I recommend **Subagent-driven**, because the tasks are independent (format → engine → ai → ffi sequence allows parallel review), and each task's contract is testable in isolation before the next one starts. A shipped mistake in ranking or validation would require corpus re-runs. Which execution approach should we use?
