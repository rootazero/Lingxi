# Expression Completion Host (Swift) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add ExpressionCompletion proof kind wire mapping, prompt v3.3 with dedicated paragraph, raise AIOverlay caps to SENTENCE, and extend InputController/LocalAI routing. Depends on Plan 1 (Core Rust) for FFI header and wire tag 5.

**Architecture:** CloudCodec prompt v3.3 adds one independent expression_completion paragraph with boundary rules and examples. AIL2ProofKind enum gains `.expressionCompletion` case with wire value 5. Raw response WordType and AIProviderRawResult.WordType enums gain `.expressionCompletion`. AIWireResultEncoder overlay decode raises candidate caps to SENTENCE, validates ExpressionCompletion with sentence limits. InputController maps ExpressionCompletion → `.association` L2SupplementType. LocalAI inherits CloudCodec v3.3 prompt.

**Tech Stack:** Swift 6 in `apple/macos`, existing CloudAI/AIHostBridge/InputController modules; no new dependencies. Tests via `swift test --filter X` from `apple/macos`. Requires libffi.a from Plan 1's Rust build.

**Spec:** `docs/superpowers/specs/2026-11-02-expression-completion-design.md` (approved 2026-11-02, main e0c7a59).

## Verified Corrections (authoritative; supersede task text where they conflict)

- CloudCodec decode (`apple/macos/Sources/CloudAI/CloudCodec.swift:369-468`):
  - Provider words are `{text, pinyin(space-separated), type, confidence}`. There are no typed/normalized/continuation keys. The guard at `:372-375` (`text.utf8.count <= 64, unicodeScalars <= 16, pinyin.utf8.count <= 271`) THROWS `encodingFailed` for the whole response.
  - Make that guard type-aware. `expression_completion` allows ≤256 bytes, ≤64 scalars, and pinyin ≤ 64*6+63 bytes. Every other type keeps the current limits and behavior.
  - Add a type-switch case `.expressionCompletion`:
    - no `timing_eligible` guard;
    - provided syllables must start with all expected (unselected) syllables, and expected count ≥ 4;
    - continuation ≥ 1, with no other upper bound beyond the caps;
    - text scalar count == syllable count.
  - In the typed_syllables derivation (`:470-484`), add `.expressionCompletion` to the prefix branch.
- Enums:
  - `RawResponse.swift:27-32` and `AIProviderRawResult.swift:6-12` get `case expressionCompletion = "expression_completion"`.
  - `AIL2ProofKind` (`AIRequest.swift:82-101`) is `UInt32` raw-valued. Add `case expressionCompletion = 5` and `case 5` in `init(wireValue:)`.
  - `proofKindWire` (`AIWireResultEncoder.swift:631-639`) adds `return 5`.
- AIWireResultEncoder:
  - In the raw→candidate map (`:296-337`), map `.expressionCompletion` → `.expressionCompletion` with continuation = normalized.dropFirst(typed.count).
  - In `validateCandidate` (`:484-563`), make the text-bytes and totalSyllables caps kind-aware: completion uses `sentenceTextBytes`/`sentenceTextScalars`, others are unchanged.
  - Add completion to the allow-list (`:499`), and give it its own switch arm: typed ≥ 4, continuation ≥ 1, typed+continuation == total, prefix equality.
  - Extend the guard at `:550`.
