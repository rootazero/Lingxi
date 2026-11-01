# Voice Overlay Capsule Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace Lingxi’s large cursor-oriented voice panel with a compact bottom-centered status capsule that has one X/Esc close path and configurable terminal auto-dismissal.

**Architecture:** Keep `VoiceOverlayController`, its nonactivating `NSPanel`, the existing `VoiceHost` state observer, real waveform, and `VoicePipeline` hotkey lifecycle. Replace the panel content and layout with a fixed bottom-center capsule, add a one-shot terminal dismissal timer, and extend the existing voice settings persistence and Preferences page with the dismissal delay.

**Tech Stack:** Swift 6, AppKit, Foundation, Swift Testing, existing LingxiVoiceHost and InputController targets.

**Spec:** `docs/superpowers/specs/2026-11-01-voice-overlay-capsule-design.md`

## Global Constraints

- The capsule is fixed to the target screen’s `visibleFrame` bottom center; `cursorRect` never affects runtime placement.
- Target compact size is approximately `220×56`; final dimensions must fit every supported short status and the real waveform without clipping.
- The only capsule action is X: active takes cancel; terminal states hide and cancel their dismissal timer; Esc uses the same behavior.
- Start and end remain controlled by `VoicePipeline` hotkey callbacks; remove only the capsule’s Start/Done button actions. The programmatic `VoiceOverlayController.start()`, `stop()`, and `cancel()` entry points remain because the pipeline uses them.
- Do not render transcript text, final text, duration, Start, Done/Stop, Settings, or internal error details in the capsule.
- `VoiceSettings.overlayDismissDelaySeconds` defaults to `15` and accepts only `10`, `15`, `20`, or `30`.
- Preserve decoding of existing `voice-settings.json`, including the legacy `overlayPlacement` key; normalize runtime placement to `.bottomCenter`.
- Do not change VoiceHost, speech providers, refinement, IMK output, L1–L3, cloud credentials, Keychain behavior, or the Rust/FFI boundary.
- Tests run from `/Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos`, never from the repository root.

## Review Focus

- A legacy JSON file without the new delay key must load with `15` seconds and remain valid — covered by Task 1 migration tests.
- Unsupported or negative delay values must not create an unusable timer or persist invalid settings — covered by Task 1 normalization tests.
- Two anchors with different cursor rectangles on the same screen must produce the same capsule frame — covered by Task 2 layout tests.
- X/Esc must not call `VoiceHost.cancel()` after a terminal state, and automatic dismissal must not call stop/cancel — covered by Task 2 controller tests.
- Starting a new take while a terminal dismissal is pending must invalidate the old timer and clear old display content — covered by Task 2 lifecycle tests.

---

### Task 1: Add the dismissal-delay settings contract

**Files:**
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceTypes.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift`
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsView.swift`
- Test: `apple/macos/Tests/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift`
- Test: `apple/macos/Tests/LingxiVoiceHostTests/VoiceContractTests.swift`

**Interfaces:**
- Produces `VoiceSettings.overlayDismissDelaySeconds: Int`.
- Produces `VoiceSettings.supportedOverlayDismissDelaySeconds: [Int] == [10, 15, 20, 30]`.
- Produces `VoiceSettings.defaultOverlayDismissDelaySeconds == 15`.
- Produces `VoiceSettings.normalizedOverlayDismissDelaySeconds(_ value: Int?) -> Int`, returning the supplied supported value or `15` for nil/unsupported values.
- `VoiceSettings` initializers and `VoiceSettingsView` copies preserve the new field.

- [ ] **Step 1: Add failing settings tests**

Add tests that assert:

- A legacy JSON object with only `selectedLocaleIdentifier` and `refinementEnabled` loads with `overlayDismissDelaySeconds == 15`.
- A saved setting with `10`, `15`, `20`, and `30` round-trips and writes the `overlayDismissDelaySeconds` key.
- Missing, `0`, negative, and unsupported values load as `15`.
- The VoiceSettings mirror contract contains the new six-field shape, while `overlayPlacement` remains present for compatibility.
- `VoiceSettingsView(settings:)` and `update(settings:)` preserve the delay value.

