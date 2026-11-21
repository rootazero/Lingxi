# iPad Split Keyboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Add a selectable, true split iPad keyboard form in Lingxi while preserving the existing full iPad keyboard and keeping visual, touch, and accessibility geometry unified.

**Architecture:** Add a persisted `IOSKeyboardForm` (`.full`/`.split`) at the shared-configuration boundary, carry it through `KeyboardTraits`, and select a new `KeyboardLayoutMode.iPadSplitPortrait`. Keep split geometry in a focused `IPadSplitGeometry` module, while reusing the existing `KeyboardGeometry.place` pipeline so the center gap has no visual, hit, or accessibility target. Full mode remains the default and its existing profiles remain unchanged.

**Tech Stack:** Swift 6 package/Xcode iOS targets, UIKit keyboard extension, Codable configuration, Swift Testing, Pillow comparison tooling, Xcode Device Hub.

**Spec:** `docs/superpowers/specs/2026-11-18-ipad-split-keyboard-design.md`

## Global Constraints

- Do not use private UIKit keyboard APIs or Apple private keyboard data.
- Keep L1 input independent of the split form; split selection must never block or alter engine behavior.
- Keep visual, hit, and accessibility frames derived from one geometry source.
- Preserve `.iPadCompactPortrait` and `.iPadFullPortrait` output when `iPadKeyboardForm == .full`.
- Use the existing `KeyboardRootView`/`KeyboardLayout.keys` interaction and accessibility pipeline; do not add a second UIKit key hierarchy.
- Additive configuration decoding must accept schema-3 files that omit `ipad_keyboard_form` and fall back to `.full`.
- Run Swift tests from `/Volumes/TBU/Workspace/Lingxi/apple/ios`, never from repository root.
- Do not claim native split measurements until the Device Hub evidence is captured and recorded, or explicitly report that the runtime did not expose the native form.

## Review Focus

- A center-gap touch or accessibility leak would make split mode feel unlike a real split keyboard; test that no key frame intersects the gap and no gap element is emitted in `KeyboardLayout.keys` (Task 3).
- Existing iPad full/compact layouts could regress through shared mode-selection code; run current panel regression tests with `.full` configuration (Task 2).
- A missing configuration field could break existing users or overwrite settings; test default, schema-3 decode, and round-trip encode (Task 1).
- Footer actions can be visually correct but routed to the wrong side or duplicated; assert split footer ordering and action identity for every panel (Task 3).
- Settings changes may persist but not be consumed by the next keyboard activation; test the settings mutation and trait propagation path (Task 4).

---

### Task 1: Add the persisted iPad keyboard form

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSInputScheme.swift` only if the new enum is placed beside the existing input enums
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSConfigurationTests.swift`

**Interfaces:**
- Produces `public enum IOSKeyboardForm: String, Codable, CaseIterable, Sendable { case full; case split }`.
- Produces `IOSConfiguration.iPadKeyboardForm: IOSKeyboardForm`.
- Produces `IOSConfiguration.withIPadKeyboardForm(_ form: IOSKeyboardForm) -> IOSConfiguration`.
- Consumes the existing schema-3 `CodingKeys`, `init(from:)`, and `encode(to:)` behavior.

- [ ] **Step 1: Write failing configuration tests**
  - Assert `IOSConfiguration().iPadKeyboardForm == .full`.
  - Decode a schema-3 JSON object with no `ipad_keyboard_form` and assert `.full`.
  - Decode `"ipad_keyboard_form":"split"`, assert `.split`, encode it, and assert the key survives as `"split"`.
  - Assert `withIPadKeyboardForm(.split)` does not mutate the original value.

- [ ] **Step 2: Run the focused tests and verify the failure**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter IOSConfigurationTests`

  Expected: FAIL because the enum/property/mutation method do not exist.

- [ ] **Step 3: Implement the enum, property, Codable fallback, encoder field, and immutable mutation method**

  Keep `currentSchemaVersion == 3`; use `decodeIfPresent(... ) ?? .full` so old config files remain valid. Encode the new field for newly written config files.

- [ ] **Step 4: Run the focused tests and verify they pass**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter IOSConfigurationTests`

  Expected: PASS.