- `AIOverlay.swift:65-71` reader caps (`string(cap:64)`, lists `cap: 16`) must match the Rust overlay writer after Plan 1: raise to 256 / 64. Add the tag-5 case from the shared golden fixture to the Swift golden test.
- InputController `:3031`: `case .boundedContinuation, .contextSentence, .expressionCompletion: .association`.
- Prompt v3.3 (spec says category-level guidance only):
  - The prompt must NOT contain any concrete expression answers. Drop the 千里之行/床前明月/船到桥头 examples from Task 1; use only a schematic shape like `{"text":"<complete expression>","pinyin":"<complete reading>","type":"expression_completion","confidence":0.0}`.
  - The paragraph covers:
    - trigger: unselected input ≥ 4 syllables;
    - when the full input is itself an idiom, return it as exact AND optionally the longer fixed expression;
    - boundaries: a poem completes to the end of the current line, a saying or proverb completes the whole expression, no punctuation, Han only;
    - only well-known fixed expressions; never complete ordinary sentence prefixes; never invent;
    - exempt from `timing_eligible`;
    - may exceed the 16-character word limit (up to 64).
  - Amend the existing sentences "Neither mode may predict untyped following text" and "at most 16 Han characters" so they name expression completion as the only exception.
  - Keep all other v3.2 text unchanged.
- Check `apple/macos/Sources/AIProvider/AIProviderPrompt.swift` (listed in manifest `prompt_sources`), and update it only if it carries the L2 word prompt. `LocalAILanguageModelProvider` reuses `CloudL2Codec.encodeL2`.
- Tests:
  - `CloudCodecTests.swift` is Swift Testing (`@Test`/`#expect`); the AIHostBridge tests are XCTest. Use existing fixtures/helpers in those files.
  - Add decode tests: completion accepted with timing_eligible=false; 3-syllable input rejected; long (>16-character) completion accepted; existing exact/bounded caps unchanged.
  - Run from `apple/macos`: `swift test --filter 'CloudCodecTests|CloudL2WireCodecTests|AIOverlayTests|AITypedDeliveryTests|CloudEnvelopeTests|AIL2DecisionWireTests'`.

## Post-Plan-1 Corrections (authoritative, added after Plan 1 review)

- Shared golden fixture `core/crates/ffi/tests/fixtures/l2_overlay_decisions.golden.hex` now has 4 lines; line 4 (nested decision offset 497) is ExpressionCompletion 床前明月光, typed `chuang qian ming yue`, continuation `guang`, decision SUPPLEMENT. In `apple/macos/Tests/AIHostBridgeTests/AIOverlayTests.swift`: change `XCTAssertEqual(lines.count, 3)` (:358) to 4 and decode/assert the 4th line (`decisionFixture(3)`) as `.expressionCompletion`; change the unknown-tag list in `testOverlayRejectsUnknownProofKindsAndNonzeroIdentityPlaceholders` (:282) from `[5, .max]` to `[6, .max]`. Add `AIOverlayTests` to the focused test filter.
- Rust `L2ProviderWord::local_claim` only builds `ProofKind::Exact`. Completions must reach Rust as overlay/wire candidates carrying proof tag 5 (the AIWireResultEncoder → AIOverlay path), never as plain provider words through a Rust-side word path. Verify which path cloud and local providers actually use and route completions through the tagged-candidate path.
- Rust caps: `l2_codec.rs` candidate-list reader/writer and `contract/l2_local.rs` now accept SENTENCE caps (256 bytes / 64 syllables) for all kinds; per-kind `validate()` still enforces 16/64 for non-completion kinds. Swift reader caps must be at least as large as the Rust writer's.
- Rust ordering is final: existing kinds unchanged, ContextSentence before completion, completion last. Swift must not re-sort candidates.

## Global Constraints