- [ ] **Step 2: Run the focused settings tests and verify they fail**

Run:

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos
swift test --filter VoiceSettingsStoreTests
swift test --filter VoiceContractTests
```

Expected: compilation or assertion failures because the new field and persistence key do not yet exist.

- [ ] **Step 3: Implement the settings contract**

In `VoiceTypes.swift`, add the constants, normalization function, stored property, and initializer defaults described above. In `VoiceSettingsStore.StoredSettings`, decode `overlayDismissDelaySeconds` and the legacy `overlayPlacement` field as optional, normalize both values during `load()`, and persist the normalized dismissal delay and `.bottomCenter` placement during `save()`. Update both `VoiceSettingsView` copies to carry the field without adding a second settings model.

- [ ] **Step 4: Run the focused settings tests and verify they pass**

Run the two commands from Step 2. Expected: PASS, including the existing locale, legacy migration, JSON key, and no-cloud-credential assertions.

- [ ] **Step 5: Commit the settings contract**

```bash
git add apple/macos/Sources/LingxiVoiceHost/VoiceTypes.swift \
  apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift \
  apple/macos/Sources/LingxiVoiceHost/VoiceSettingsView.swift \
  apple/macos/Tests/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift \
  apple/macos/Tests/LingxiVoiceHostTests/VoiceContractTests.swift
git commit -m "feat(voice): add overlay dismissal setting"
```

### Task 2: Rebuild the controller as a compact bottom capsule

**Files:**
- Modify: `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`
- Test: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayLayoutTests.swift`
- Test: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`

**Interfaces:**
- Keep `VoiceOverlayLayout.frame(size:anchor:placement:) -> CGRect` source-compatible, but make it always compute bottom center from `anchor?.screen?.visibleFrame` and ignore cursor geometry and placement.
- Keep `VoiceOverlayController.show(anchor:)`, `show()`, `start()`, `stop()`, `cancel()`, `hide()`, `updateAudioLevel(_:)`, and `setPlacement(_:)`; `setPlacement(_:)` becomes a compatibility no-op so legacy callers cannot re-enable cursor placement.
- Add `VoiceOverlayController.close()` as the single X/window-close action. It calls `host.cancel()` only for active phases and calls `hide()` for terminal phases.
- Add a controller-owned one-shot terminal dismissal timer stored as `private var dismissTimer: Timer?`; tests retrieve it with the existing `Mirror` pattern and call `fire()` so no test waits for a real 10-second minimum.

- [ ] **Step 1: Replace placement and panel assertions with failing behavior tests**

Update layout tests to assert:

- `VoiceOverlayLayout.capsuleSize` is the compact size used by the panel.
- Cursor rectangles above, below, and far outside the screen produce the same bottom-centered frame for the same screen.
- The frame’s `midX` equals `visibleFrame.midX`, and its bottom inset is inside `visibleFrame`.
- A secondary screen’s nonzero origin is respected.

Update controller tests to assert:

- The panel remains nonactivating and headless/offscreen presentation remains safe.
- The content contains an X control and waveform/status content, but no Start, Done, Cancel text button, Open Settings button, duration label, preview text, raw text, or final text.
- `close()` during `.preparing`, `.listening`, `.stopping`, or `.refining` cancels the host.
- `close()` during `.completed` or `.failed` hides without a second host cancellation.
- `windowShouldClose` delegates to `close()`.
- Completed and failed states schedule one terminal dismissal; starting a new take, manual close, cancellation, and deinit invalidate it.
- The tests retrieve the private `dismissTimer` through the existing `Mirror` pattern and call `fire()` to make automatic hide deterministic; they must not sleep for the production 10-second minimum.

- [ ] **Step 2: Run the overlay tests and verify they fail**

Run:

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos
swift test --filter VoiceOverlayLayoutTests
swift test --filter VoiceOverlayTests
```

Expected: failures against the current cursor placement, large panel, button set, and missing terminal dismissal behavior.

- [ ] **Step 3: Implement the compact layout and content view**

