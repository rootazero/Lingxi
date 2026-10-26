# L3 Smart Correction Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Improve Lingxi's L3 correction recognition and timing while keeping automatic correction limited to verified Lingxi-produced text, local same-length edits, platform probe/readback, and user undo safety.

**Architecture:** Keep L3 as an independent correction request/result path. Tighten deterministic local evidence and trigger invalidation before changing model behavior, then add error-kind-aware ranking and regression fixtures. L3 never becomes an L2 candidate and never writes directly without the existing macOS host transaction.

**Tech Stack:** Swift, Foundation, macOS AppKit/IMK host capability and probe/readback code, Rust `ai`/`engine`/`ffi` correction state and ledger, XCTest, Cargo tests.

**Spec:** `docs/superpowers/specs/2026-10-26-ai-sentence-candidates-design.md`

## Global Constraints

- L3 may process only text proven to have been produced by Lingxi and recorded in the produced-span ledger.
- Automatic edits remain same-length, local, and limited to 1–2 Han-character replacements; insertions, deletions, multi-word rewrites, and arbitrary sentence rewriting are rejected or surfaced only as a non-automatic suggestion if an existing UI supports it.
- `l3_auto_consent`, `ai_master_enabled`, secure-input, app capability, probe/readback, UTF-16 range, document/cursor anchor, generation, and undo gates remain mandatory.
- Same text and same evidence after user undo must not be auto-corrected again without new input evidence or explicit new context.
- A failed, stale, cancelled, or timed-out correction leaves the original text untouched and never blocks L1.
- L3 request/result payloads must not be reused as L2 `sentence_candidate` payloads.

## Review Focus

- Semantically attractive but non-local rewrites must be rejected; test in `core/crates/ai/tests/keyboard_correction_contract.rs`.
- A duplicate-character deletion proposal must not be auto-applied under the same-length contract; test in `core/crates/ai/tests/correction.rs` and `apple/macos/Tests/CloudAITests/CloudCodecValidationTests.swift`.
- A correction for non-Lingxi text, moved cursor, changed document, or changed generation must be dropped; test in `core/crates/ffi/tests/l3_commit_ledger.rs` and `apple/macos/Tests/HostSupportTests/L3HostXPCProofTests.swift`.
- Probe/readback failure must preserve the original text and clear the pending transaction; test in `apple/macos/Tests/HostSupportTests/L3HostXPCFailureTests.swift`.
- Undo must suppress repeated correction until new evidence exists; test in `core/crates/ai/tests/correction_transaction.rs`.

---

### Task 1: Freeze current L3 behavior with failure fixtures

**Files:**
- Modify: `core/crates/ai/tests/keyboard_correction_contract.rs`
- Modify: `core/crates/ai/tests/correction.rs`
- Modify: `core/crates/ai/tests/correction_transaction.rs`
- Modify: `core/crates/ffi/tests/l3_commit_ledger.rs`
- Modify: `apple/macos/Tests/CloudAISafetyTests/L3PrivacySendTests.swift`
- Modify: `apple/macos/Tests/HostSupportTests/L3HostXPCProofTests.swift`
- Modify: `apple/macos/Tests/HostSupportTests/L3HostXPCFailureTests.swift`

**Interfaces:**
- Consumes: existing `ProducedSpan`, `L3TransactionState`, `KeyboardCorrectionProposal`, L3 provider contract, host proof, and commit ledger APIs.
- Produces: failing tests for the currently observed recognition/timing gaps without changing production behavior.

- [ ] **Step 1: Add recognition fixtures**

  Cover same-pinyin substitution, near-pinyin substitution, common wrong Han character, repeated-character deletion, an intentional user rewrite, and an unrelated semantic rewrite. Assert which categories are eligible for automatic correction.

- [ ] **Step 2: Add trigger/invalidation fixtures**

  Cover sentence boundary dispatch, continued typing, deletion, cursor movement, focus/document anchor changes, secure input, AI disabled, app capability failure, and stale correction generation.

- [ ] **Step 3: Add platform transaction fixtures**

  Cover probe failure, readback mismatch, UTF-16 range mismatch, host XPC failure, undo, and repeated same-text correction. Assert original text preservation in every failure case.

- [ ] **Step 4: Run focused tests and record failures**

  Run the affected Cargo tests from `core/crates/ai` and `core/crates/ffi`, and the affected Swift test targets from `apple/macos`. Expected: new tests fail only where the current implementation does not satisfy the approved L3 behavior.

