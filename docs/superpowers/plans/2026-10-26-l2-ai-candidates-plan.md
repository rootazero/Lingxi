# L2 AI Candidates and Context Sentence Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make a locally proven AI result such as `她发的信息` survive the complete L2 delivery path as a selectable candidate, then add one tightly verified context sentence candidate when the current input and Lingxi-owned context support it.

**Architecture:** Preserve the existing L2 candidate path and repair the real drop point first. Add explicit sentence-candidate metadata at the provider/Rust boundary only after exact and correction candidates are validated, then reuse the existing L2 overlay, generation, slot, and user-selection path. Context is an input to validation, never an authority supplied by the model.

**Tech Stack:** Swift, Foundation JSON codec, macOS AIHostBridge, Rust `format`/`ai`/`ffi`/`engine`, existing CloudLanguageModelProvider and URLProtocol fixtures, XCTest, Cargo tests.

**Spec:** `docs/superpowers/specs/2026-10-26-ai-sentence-candidates-design.md`

## Global Constraints

- L1 remains complete and immediately usable when AI is disabled, offline, cancelled, stale, or rejected.
- The current input must be represented by a continuous candidate prefix; the model may add a bounded completion after it, but may not delete, reorder, or rewrite the input evidence.
- All selectable candidates require local reading proof and the full request stamp; model confidence never replaces proof.
- Context may come only from receipt-verified Lingxi-produced text and must be bound to the current context revision and digest.
- Reuse the existing first-row L2 slots and unified AI `*` marker; do not add an independent association UI or automatic commit path.
- First release publishes at most one `sentence_candidate`; total L2 output remains bounded by `l2_replacement_slots` and existing wire budgets.
- Invalid records are dropped individually where the existing contract permits; malformed envelopes and identity/proof failures fail closed.

## Review Focus

- A valid later provider word must survive an invalid earlier word; test in `apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift` and `core/crates/ai/tests/l2_provider_contract.rs`.
- A full-input exact candidate must be placed in `replacement_candidates`, never only in `associations`; test in `core/crates/ai/tests/l2_provider_contract.rs` and `core/crates/ffi/tests/cloud_l2_end_to_end.rs`.
- A context sentence must be rejected without verified context, with a stale context digest, or when the current input is not a continuous prefix; test in `core/crates/ai/tests/l2_provider_contract.rs`.
- Selecting a sentence candidate must submit only its candidate text and must not duplicate already committed context; test in `apple/macos/Tests/AIHostBridgeTests/SelectCandidateBridgeTests.swift` and `core/crates/ffi/tests/cloud_l2_end_to_end.rs`.
- L1 order, duplicate filtering, stale responses, and AI-off behavior must remain unchanged; test in `apple/macos/Tests/TrackBTests/LiveCloudCandidateTests.swift` and `core/crates/ai/tests/l2_overlay.rs`.

---

### Task 1: Reproduce and locate the dropped exact candidate

**Files:**
- Modify: `apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift`
- Modify: `apple/macos/Tests/TrackBTests/LiveCloudCandidateTests.swift`
- Modify: `core/crates/ai/tests/l2_provider_contract.rs`
- Modify: `core/crates/ffi/tests/cloud_l2_end_to_end.rs`
- Inspect and modify only the actual failing boundary among `apple/macos/Sources/CloudAI/CloudCodec.swift`, `apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift`, `core/crates/ai/src/l2_contract.rs`, `core/crates/ffi/src/ai_wire/l2_codec.rs`, `core/crates/ffi/src/host/l2.rs`, and `core/crates/engine/src/engine/l2.rs`.

**Interfaces:**
- Consumes: `AIL2ProviderRawWord`, `L2ProviderResponse::validate_locally`, `L2Result::revalidate_locally`, and the existing `CloudLanguageModelProvider` fixture path.
- Produces: a failing end-to-end test that names the boundary and proves `她发的信息` is absent before the fix; no new product API is introduced in this task.