Set the panel size near `220×56` and use a single compact visual-effect capsule with a close button, short phase label, and waveform. Keep waveform samples bounded and driven by `displayState.audioLevel`. Remove the duration and detail/transcript presentation and remove Start, Done, Cancel, and Settings controls plus the overlay’s system-settings callback. Map phases to short status labels; map failure reasons to a short safe error label without exposing transcript or stack details. Keep `VoiceOverlayDisplayState` text fields for source compatibility, but never render them.

Implement the fixed bottom-center frame with the existing screen snapshot and clamp it to the visible frame. Preserve the active screen from the supplied anchor and do not re-read cursor position after `show(anchor:)`. Keep `setPlacement(_:)` as a no-op compatibility method.

- [ ] **Step 4: Implement close and terminal dismissal lifecycle**

Add `close()` and route the X action and `windowShouldClose` through it. Keep active recording cancellation delegated to `VoiceHost.cancel()`. For completed/failed states, cancel any pending dismissal timer and hide immediately. On entering completed/failed, schedule one main-thread one-shot dismissal using the normalized delay from `host.settings`; automatic expiry calls only `hide()`. Invalidate the timer whenever a new take starts, the take is cancelled, the capsule is manually closed, or the controller deinitializes.

- [ ] **Step 5: Run the overlay tests and verify they pass**

Run the commands from Step 2. Expected: PASS, including geometry, compact content bounds, no transcript leakage, close semantics, terminal auto-dismissal, and timer cleanup.

- [ ] **Step 6: Commit the compact controller**

```bash
git add apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift \
  apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayLayoutTests.swift \
  apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift
git commit -m "feat(voice): compact bottom overlay capsule"
```

### Task 3: Wire fixed placement and delay through VoicePipeline

**Files:**
- Modify: `apple/macos/Sources/InputController/VoicePipeline.swift`
- Test: `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`

**Interfaces:**
- `VoicePipeline.start()` continues to snapshot the target anchor once and call `overlay.show(anchor:)`, but the controller uses only the anchor screen.
- `VoicePipeline.update(settings:)` continues to update `host.settings`, hotkey monitoring, route state, and persistence; it no longer treats `overlayPlacement` as an active placement choice.
- Existing hotkey callbacks remain `onStart -> start()`, `onStop -> stop()`, and `onCancel -> cancel()`.

- [ ] **Step 1: Add failing wiring tests**

Assert that a pipeline configured with `.cursorPreferred` still positions its overlay at bottom center, that changing the cursor rectangle does not move the capsule on the same screen, and that changing `overlayDismissDelaySeconds` updates `host.settings` and the persisted settings without changing the start/stop/cancel callback behavior. Keep the existing Esc tests asserting terminal hide and active cancellation.

- [ ] **Step 2: Run the wiring tests and verify they fail**

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos
swift test --filter VoiceHostWiringTests
```

Expected: failures where pipeline placement still selects cursor behavior or the new setting is not propagated.

- [ ] **Step 3: Implement the pipeline wiring**

Remove production dependence on `host.settings.overlayPlacement` and the old settings popup while preserving the legacy field in the value model/store. Keep `overlay.show(anchor:)` and all hotkey/Esc methods intact. Ensure `update(settings:)` passes the canonicalized settings, including normalized dismissal seconds, to the host and store before refreshing the route.

- [ ] **Step 4: Run the wiring tests and verify they pass**

Run the command from Step 2. Expected: PASS with no changes to VoiceHost or hotkey semantics.

- [ ] **Step 5: Commit the pipeline wiring**

```bash
git add apple/macos/Sources/InputController/VoicePipeline.swift \
  apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift
git commit -m "fix(voice): pin overlay placement to target screen"
```

### Task 4: Replace the obsolete placement preference with dismissal duration

**Files:**
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesCategories.swift`
- Test: `apple/macos/Tests/TrackBTests/PreferencesSidebarTests.swift`
- Test: `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift` where headless preference controls are asserted