- [ ] **Step 5: Commit the fixtures**

  ```bash
  git add core/crates/ai/tests/keyboard_correction_contract.rs core/crates/ai/tests/correction.rs core/crates/ai/tests/correction_transaction.rs core/crates/ffi/tests/l3_commit_ledger.rs apple/macos/Tests/CloudAISafetyTests/L3PrivacySendTests.swift apple/macos/Tests/HostSupportTests/L3HostXPCProofTests.swift apple/macos/Tests/HostSupportTests/L3HostXPCFailureTests.swift
  git commit -m "test(l3): freeze correction safety and timing cases"
  ```

### Task 2: Tighten local correction evidence and classification

**Files:**
- Modify: `core/crates/ai/src/keyboard_correction.rs`
- Modify: `core/crates/ai/src/l3_state.rs`
- Modify: `apple/macos/Sources/CloudAI/CloudResponseDecoder.swift`
- Modify: `apple/macos/Sources/AIHostBridge/AIProviderTypes.swift` only if the current correction payload lacks an explicit error category or evidence needed by Rust.
- Test: `core/crates/ai/tests/keyboard_correction_contract.rs`, `core/crates/ai/tests/correction.rs`, `apple/macos/Tests/CloudAITests/CloudCodecValidationTests.swift`.

**Interfaces:**
- Consumes: `ProducedSpan`, existing correction request/result types, `KeyboardCorrectionProposal`, local key/pinyin evidence, and current UTF-16/edit limits.
- Produces: a deterministic validation/classification function in the existing correction owner, with exact signature chosen to match current module conventions, that accepts only same-length local edits and returns a typed accepted/rejected result.

- [ ] **Step 1: Write assertions for local proof**

  Require non-empty original and corrected evidence, matching local key scope, valid syllable evidence, bounded confidence, edits within the original UTF-16 range, contiguous 1–2 Han-character replacement, and equal original/replacement length. Assert that semantic similarity alone is rejected.

- [ ] **Step 2: Implement the classification boundary**

  Add or complete explicit categories for same-pinyin, near-pinyin, common wrong character, and unsupported variable-length change. Use local reading/key evidence as the gate; model confidence may rank an already eligible proposal but cannot make an ineligible proposal eligible.

- [ ] **Step 3: Preserve fail-closed behavior**

  Ensure malformed or unsupported corrections are dropped individually where the existing decoder contract permits, while malformed envelopes remain rejected. Do not convert rejected L3 corrections into L2 candidates.

- [ ] **Step 4: Run focused tests**

  Run `cargo test` for the affected `core/crates/ai` tests and the affected Swift Cloud codec tests from their package directories. Expected: same-length local corrections pass; deletion, insertion, unrelated rewrite, and missing evidence fail.

- [ ] **Step 5: Commit the evidence fix**

  ```bash
  git add core/crates/ai/src/keyboard_correction.rs core/crates/ai/src/l3_state.rs apple/macos/Sources/CloudAI/CloudResponseDecoder.swift apple/macos/Sources/AIHostBridge/AIProviderTypes.swift core/crates/ai/tests/keyboard_correction_contract.rs core/crates/ai/tests/correction.rs apple/macos/Tests/CloudAITests/CloudCodecValidationTests.swift
  git commit -m "fix(l3): require local evidence for automatic correction"
  ```

### Task 3: Tighten asynchronous trigger and stale invalidation

**Files:**
- Modify: the existing L3 request coordinator/trigger source under `apple/macos/Sources/InputController` or `apple/macos/Sources/AIHostBridge` identified by Task 1.
- Modify: `core/crates/ffi/src/host` L3 delivery/ledger code only if the stale check is currently duplicated or missing at the Rust boundary.
- Test: `apple/macos/Tests/HostSupportTests/L3AutoConsentPolicyTests.swift`, `apple/macos/Tests/HostSupportTests/L3HostXPCProofTests.swift`, `core/crates/ffi/tests/l3_commit_ledger.rs`, `core/crates/ai/tests/correction_transaction.rs`.

**Interfaces:**
- Consumes: existing L3 correction generation, produced-span proof, document/cursor anchors, consent/gatekeeper checks, and host delivery APIs.
- Produces: asynchronous sentence-boundary triggering with a single current proof/generation; stale results are discarded before host mutation.

- [ ] **Step 1: Add trigger ordering tests**

  Assert that a sentence boundary schedules correction asynchronously, subsequent typing supersedes it, deletion/cursor movement invalidates it, and the request never blocks normal composition or candidate selection.

- [ ] **Step 2: Implement one invalidation owner**

  Keep the current correction generation and proof as the source of truth. On new input, cursor/focus/document change, secure-input transition, or consent/gate change, invalidate the pending request before any callback can reach the host. Avoid parallel in-memory correction loops.