- [ ] **Step 1: Add the regression fixture**

  Build the exact scenario with committed context `昨晚她把`, current raw/normalized keys `tafadexinxi`, and provider word text `她发的信息` with canonical syllables `ta fa de xin xi`, then assert the response reaches the local validation result and the candidate panel fixture.

- [ ] **Step 2: Add boundary assertions**

  Assert, at the nearest available boundary, whether the word is decoded as a word, rejected by local proof, moved to `associations`, filtered by first-row deduplication, truncated before slot selection, or omitted by overlay publication. The test must distinguish a provider/codec failure from a Rust proof/publication failure.

- [ ] **Step 3: Run only the focused tests and record the failure**

  Run from package directories: `swift test --filter CloudEnvelopeTests` and the affected Cargo package test, plus the focused `cloud_l2_end_to_end` test. Expected: the new reproduction fails at the currently broken boundary.

- [ ] **Step 4: Commit the reproduction**

  ```bash
  git add apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift apple/macos/Tests/TrackBTests/LiveCloudCandidateTests.swift core/crates/ai/tests/l2_provider_contract.rs core/crates/ffi/tests/cloud_l2_end_to_end.rs
  git commit -m "test(l2): reproduce dropped exact AI candidate"
  ```

### Task 2: Repair exact/correction candidate validation and publication

**Files:**
- Modify: the boundary identified by Task 1, most likely `apple/macos/Sources/CloudAI/CloudCodec.swift`, `apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift`, `core/crates/ai/src/l2_contract.rs`, or `core/crates/ffi/src/host/l2.rs`.
- Modify: `core/crates/format/src/ai_contract.rs` only if the existing claim cannot represent the already-supported exact/correction result without weakening proof rules.
- Test: `apple/macos/Tests/AIProviderTests/CloudEnvelopeTests.swift`, `core/crates/ai/tests/l2_provider_contract.rs`, `core/crates/ffi/tests/cloud_l2_end_to_end.rs`.

**Interfaces:**
- Consumes: Task 1's failing fixture and the existing `RawL2Candidate`, `L2CandidateClaim`, `ValidatedL2Candidate`, `L2ProviderResponse::validate_locally`, and `L2Result::revalidate_locally` contracts.
- Produces: a valid exact or correction result in `L2Result.replacement_candidates`, preserving `L2Result::validate_against` and Engine re-proof behavior.

- [ ] **Step 1: Write the contract tests first**

  Add assertions that all provider words are independently considered, invalid earlier words do not block valid later words, an exact candidate is not classified as an association, first-row duplicate filtering happens only after proof and sorting, and the final result remains within `L2_MAX_CANDIDATES`.

- [ ] **Step 2: Implement the smallest boundary repair**

  Keep `L2ProviderResponse::validate_locally` as the single local proof boundary. Ensure valid words create `L2CandidateClaim` with `ProofKind::Exact` for `她发的信息`; preserve `typed_syllables`, `normalized_syllables`, `key_span`, `proof_digest`, `CandidateSource::L2Candidate`, and model confidence. Do not make `associations` selectable or bypass Engine proof.

- [ ] **Step 3: Verify the complete delivery path**

  Run the Swift codec/wire tests and the Rust `ai`, `ffi`, and Engine L2 tests from their package directories. Expected: `她发的信息` appears in the L2 replacement list after L1 first-row filtering, with the existing AI `*` display and selection behavior.

- [ ] **Step 4: Commit the exact-candidate fix**

  ```bash
  git add <actual-files-from-task-1-and-this-task>
  git commit -m "fix(l2): publish locally proven exact candidates"
  ```

### Task 3: Add an explicit sentence-candidate contract