- Work in `.worktrees/expression-completion` on branch `expression-completion` from `main` HEAD (same worktree as Plan 1). No other worktree mutation, no install/push/merge.
- Depends on Plan 1: requires `core/crates/ffi/include/lingxi_track_a.h` with ProofKind tag 5 and raised codec caps. Run Plan 1 first or build Rust core manually before starting Swift work.
- Prompt v3.3: Add ONE independent `expression_completion` paragraph after the existing `bounded_continuation` paragraph. Do NOT modify existing paragraphs or examples. Keep the paragraph focused: boundary rules (句尾/逗号 for poems, whole expression for sayings), Han-only, 4+ typed syllables, 1+ continuation, no punctuation in output. Include 2-3 representative examples per category (poem lines, proverbs).
- Wire value 5 for ExpressionCompletion across all enums.
- AIOverlay caps: raise candidate text from 64→256 bytes, typed/normalized/continuation from 16→64 scalars (sentence tier). Validation enforces per-kind limits via switch.
- InputController: map ExpressionCompletion → `.association` L2SupplementType (same as ContextSentence), preserve existing bounded/correction/exact routing.
- All changes compile with `swift build` from `apple/macos`, pass `swift test --filter CloudCodecTests --filter AIWireResultEncoderTests --filter InputControllerTests` (focused subset for this plan). Full suite run deferred to integrated validation.
- Set `LINGXI_FFI_ARCHIVE` to Plan 1's `core/target/release/libffi.a` if not using default search path.

## Review Focus

1. **Prompt v3.3 correctness**: Expression_completion paragraph is independent (not nested under bounded_continuation), clearly states boundary rules (poems complete only to line end, sayings complete whole expression), includes representative examples, does NOT promise abilities beyond fixed-expression completion. Test: CloudCodecTests substring assertions for v3.3 markers.
2. **Wire tag 5 round-trip**: AIL2ProofKind(wireValue: 5) → .expressionCompletion, and .expressionCompletion.wireValue → 5. Both directions preserve all fields. Test: new AIWireResultEncoderTests case with tag 5.
3. **Overlay caps and validation**: AIOverlay decode uses SENTENCE caps (256/64/64) uniformly, then per-kind validation enforces ExpressionCompletion ≥4 typed, ≥1 continuation, character count = syllable count. Test: decode a 16-character ExpressionCompletion candidate and verify it passes; decode a 3-typed candidate and verify it fails.
4. **InputController routing**: ExpressionCompletion maps to `.association` L2SupplementType, displays in candidate panel with克制 AI marker (via existing association UI path), never promoted by L2.B. Test would require UI-level integration; unit-test the proof_kind → L2SupplementType mapping.
5. **LocalAI inherits v3.3**: LocalAILanguageModelProvider reuses CloudL2Codec.encodeL2, so prompt v3.3 flows through automatically. Verify LocalAI test coverage includes expression_completion typing scenario.

---

## File & Module Ownership

| File/Module | Responsibility | Tasks |
|---|---|---|
| `apple/macos/Sources/CloudAI/CloudCodec.swift` | Prompt v3.3, type decode | 1 |
| `apple/macos/Sources/CloudAI/RawResponse.swift` | WordType enum | 1 |
| `apple/macos/Sources/AIHostBridge/AIRequest.swift` | AIL2ProofKind enum, wire mapping | 2 |
| `apple/macos/Sources/AIHostBridge/AIProviderRawResult.swift` | WordType enum | 2 |
| `apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift` | Overlay decode caps, validation | 3 |
| `apple/macos/Sources/InputController/InputController.swift` | ProofKind → L2SupplementType | 4 |
| `apple/macos/Sources/AIHostBridge/LocalAILanguageModelProvider.swift` | Inherits v3.3 (no change needed) | — |
| `apple/macos/Tests/CloudAITests/CloudCodecTests.swift` | Prompt v3.3 assertions | 1 |
| `apple/macos/Tests/AIHostBridgeTests/AIWireResultEncoderTests.swift` | Wire tag 5 round-trip | 3 |

---

### Task 1: Add ExpressionCompletion to prompt v3.3 and raw response enums

**Files:**
- Modify: `apple/macos/Sources/CloudAI/CloudCodec.swift:259-300` (prompt), `:378-481` (type decode)
- Modify: `apple/macos/Sources/CloudAI/RawResponse.swift:30` (WordType enum)
- Test: `apple/macos/Tests/CloudAITests/CloudCodecTests.swift`