### Task 2: Carry the form through traits and mode selection

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardTraits.swift`
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardLayoutMode.swift`
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift`
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardLayout.swift`
- Modify: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/KeyboardLayoutTests.swift`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/LingxiIOSLayoutTests.swift`

**Interfaces:**
- `KeyboardTraits` gains `iPadKeyboardForm: IOSKeyboardForm` with a `.full` initializer default.
- `KeyboardLayoutMode` gains `.iPadSplitPortrait`.
- `KeyboardGeometry.mode(...)` consumes `traits.iPadKeyboardForm` and returns split only for supported iPad portrait envelopes with `.split`.
- `LingxiKeyboardViewController.refreshKeyboard()` passes `effectiveConfiguration.iPadKeyboardForm` into `KeyboardTraits`.

- [ ] **Step 1: Add mode-selection tests before implementation**
  - Build the existing compact and full iPad traits with `.full` and assert the current modes remain unchanged.
  - Build equivalent traits with `.split` and assert `.iPadSplitPortrait`.
  - Assert phone and unsupported traits never return `.iPadSplitPortrait`, regardless of the form value.

- [ ] **Step 2: Run the focused layout tests and verify the failure**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter KeyboardLayoutTests`

  Expected: FAIL because the new trait field and mode do not exist.

- [ ] **Step 3: Implement the trait field and mode branch**

  Import the shared form type in the layout target, preserve all existing mode branches, and add the form to the controller's trait construction without changing height constants or session behavior.

- [ ] **Step 4: Run the focused tests and the current panel regression tests**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter KeyboardLayoutTests && swift test --filter IPadPanelLayoutTests`

  Expected: PASS; `.full` retains existing row counts and full/compact mode behavior.

### Task 3: Implement split geometry and shared hit/accessibility frames

**Files:**
- Create: `apple/ios/Sources/LingxiIOSLayout/IPadSplitGeometry.swift`
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift`
- Modify: `apple/ios/Sources/LingxiIOSLayout/KeyboardLayout.swift`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/IPadSplitPanelLayoutTests.swift`

**Interfaces:**
- Produces `IPadSplitGeometry.rows(width: Double, action: KeyboardReturnAction, state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Row]`.
- Produces split-mode rows for alphabet, numeric, symbols, emoji, and emoticons while preserving existing action identities and key ordering.
- Consumes the existing placement result `[[KeyboardKeyLayout]]`; no new renderer or touch router is introduced.

- [ ] **Step 1: Write geometry tests with the measured reference profile**
  - Use the captured iPad mini split reference dimensions recorded in `docs/eval/2026-11-18-ipad-split-keyboard.md`.
  - Assert every split row has two non-empty sides and a positive center gap.
  - Assert no key visual/hit/accessibility frame intersects the gap or leaves usable bounds.
  - Assert `accessibilityFrame == hitFrame` for every key.
  - Assert split alphabet row key order, panel row counts, and footer action identity match the corresponding full panel semantics.
  - Assert an equivalent `.full` layout still has the existing contiguous geometry.

- [ ] **Step 2: Run the new test and verify the failure**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter IPadSplitPanelLayoutTests`

  Expected: FAIL because `IPadSplitGeometry` and split mode routing do not exist.

- [ ] **Step 3: Implement `IPadSplitGeometry.rows(...)` and route split mode through `KeyboardGeometry.presentedRows`**

  Use two explicit side segments per row and the native-reference gap/profile constants. Reuse the existing row placement function so visual, hit, and accessibility frames are generated together. Keep the center gap empty; do not add transparent spacer keys.

- [ ] **Step 4: Run split and regression tests**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter IPadSplitPanelLayoutTests && swift test --filter IPadPanelLayoutTests`

  Expected: PASS.

### Task 4: Expose and consume the setting in the iOS Settings app

**Files:**
- Modify: `apple/ios/LingxiApp/SettingsCategory.swift`
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/LingxiApp/SettingsCategoryViewController.swift`
- Test: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`

**Interfaces:**
- `SettingsModel.updateIPadKeyboardForm(_ form: IOSKeyboardForm) -> Bool` persists through the existing `save` boundary.
- The `.chineseInput` category contains item ID `iPadKeyboardForm`.
- `SettingsCategoryViewController` renders a two-segment control with accessibility identifier `iPadKeyboardForm` and handles it in `segmentedChanged`.