**Files:**
- Modify: `apple/macos/Sources/AIHostBridge/AIProviderTypes.swift`
- Modify: `apple/macos/Sources/CloudAI/CloudCodec.swift`
- Modify: `core/crates/format/src/ai_contract.rs`
- Modify: `core/crates/ai/src/l2_contract.rs`
- Modify: `core/crates/ffi/src/ai_wire/l2_codec.rs`
- Test: `apple/macos/Tests/AIHostBridgeTests/CloudL2WireCodecTests.swift`, `apple/macos/Tests/CloudAITests/CloudCodecTests.swift`, `core/crates/format/tests/ai_contract.rs`, `core/crates/ffi/tests/cloud_l2_wire.rs`.

**Interfaces:**
- Consumes: the existing `AIL2ProviderRawWord` and Rust `L2CandidateClaim` shape, current request stamp/context digest, and Task 2's exact candidate path.
- Produces: a typed provider/result representation for `sentence_candidate` carrying `typed_syllables`, `normalized_syllables`, `source_span`, `completion_span`, `context_anchor`, and `terminal`; the Rust side adds `L2ProviderResponse::validate_locally_with_sentence_candidate(&self, request: &L2RequestStamp, current: &L2RequestStamp, context: Option<&ContextRecord>, first_row: &[String], sentence_candidate: Option<L2SentenceCandidateClaim>, prove_reading: impl FnMut(&L2CandidateClaim, &L2RegistrationStamp) -> Option<format::parse_proof::ParseProof>) -> Result<LocallyValidatedL2Result, TrackBCError>` (or changes the existing method to accept the same typed claim) and returns the same `LocallyValidatedL2Result` wrapper.

- [ ] **Step 1: Define the failing wire tests**

  Verify round-trip encoding/decoding for a bounded sentence candidate, reject unknown/missing sentence fields, reject spans outside the candidate text or current input, reject oversized completion text, and preserve legacy V1 exact/correction payloads.

- [ ] **Step 2: Add the typed Swift raw model and codec fields**

  Extend the existing raw word kind without silently downgrading it to `.exact`. Encode/decode the new structured fields with explicit byte/count limits. Keep provider data untrusted; do not encode local proof, selectable identity, or authority from Swift.

- [ ] **Step 3: Add the Rust claim and structural validation**

  Add an explicit sentence kind or equivalent typed claim in `core/crates/format/src/ai_contract.rs` and validate the continuous source span, bounded completion span, current-input syllable coverage, all-Han text, UTF-8/UTF-16 and wire budgets, context binding fields, and terminal marker. Keep ordinary `ProofKind::BoundedContinuation` limits unchanged unless the new sentence type has its own explicit limits.

- [ ] **Step 4: Run codec and contract tests**

  Run the focused Swift and Cargo tests. Expected: old payloads remain compatible, malformed sentence payloads fail closed, and valid sentence payloads reach the Rust validation boundary but are not yet published without Task 4's context proof.

- [ ] **Step 5: Commit the protocol contract**

  ```bash
  git add apple/macos/Sources/AIHostBridge/AIProviderTypes.swift apple/macos/Sources/CloudAI/CloudCodec.swift core/crates/format/src/ai_contract.rs core/crates/ai/src/l2_contract.rs core/crates/ffi/src/ai_wire/l2_codec.rs apple/macos/Tests/AIHostBridgeTests/CloudL2WireCodecTests.swift apple/macos/Tests/CloudAITests/CloudCodecTests.swift core/crates/format/tests/ai_contract.rs core/crates/ffi/tests/cloud_l2_wire.rs
  git commit -m "feat(l2): add bounded sentence candidate contract"
  ```

### Task 4: Validate context-backed sentence candidates locally

**Files:**
- Modify: `core/crates/ai/src/l2_contract.rs`
- Modify: `core/crates/ai/src/l2_promotion.rs` or the existing context decision owner only if required by the current seam.
- Modify: `apple/macos/Sources/InputController/PredictionCoordinator+Cloud.swift` only to select the already verified context-enabled request mode.
- Test: `core/crates/ai/tests/l2_provider_contract.rs`, `core/crates/ai/tests/cloud_l2_scheduler.rs`, `core/crates/ai/tests/l2_overlay.rs`, `apple/macos/Tests/TrackBTests/CloudIntegrationTests.swift`.