**Interfaces:**
- Produces: Prompt v3.3 with expression_completion paragraph, WordType.expressionCompletion case, type string "expression_completion" decode.

- [ ] **Step 1: Write failing test**

Add to `CloudCodecTests.swift:145-161`:
```swift
func testPromptContainsExpressionCompletionParagraph() throws {
    let request = AIL2Request(/* minimal valid request */)
    let data = try CloudL2Codec.encodeL2(request, configuration: .test)
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let system = (json["system"] as! [[String: Any]]).first!["text"] as! String
    #expect(system.contains("expression_completion"))
    #expect(system.contains("千里之行") || system.contains("床前明月光"))
}
```

- [ ] **Step 2: Run test, expect FAIL**

Run: `swift test --filter CloudCodecTests/testPromptContainsExpressionCompletionParagraph`

- [ ] **Step 3: Add expression_completion paragraph to prompt**

In `CloudCodec.swift:259-300`, after the `bounded_continuation` paragraph (around :295), add:

```swift
"""

**expression_completion**: Complete typed pinyin (≥ 4 syllables) to a well-known fixed expression (idiom, proverb, poem line, common saying). Examples:
- Typed `qian li zhi xing` (千里之行) → complete to `qian li zhi xing shi yu zu xia` (千里之行始于足下, proverb completes whole expression)
- Typed `chuang qian ming yue` (床前明月) → complete to `chuang qian ming yue guang` (床前明月光, poem line completes only to line end, not next line)
- Typed `chuan dao qiao tou` (船到桥头) → complete to `chuan dao qiao tou zi ran zhi` (船到桥头自然直, saying completes whole expression)

Boundary rules: Poem lines complete only to the end of the current line (comma or period), not to next line. Proverbs and sayings complete to the end of the whole expression. Output is Han characters only, no punctuation. Minimum 4 typed syllables, minimum 1 continuation syllable. Every character must match a valid single-character reading in the local lexicon.

Response: `{ "type": "expression_completion", "text": "<Han_characters>", "typed": ["<syllable>", ...], "normalized": ["<syllable>", ...], "continuation": ["<syllable>", ...], "confidence": 0.0–1.0 }`
"""
```

Update prompt version at `:269` from `"v3.2 (Exact + Correction + Bounded Continuation)"` to `"v3.3 (Exact + Correction + Bounded Continuation + Expression Completion)"`.

- [ ] **Step 4: Add WordType.expressionCompletion case**

In `RawResponse.swift:30`, add case after `association`:
```swift
case expressionCompletion
```

- [ ] **Step 5: Add type decode branch**

In `CloudCodec.swift:378-481`, after the `association` branch, add:
```swift
case "expression_completion":
    let typed = try container.decode([String].self, forKey: .typed)
    let normalized = try container.decode([String].self, forKey: .normalized)
    let continuation = try container.decode([String].self, forKey: .continuation)
    guard text.utf8.count <= 256, typed.count <= 64, normalized.count <= 64, continuation.count <= 64 else {
        throw DecodingError.dataCorruptedError(forKey: .type, in: container,
            debugDescription: "expression_completion text or syllable arrays exceed sentence caps")
    }
    word = .expressionCompletion(
        text: text,
        typed: typed,
        normalized: normalized,
        continuation: continuation,
        confidence: confidence
    )
```

- [ ] **Step 6: Run test, expect PASS**

- [ ] **Step 7: Commit**

```bash
git add apple/macos/Sources/CloudAI/CloudCodec.swift apple/macos/Sources/CloudAI/RawResponse.swift apple/macos/Tests/CloudAITests/CloudCodecTests.swift
git commit -m "feat(cloud): add prompt v3.3 with expression_completion paragraph"
```

---

### Task 2: Add AIL2ProofKind.expressionCompletion with wire value 5

