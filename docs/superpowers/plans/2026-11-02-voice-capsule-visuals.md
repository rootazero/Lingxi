# Voice Capsule Visuals Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restyle the existing 120×32 voice capsule as a clearer dark translucent capsule with a distinct circular close button and flowing color animation during Thinking/refinement, without changing voice interaction behavior or layout.

**Architecture:** Keep `VoiceOverlayController` and its existing stack/layout intact. Replace the plain visual effect instance with a private `NSVisualEffectView` subclass that owns a clipped `CAGradientLayer`; the subclass controls the dark translucent base and starts/stops a repeating gradient-location animation. The controller maps `.refining` and visibility to that visual state, while the existing phase/state machine, close action, waveform, and accessibility structure remain unchanged.

**Tech Stack:** Swift 6.4, AppKit, Core Animation (`CAGradientLayer`), Swift Testing.

**Spec:** `docs/superpowers/specs/2026-11-02-voice-capsule-visual-design.md`

## Global Constraints

- `VoiceOverlayLayout.capsuleSize` remains `CGSize(width: 120, height: 32)`.
- Keep the existing translucent material effect while adding a clearer dark capsule background.
- Keep the existing control arrangement and bottom-center placement.
- Keep the close button as the only button; do not add the reference image’s right confirmation button.
- Preserve hold-Fn-to-speak and release-Fn-to-submit behavior; do not modify voice state transitions or hotkey handling.
- Preserve accessibility labels `Close` and `Audio level` and the existing privacy behavior of never rendering transcripts.
- Thinking animation runs only while the capsule is visible in `.refining`; it stops when leaving that state or hiding the capsule.

## Review Focus

- Repeated `.refining` updates must reuse one animation rather than stacking animations; test that the gradient has one named animation.
- Hiding during `.refining` must stop visual animation; test that no animation remains after `hide()`.
- Returning from `.refining` to listening must restore the waveform path and remove the animation; test the state transition.
- Dark styling must not change the existing single-button/accessibility contract; retain the current overlay structural assertions.
- The fixed 120×32 bounds must still contain the circular close button and stack without compression; retain and run layout-fit coverage.

---

### Task 1: Add the dark capsule visual layer and Thinking animation

**Files:**
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`

**Interfaces:**
- Consumes: `VoiceOverlayPhase.refining`, `VoiceOverlayController.isShown`, and the existing AppKit stack.
- Produces: A private `VoiceCapsuleEffectView` used by `VoiceOverlayController`, with `setThinking(_:)` controlling one repeating gradient animation.

- [ ] **Step 1: Add visual constants and the private effect view**

  Define `VoiceCapsuleEffectView: NSVisualEffectView` in `VoiceOverlayController.swift`. Keep `.hudWindow`/active material, apply a dark translucent layer background and subtle border, retain rounded clipping at radius 16, and own a `CAGradientLayer` whose colors have low alpha so the translucent material remains visible. Keep the gradient layer behind the view’s subviews and resize it to `bounds` during layout.

- [ ] **Step 2: Add `setThinking(_:)` with idempotent Core Animation lifecycle**

  Implement `setThinking(_ thinking: Bool)` so `true` sets a visible low-opacity gradient and adds one repeating `CABasicAnimation` on `locations` with a named key such as `voice-thinking-flow`; repeated `true` calls do not add duplicates. `false` removes that key and returns the gradient opacity to zero. Use a moderate duration and linear timing so the effect is visible but unobtrusive.

- [ ] **Step 3: Make the existing close button circular and improve contrast**

  Keep the same `NSButton`, action, accessibility label, and constraints. Configure its layer for a 24×24 circular dark button with a subtle translucent border and a high-contrast white `xmark`; set the phase label to a high-contrast light color. Do not add a second button or change stack spacing/constraints.

- [ ] **Step 4: Wire the effect view into the existing controller**

  Store one `VoiceCapsuleEffectView` property, use it in place of the current `NSVisualEffectView`, and keep the existing effect/stack constraints unchanged. Update the visual state from `updateView()`, `show()`, and `hide()` so animation is active only when `isShown` and the phase is `.refining`; preserve waveform visibility and all existing state text behavior.

- [ ] **Step 5: Run focused tests**

  Run from `/Volumes/TBU/Workspace/Lingxi/apple/macos`:

  ```bash
  swift test --filter LingxiVoiceHostTests
  ```

  Expected: all `LingxiVoiceHostTests` pass with no layout, accessibility, state, or timer regressions.

### Task 2: Pin the visual lifecycle with focused tests

**Files:**
- Modify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`
- Modify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayLayoutTests.swift` only if the existing structural assertion needs a type-safe adjustment after introducing the subclass.

**Interfaces:**
- Consumes: The private effect view through the existing overlay view hierarchy and layer inspection.
- Produces: Regression coverage for dark styling, circular close-button presentation, and Thinking animation lifecycle.

- [ ] **Step 1: Add a test for the circular close button and dark translucent capsule**

  Create an overlay in `.headless` mode, force layout, and assert the existing close button remains the only `NSButton`, has a 24×24 frame, a circular layer corner radius, and the `Close` accessibility label. Assert the effect view remains 120×32 with corner radius 16 and has a dark translucent background/border configuration.

- [ ] **Step 2: Add a test for Thinking animation start and idempotence**

  Set the host to `.awaitingRefinement`, call `overlay.show()`, locate the effect view, and assert the named `voice-thinking-flow` animation exists on its gradient layer. Trigger another `.awaitingRefinement` update and assert the animation count/key remains one.

- [ ] **Step 3: Add a test for animation stop and listening restoration**

  While Thinking is shown, call `overlay.hide()` and assert the named animation is absent. Then show the overlay, transition to `.capturing(preview:)`, assert the waveform is visible and the Thinking animation is absent.

- [ ] **Step 4: Run focused tests**

  Run from `/Volumes/TBU/Workspace/Lingxi/apple/macos`:

  ```bash
  swift test --filter LingxiVoiceHostTests
  ```

  Expected: all focused voice host tests pass, including existing transcript privacy, single-button, layout, and phase-aware close behavior.

### Task 3: Run final verification and inspect the diff

**Files:**
- Verify: `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`
- Verify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`
- Verify: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayLayoutTests.swift`

- [ ] **Step 1: Run the focused voice host suite again after all edits**

  ```bash
  cd /Volumes/TBU/Workspace/Lingxi/apple/macos
  swift test --filter LingxiVoiceHostTests
  ```

  Expected: PASS with zero failures.

- [ ] **Step 2: Run formatting/diff checks**

  ```bash
  cd /Volumes/TBU/Workspace/Lingxi
  git diff --check
  git status --short
  ```

  Expected: no whitespace errors; only the approved capsule source, focused tests, design spec, and implementation plan are changed.

- [ ] **Step 3: Review the final diff against the design**

  Confirm no right confirmation button was added, no 120×32/layout constraint changed, no voice state or Fn handling changed, and no transcript text became visible in the capsule.