**Interfaces:**
- Consumes: `ContextRecord`, `L2RequestStamp`, context revision/digest, Task 3 sentence claims, and receipt-verified `UserHistoryContext`.
- Produces: a locally validated sentence candidate only when context is enabled, current input is covered continuously, the candidate is terminal/semantically closed under local rules, and its anchor matches the current request.

- [ ] **Step 1: Add negative tests**

  Cover no context, disabled-without-context mode, context digest mismatch, stale generation/composition/context revision, non-continuous source span, open-ended text, prompt-injection/quoted explanation text, and candidate text that duplicates committed context.

- [ ] **Step 2: Add the positive quality fixtures**

  Freeze at least 30 deterministic cases covering context接续、当前拼音覆盖、完整表达、相似但错误表达、无上下文、敏感输入、继续输入失效和 duplicate committed context. With context `昨晚她把` and current input `tafadexinxi`, accept `她发的信息` as an exact candidate in the first phase and accept a sentence candidate only when its current-input prefix and bounded completion satisfy the new contract. Assert that no committed context is included twice in the selectable text.

- [ ] **Step 3: Implement deterministic sentence validation and ranking**

  Re-prove candidate text through the Engine reading callback, verify spans and current-input coverage locally, require context anchor equality, reject non-terminal/open expressions, then rank sentence candidates after proof and before the existing `l2_replacement_slots` limit. Publish at most one sentence candidate in the first release and never let it remove an L1 candidate.

- [ ] **Step 4: Verify stale and fallback behavior**

  Run the focused scheduler, overlay, integration, and Swift candidate tests. Expected: stale/continued input produces no side effect, AI-off/timeout leaves L1 intact, and a valid sentence is selectable through the existing candidate path with the existing AI `*` marker.

- [ ] **Step 5: Commit the context candidate implementation**

  ```bash
  git add core/crates/ai/src/l2_contract.rs core/crates/ai/src/l2_promotion.rs apple/macos/Sources/InputController/PredictionCoordinator+Cloud.swift core/crates/ai/tests/l2_provider_contract.rs core/crates/ai/tests/cloud_l2_scheduler.rs core/crates/ai/tests/l2_overlay.rs apple/macos/Tests/TrackBTests/CloudIntegrationTests.swift
  git commit -m "feat(l2): validate context sentence candidates"
  ```

### Task 5: Verify L2 integration and repository checks

**Files:**
- Modify: only tests or focused implementation files required by failures.
- Test: all L2 files changed by Tasks 1–4.

**Interfaces:**
- Consumes: the complete L2 implementation and the approved design's acceptance cases.
- Produces: evidence that exact/correction candidates, bounded sentence candidates, privacy gates, stale handling, L1 fallback, and selection behavior work together.

- [ ] **Step 1: Run focused Swift tests**

  Run the affected `CloudAITests`, `AIProviderTests`, `AIHostBridgeTests`, and `TrackBTests` from `apple/macos` using the repository's existing Swift test command.

- [ ] **Step 2: Run focused Rust tests**

  Run affected tests from `core/crates/format`, `core/crates/ai`, `core/crates/ffi`, and `core/crates/engine`; do not run tests from repository root.

- [ ] **Step 3: Run the repository checks required by the change**

  Run `git diff --check`, the affected build/install verification, and the canonical root `bun run check` when the repository's normal validation permits it. If a public Protocol/Server HttpApi is unchanged, do not run unrelated client generation.

- [ ] **Step 4: Commit only after all checks pass**

  ```bash
  git status --short
  git diff --check
  git commit -m "test(l2): verify AI candidate and sentence delivery"
  ```