**Files:**
- Modify: `apple/macos/Sources/AIHostBridge/AIRequest.swift:82-101` (enum + init)
- Modify: `apple/macos/Sources/AIHostBridge/AIProviderRawResult.swift:6-12` (WordType enum)

**Interfaces:**
- Consumes: Wire tag 5 from Plan 1.
- Produces: `.expressionCompletion` case with `wireValue` 5, round-trip init.

- [ ] **Step 1: Add enum case**

In `AIRequest.swift:82-101`, add after `.contextSentence`:
```swift
case expressionCompletion
```

- [ ] **Step 2: Add wire mapping**

In the same file's `init(wireValue:)`, add case:
```swift
case 5: self = .expressionCompletion
```

Add computed property `wireValue`:
```swift
var wireValue: UInt32 {
    switch self {
    case .exact: return 0
    case .deterministicNormalized: return 1
    case .correction: return 2
    case .boundedContinuation: return 3
    case .contextSentence: return 4
    case .expressionCompletion: return 5
    }
}
```

- [ ] **Step 3: Add AIProviderRawResult.WordType case**

In `AIProviderRawResult.swift:6-12`, add after `association`:
```swift
case expressionCompletion
```

- [ ] **Step 4: Verify compilation**

Run: `swift build` from `apple/macos`

- [ ] **Step 5: Commit**

```bash
git add apple/macos/Sources/AIHostBridge/AIRequest.swift apple/macos/Sources/AIHostBridge/AIProviderRawResult.swift
git commit -m "feat(bridge): add AIL2ProofKind.expressionCompletion with wire value 5"
```

---

### Task 3: Raise AIOverlay caps and validate ExpressionCompletion

**Files:**
- Modify: `apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift:36-54` (caps), `:296-337` (word switch), `:490-563` (validateCandidate)
- Test: `apple/macos/Tests/AIHostBridgeTests/AIWireResultEncoderTests.swift`

**Interfaces:**
- Consumes: AIL2ProofKind.expressionCompletion from Task 2, raised Rust codec caps from Plan 1.
- Produces: Overlay decode with SENTENCE caps, per-kind validation enforcing ExpressionCompletion ≥4 typed.

- [ ] **Step 1: Write failing test**

Add to `AIWireResultEncoderTests.swift`:
```swift
func testDecodeExpressionCompletionWithSentenceCaps() throws {
    // Construct wire data with tag 5, 16-character text, 8 typed + 8 continuation syllables
    let encoded = /* wire bytes with ProofKind=5 */
    let decoded = try AIWireResultEncoder.decode(encoded, request: request)
    let candidate = decoded.replacementCandidates.first!
    XCTAssertEqual(candidate.proofKind, .expressionCompletion)
    XCTAssertEqual(candidate.text.count, 16)
}

func testRejectExpressionCompletionWithShortTyped() throws {
    // Construct wire data with tag 5, only 3 typed syllables
    let encoded = /* wire bytes with ProofKind=5, typed.count=3 */
    XCTAssertThrowsError(try AIWireResultEncoder.decode(encoded, request: request))
}
```

- [ ] **Step 2: Run tests, expect FAIL**

- [ ] **Step 3: Raise overlay caps**

In `AIWireResultEncoder.swift:36-54`, change:
```swift
private let textBytes = 256 // was 64
private let textScalars = 64 // was 16
```

Keep `sentenceTextBytes/Scalars/MaxSyllables` unchanged (already 256/64/64).

- [ ] **Step 4: Update validateCandidate switch**

In `:523`, add branch after `.contextSentence`:
```swift
case .expressionCompletion:
    guard typedCount >= 4, continuationCount >= 1,
          typedCount + continuationCount == normalizedCount,
          textScalars == normalizedCount
    else {
        throw EncoderError.proof
    }
```

- [ ] **Step 5: Add raw word decode case**