**Interfaces:**
- Add a voice preference control with accessibility identifier `Preferences.voiceOverlayDismissDelay`.
- Its options are exactly `10`, `15`, `20`, and `30` seconds, with the stored value selected on refresh.
- `PreferencesCategory.voice.itemIdentifiers` removes `voicePlacement` and adds `voiceOverlayDismissDelay`.
- `saveVoiceSettings()` persists the selected delay through `VoiceSettingsStore` and calls `VoicePipeline.update(settings:)`.

- [ ] **Step 1: Add failing Preferences tests**

Update the voice page contract to remove `voicePlacement` and include `voiceOverlayDismissDelay`. Add headless UI assertions that the new popup exists, exposes the four duration options, selects a stored value, and persists a changed value. Assert that no `Preferences.voicePlacement` control is present.

- [ ] **Step 2: Run the Preferences tests and verify they fail**

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos
swift test --filter PreferencesSidebarTests
swift test --filter VoiceHostWiringTests
```

Expected: failures because the page still exposes the obsolete placement popup and has no dismissal-duration control.

- [ ] **Step 3: Implement the Preferences UI**

Remove `voicePlacementPopup`, its form row, refresh logic, and save assignment. Add `voiceOverlayDismissDelayPopup`, populate it from `VoiceSettings.supportedOverlayDismissDelaySeconds`, assign the accessibility identifier, add a Chinese label describing terminal capsule display duration, select the normalized stored value during refresh, and read the selected integer in `voiceSettingsChanged(_:)`. Keep the existing hotkey, locale, refinement, model, privacy, and system-permission controls unchanged.

- [ ] **Step 4: Run the Preferences tests and verify they pass**

Run the commands from Step 2. Expected: PASS, including unique stable item identifiers and headless refresh/persistence.

- [ ] **Step 5: Commit the Preferences change**

```bash
git add apple/macos/Sources/InputController/PreferencesWindowController.swift \
  apple/macos/Sources/InputController/PreferencesCategories.swift \
  apple/macos/Tests/TrackBTests/PreferencesSidebarTests.swift \
  apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift
git commit -m "feat(voice): configure capsule dismissal duration"
```

### Task 5: Run the complete Swift verification and review the branch

**Files:**
- Review: all commits on `voice-capsule` after `3476391`
- Test: `apple/macos/Tests/LingxiVoiceHostTests`, `apple/macos/Tests/VoiceHostWiringTests`, `apple/macos/Tests/TrackBTests`

- [ ] **Step 1: Run the focused combined test set**

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos
swift test --filter VoiceOverlay
swift test --filter VoiceSettingsStoreTests
swift test --filter VoiceContractTests
swift test --filter VoiceHostWiringTests
swift test --filter PreferencesSidebarTests
```

Expected: all selected tests pass with no new warnings.

- [ ] **Step 2: Run the full Swift suite**

```bash
cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos
swift test
```

Expected: zero failures. If the existing secure-input environment causes known L1 degradation or skips, report the exact count and reason rather than claiming a clean run.

- [ ] **Step 3: Review the final diff and static invariants**

```bash
git diff 3476391..HEAD --stat
git diff 3476391..HEAD -- apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift apple/macos/Sources/InputController/VoicePipeline.swift
rg -n "startButton|stopButton|settingsButton|durationLabel|voicePlacement|cursorPreferred" apple/macos/Sources/LingxiVoiceHost apple/macos/Sources/InputController
```

Confirm that remaining matches are only compatibility fields/tests or intentionally unrelated settings, that no transcript is rendered by the capsule, and that no Rust/FFI/Keychain files changed.

- [ ] **Step 4: Perform the headless geometry and preference acceptance check**

Exercise the normal/offscreen/headless presentation paths and the voice Preferences page at narrow and ordinary widths. Confirm bottom-center placement on a secondary screen, X/Esc close behavior, automatic terminal dismissal, and persistence of 10/15/20/30 seconds.

- [ ] **Step 5: Commit any verification-only fixes and report evidence**

If verification requires a code fix, add a focused test first, rerun the affected and full suites, and commit it with a conventional `fix(voice): ...` message. Report changed files, commit IDs, test counts, skips, and any remaining live-environment limitation.