- [ ] **Step 1: Add settings tests**
  - Assert the Chinese-input registry includes `iPadKeyboardForm` and its descriptor is interactive.
  - Assert `updateIPadKeyboardForm(.split)` persists `.split` and `updateIPadKeyboardForm(.full)` restores `.full`.
  - Assert the control exposes the expected identifier and selected segment after reload.

- [ ] **Step 2: Run the focused settings tests and verify the failure**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter SettingsTests`

  Expected: FAIL because the registry, model method, and control case do not exist.

- [ ] **Step 3: Implement the registry, model mutation, segmented control, and save handling**

  Use the existing settings patterns. The detail text must state that this controls Lingxi's iPad form and does not read private Apple keyboard state.

- [ ] **Step 4: Run settings and configuration tests**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test --filter SettingsTests && swift test --filter IOSConfigurationTests`

  Expected: PASS.

### Task 5: Capture evidence, compare screenshots, and package the feature

**Files:**
- Create: `docs/eval/2026-11-18-ipad-split-keyboard.md`
- Create: reference/candidate artifacts under ignored `apple/ios/.build/split-keyboard-recon/`
- Modify: `apple/ios/Tests/LingxiIOSIntegrationTests/KeyboardVisualEvidenceTests.swift` only if a stable split evidence assertion belongs there

**Interfaces:**
- Evidence report records device UDID, iOS/Xcode versions, form setting, canvas bounds, reference/candidate paths, and whether native split was actually observed.
- Existing comparator remains the only image-diff implementation: `apple/ios/Scripts/compare-ipad-panels.py`.

- [ ] **Step 1: Run all Swift and tooling tests**

  Run: `cd /Volumes/TBU/Workspace/Lingxi/apple/ios && swift test && python3 -m pytest Tests/Tooling`

  Expected: PASS.

- [ ] **Step 2: Build the Release iOS app and keyboard extension**

  Run the repository's existing iOS Release build workflow from `/Volumes/TBU/Workspace/Lingxi/apple/ios`; record the produced app path and bundle hashes in the evidence report.

- [ ] **Step 3: Provision and launch the app in Device Hub**

  Use UDID `F3ECEDBD-96D4-4089-BC81-BED6C649F564`, select Lingxi's split form in the iOS Settings app, focus a text field, and capture the same crop for full and split forms. If Device Hub cannot expose native Apple split mode through supported interaction, record that fact rather than fabricating a native reference.

- [ ] **Step 4: Run the Pillow comparison**

  Run `python3 apple/ios/Scripts/compare-ipad-panels.py ...` with matching crops and no resampling. Preserve `metrics.json`, overlay, difference, and side-by-side outputs under `apple/ios/.build/split-keyboard-recon/`; record exact metrics and do not call unmeasured P95/P99 parity.

- [ ] **Step 5: Write the evidence report and final audit**

  Document observed behavior, limitations, full-mode regression, split interaction checks, and all skipped validations. Run `git diff --check` and `git status --short` before declaring completion.

### Task 6: Final review and commit

**Files:**
- Review all changed files and the two docs above.

- [ ] **Step 1: Review the diff against `origin/main`**

  Confirm no generated files, private API usage, unrelated refactors, or ignored evidence was accidentally staged.

- [ ] **Step 2: Run the canonical checks**

  Run: `cd /Volumes/TBU/Workspace/Lingxi && bun run check` if the repository's current dependency state supports it; otherwise record the exact blocker and retain the focused iOS test results.

- [ ] **Step 3: Commit with a conventional message**

  Use `feat(ios): add selectable iPad split keyboard` after all required tests pass.

## Self-review

- **Spec coverage:** Configuration, trait propagation, split mode, geometry, footer/panel semantics, settings, evidence, limitations, and regression checks each have an owning task.
- **Step scan:** Every task has a failing-test or evidence step, an implementation step with named files/interfaces, and a pass/finalization step.
- **Type consistency:** `IOSKeyboardForm` is defined before it is consumed by `KeyboardTraits`; `.iPadSplitPortrait` and `IPadSplitGeometry.rows(...)` are introduced before tests and controller wiring rely on them; settings use the same enum and property.
- **Review focus:** All five risks are pinned to explicit tests in Tasks 1–4.
- **Proportion:** The plan records interfaces, files, commands, and evidence criteria without reproducing implementation bodies.