In `:296-337`, add after `association` case:
```swift
case .expressionCompletion(let text, let typed, let normalized, let continuation, let confidence):
    guard text.utf8.count <= sentenceTextBytes,
          text.unicodeScalars.count <= sentenceTextScalars,
          typed.count <= sentenceTextScalars,
          normalized.count <= sentenceTextScalars,
          continuation.count <= sentenceTextScalars
    else {
        continue // Skip oversized candidate
    }
    let word = AIProviderRawResult.Word(
        text: text,
        typed: typed,
        normalized: normalized,
        continuation: continuation,
        confidence: UInt16(confidence * 10000),
        type: .expressionCompletion
    )
    result.words.append(word)
```

- [ ] **Step 6: Run tests, expect PASS**

- [ ] **Step 7: Commit**

```bash
git add apple/macos/Sources/AIHostBridge/AIWireResultEncoder.swift apple/macos/Tests/AIHostBridgeTests/AIWireResultEncoderTests.swift
git commit -m "feat(bridge): raise overlay caps to SENTENCE and validate ExpressionCompletion"
```

---

### Task 4: Map ExpressionCompletion → .association in InputController

**Files:**
- Modify: `apple/macos/Sources/InputController/InputController.swift:3031` (proof_kind mapping)

**Interfaces:**
- Consumes: AIL2ProofKind.expressionCompletion from Task 2.
- Produces: InputController routing ExpressionCompletion to `.association` L2SupplementType (same UI path as ContextSentence).

- [ ] **Step 1: Add mapping case**

In `InputController.swift:3031`, add after `.contextSentence`:
```swift
case .expressionCompletion:
    return .association
```

- [ ] **Step 2: Verify compilation**

Run: `swift build` from `apple/macos`

- [ ] **Step 3: Commit**

```bash
git add apple/macos/Sources/InputController/InputController.swift
git commit -m "feat(input): map ExpressionCompletion to association supplement type"
```

---

### Task 5: Verify LocalAI inherits v3.3 and run focused tests

**Files:**
- Verify: `apple/macos/Sources/AIHostBridge/LocalAILanguageModelProvider.swift:21-31` (reuses CloudL2Codec.encodeL2)
- Test: `swift test --filter CloudCodecTests --filter AIWireResultEncoderTests`

- [ ] **Step 1: Verify LocalAI uses CloudL2Codec**

Read `LocalAILanguageModelProvider.swift:21-31` and confirm it calls `CloudL2Codec.encodeL2(request, configuration:)`. No change needed — v3.3 prompt flows through automatically.

- [ ] **Step 2: Run focused test suite**

Run from `apple/macos`:
```bash
swift test --filter CloudCodecTests --filter AIWireResultEncoderTests
```

Expected: All PASS (CloudCodec v3.3 assertions, overlay decode with SENTENCE caps, wire tag 5 round-trip)

- [ ] **Step 3: Check for regressions**

Run: `swift test --filter CloudEnvelopeTests` (existing bounded/association envelope tests should still pass)

- [ ] **Step 4: Final verification**

Verify Plan 1's Rust tests still pass after Swift changes (no changes expected, but confirm no accidental FFI breakage):
```bash
cd core && /tmp/lingxi-cargo-dual-wrap.sh cargo test --workspace
```

---

## Execution Handoff

Plan complete and saved to `docs/superpowers/plans/2026-11-02-expression-completion-host.md`. This plan produces Swift host integration of `ProofKind::ExpressionCompletion` with prompt v3.3, raised overlay caps, and InputController routing. Depends on Plan 1 (Core Rust) for FFI header and wire codec. Tests verify prompt v3.3 presence, wire tag 5 round-trip, overlay caps and validation, and InputController mapping. No install or product deployment; independent of Plan 3 (Evaluation).

For this plan I recommend **Subagent-driven**, because the tasks are layered (prompt → enums → overlay → controller) and each layer's contract is testable before the next one starts. Prompt v3.3 and wire mapping errors would propagate through all Swift layers. Which execution approach should we use?