- [ ] **Step 3: Recheck all gates at delivery time**

  Before invoking the host transaction, recheck `l3_auto_consent`, `ai_master_enabled`, secure-input state, app capability, produced-span proof, generation, document anchor, and UTF-16 range. A failed check returns without changing text.

- [ ] **Step 4: Run timing and stale tests**

  Run the focused Swift and Rust tests. Expected: stale callbacks are harmless, L1 remains responsive, and only the current proof can enter host probe/readback.

- [ ] **Step 5: Commit trigger behavior**

  ```bash
  git add <actual-L3-coordinator-and-host-files> apple/macos/Tests/HostSupportTests/L3AutoConsentPolicyTests.swift apple/macos/Tests/HostSupportTests/L3HostXPCProofTests.swift core/crates/ffi/tests/l3_commit_ledger.rs core/crates/ai/tests/correction_transaction.rs
  git commit -m "fix(l3): discard stale correction requests"
  ```

### Task 4: Preserve platform probe/readback and undo semantics

**Files:**
- Modify: `apple/macos/Sources/InputController/IMKAtomicTextClient.swift`
- Modify: existing L3 host capability/probe/readback implementation under `apple/macos/Sources/HostSupport` or the current source location.
- Modify: `core/crates/ffi/src/host` L3 commit/undo ledger only where required by tests.
- Test: `apple/macos/Tests/HostSupportTests/L3HostXPCFailureTests.swift`, `apple/macos/Tests/HostSupportTests/L3HostXPCTests.swift`, `core/crates/ffi/tests/l3_commit_ledger.rs`, `core/crates/ai/tests/correction_transaction.rs`.

**Interfaces:**
- Consumes: accepted same-length correction from Task 2 and current host transaction API `replaceOneAtomicSentence(range:expectedText:replacementText:...)` or its exact existing signature.
- Produces: an atomic correction transaction that commits only after probe/readback and exact UTF-16 verification, and records undo suppression for the same proof.

- [ ] **Step 1: Add transaction failure assertions**

  Assert probe failure, readback mismatch, changed expected text, invalid range, host XPC failure, and app capability failure all leave the original text unchanged and clear pending state.

- [ ] **Step 2: Implement or repair the transaction gate**

  Keep expected text, UTF-16 range, document anchor, proof digest, and correction generation bound to the transaction. Perform probe/readback before treating the correction as committed. Do not add retries that can reapply a stale edit.

- [ ] **Step 3: Add undo suppression assertions**

  After user undo, reject the same text/proof/generation correction. Permit a new correction only after new input evidence or an explicitly new context revision.

- [ ] **Step 4: Run host and ledger tests**

  Run the affected Swift HostSupport tests and Rust L3 ledger/transaction tests. Expected: successful corrections are atomic; every failure preserves text; undo suppresses only the matching repeated proposal.

- [ ] **Step 5: Commit platform safety behavior**

  ```bash
  git add apple/macos/Sources/InputController/IMKAtomicTextClient.swift apple/macos/Sources/HostSupport core/crates/ffi/src/host apple/macos/Tests/HostSupportTests/L3HostXPCFailureTests.swift apple/macos/Tests/HostSupportTests/L3HostXPCTests.swift core/crates/ffi/tests/l3_commit_ledger.rs core/crates/ai/tests/correction_transaction.rs
  git commit -m "fix(l3): preserve atomic correction and undo gates"
  ```

### Task 5: Run L3 integration and repository checks

**Files:**
- Modify: only focused implementation/test files required by failures.
- Test: all L3 tests changed by Tasks 1–4 plus the existing privacy and host integration suites.

**Interfaces:**
- Consumes: the complete L3 correction path.
- Produces: validation evidence that L3 improvements do not affect L1, L2, secure-input privacy, or user text ownership.

- [ ] **Step 1: Run focused Rust tests**

  Run affected tests from `core/crates/ai`, `core/crates/ffi`, `core/crates/engine`, and `core/crates/format` from package directories; do not run tests from repository root.

- [ ] **Step 2: Run focused Swift tests**

  Run the affected `CloudAISafetyTests`, `HostSupportTests`, and related app test targets from `apple/macos` using the repository's existing Swift command.

- [ ] **Step 3: Run the real host scenario**

  Use the repository's required live/installed macOS input-method verification for correction trigger, probe/readback, undo, and fallback behavior. Do not claim accuracy or latency baselines without actual measurements.

- [ ] **Step 4: Run final checks**

  Run `git diff --check`, the affected build/install verification, and the canonical root `bun run check` when applicable. Confirm no Keychain or prohibited credential-storage code was introduced.

- [ ] **Step 5: Commit only after all checks pass**

  ```bash
  git status --short
  git diff --check
  git commit -m "test(l3): verify smart correction safety"
  ```
