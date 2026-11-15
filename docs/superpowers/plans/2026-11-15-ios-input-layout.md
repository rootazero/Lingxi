# iOS Input Layout and Settings Status Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a persistent 26-key/nine-key choice under iOS Full Pinyin, preserve the existing runtime scheme interface, and replace verbose Settings status notes with concise user-facing summaries.

**Architecture:** Persist the input-method family, keyboard layout, and Shuangpin scheme independently in `IOSConfiguration` schema v3. Derive the existing `IOSInputScheme` runtime projection from those fields, including legacy schema 1/2 migration. Keep the Settings category and keyboard shortcut connected to the same configuration mutation path; keep visible resource and license diagnostics concise and path-free.

**Tech Stack:** Swift 6, Foundation `Codable`, UIKit, Swift Testing, Xcode iOS Simulator tests.

**Spec:** `docs/superpowers/specs/2026-11-15-ios-input-layout-design.md`

## Global Constraints

- `IOSInputScheme` raw codes 0–8 and protocol keys remain unchanged; `.nineKey` remains code 8 / `ninekey`.
- Schema v3 writes the input-selection fields `inputMethod`, `keyboardLayout`, and `shuangpinScheme`; it does not encode `inputScheme` or `scheme` as a second authority.
- Schema 1/2 migration preserves legacy `ninekey` as Full Pinyin + nine-key; schema 3 is not readable by older iOS builds.
- The Rust FFI structure, Rust engine, and macOS configuration/settings remain unchanged.
- The Settings layout row is visible only for Full Pinyin; the Shuangpin scheme row remains visible only for Shuangpin.
- Settings summaries must not show App Group / Simulator absolute paths, Rust owner details, NOTICE probe internals, or missing NOTICE filenames.
- Run Swift Package tests from `apple/ios`, never from the repository root. Use the `LingxiIOS` Xcode scheme for app/keyboard test bundles.

## Review Focus

- Schema 1/2 legacy `ninekey`, absent/null family, explicit family precedence, and invalid family values: pin in `IOSInputMethodSelectionTests` and `IOSConfigurationTests`.
- Schema 3 missing/invalid `inputMethod` or `keyboardLayout`, invalid `shuangpinScheme`, and unknown schema versions: require decode failure without a fallback or rewrite; missing `shuangpinScheme` uses the `.xiaohe` default. Pin in `IOSConfigurationTests` and `AppGroupStoreTests`.
- Nine-key preference while Shuangpin is selected, then restored on return to Full Pinyin: assert in `IOSInputMethodSelectionTests` and Settings UI persistence tests.
- Settings save failure while changing layout: assert no false success and control restoration in `SettingsTests`.
- Simulator paths and internal resource/NOTICE errors: assert they do not appear in Settings summaries in `SettingsTests`, including unavailable-resource cases.

---

### Task 1: Separate Persisted Input Family and Keyboard Layout

**Files:**
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSInputScheme.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSInputMethodSelectionTests.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSConfigurationTests.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/AppGroupStoreTests.swift`

**Interfaces:**
- Add `IOSKeyboardLayout: String, Codable, CaseIterable, Sendable` with `.qwerty26` and `.nineKey`, plus user-facing display names `26 键` and `九宫格`.
- Make `IOSConfiguration.inputMethod` a non-optional persisted `IOSInputMethodFamily`; add persisted `keyboardLayout: IOSKeyboardLayout`.
- Keep `IOSConfiguration.inputScheme: IOSInputScheme` as a computed runtime projection and retain `scheme` as its existing source-compatible alias.
- Add `IOSConfiguration.withKeyboardLayout(_ layout: IOSKeyboardLayout) -> Self`.
- Keep `withInputMethod(_:) throws(IOSConfigurationStoreError) -> Self`; it changes family without clearing the stored layout. `.wubi` remains rejected.
- Keep `withScheme(_:) -> Self`; `.nineKey` maps to Full Pinyin + nine-key, `.quanpin` maps to Full Pinyin + qwerty26, and a Shuangpin scheme selects Shuangpin while retaining layout preference.

- [ ] **Step 1: Write failing configuration tests** for projection, layout retention across Shuangpin, `withScheme` canonical updates, schema 1/2 migration (including absent/null family and explicit-family precedence), and schema 3 canonical round-trip.
- [ ] **Step 2: Run focused tests to establish the red state.**

Run from `apple/ios`: `swift test --filter IOSInputMethodSelectionTests`

Expected: FAIL because `IOSKeyboardLayout` and the separated persisted fields do not exist yet.
- [ ] **Step 3: Write failing schema and store tests** asserting schema v3 writes the canonical input fields `inputMethod`, `keyboardLayout`, and `shuangpinScheme`; missing/invalid family or layout and invalid Shuangpin scheme fail decoding; absent `shuangpinScheme` defaults to `.xiaohe`; unsupported versions fail; a schema 2 `ninekey` config is rewritten as canonical schema v3 on the next successful mutation while unrelated unknown keys remain preserved.
- [ ] **Step 4: Run schema/store tests to establish the red state.**

Run from `apple/ios`: `swift test --filter IOSConfigurationTests` and `swift test --filter AppGroupStoreTests`

Expected: FAIL on the schema version, canonical fields, and migration assertions.
- [ ] **Step 5: Implement the model and decoder/encoder** in `IOSInputScheme.swift` and `IOSConfiguration.swift`. Bump `currentSchemaVersion` to 3; decode schemas 1/2 using existing family precedence and legacy scheme fallback; require valid family/layout fields in schema 3, default only a missing `shuangpinScheme` to `.xiaohe`, and reject unknown enum values; omit `inputScheme` and `scheme` from schema 3 output. Keep scheme catalog values and keys unchanged.
- [ ] **Step 6: Run all focused shared tests.**

Run from `apple/ios`: `swift test --filter IOSInputMethodSelectionTests`, `swift test --filter IOSConfigurationTests`, and `swift test --filter AppGroupStoreTests`

Expected: PASS; schema catalog still reports codes 0–8 and `ninekey`.
- [ ] **Step 7: Commit** as `feat(ios): persist input family and keyboard layout`.

### Task 2: Add the Full-Pinyin Layout Selector

**Files:**
- Modify: `apple/ios/LingxiApp/SettingsCategory.swift`
- Modify: `apple/ios/LingxiApp/SettingsCategoryViewController.swift`
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/LingxiApp/SettingsViewController.swift`
- Test: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`

**Interfaces:**
- Add `SettingsModel.selectKeyboardLayout(_ layout: IOSKeyboardLayout) -> Bool`, saving with `IOSConfiguration.withKeyboardLayout(_:)`.
- Register the stable item ID `keyboardLayout` in `.chineseInput`, immediately after `inputMethod` and before `shuangpinScheme`; its descriptor title is `键盘布局`.
- Render a segmented control with `IOSKeyboardLayout.allCases` display names and accessibility identifier/label `keyboardLayout` / `键盘布局`.

- [ ] **Step 1: Add failing Settings UI tests** for category order/registry, Full-Pinyin visibility, Shuangpin visibility, accessible control identity and labels, selected value after save/reload, and failed-save restoration.
- [ ] **Step 2: Run the Settings test target to establish the red state.**

Run from `apple/ios`:

```bash
xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:LingxiIOSAppTests
```

Expected: FAIL because the item is unregistered and the model has no layout selection method.
- [ ] **Step 3: Add the settings item and handler.** Update `.chineseInput` item order and descriptor; render the layout row from `model.configuration.keyboardLayout`; hide it unless `inputMethod == .quanpin`; handle its segmented change by calling `selectKeyboardLayout`; keep `shuangpinScheme` hidden unless family is Shuangpin. Update existing optional-family consumers in `SettingsCategoryViewController.swift` and `SettingsViewController.swift` to use the persisted family directly.
- [ ] **Step 4: Run the Settings test target and verify persistence/failure behavior.**

Run from `apple/ios`:

```bash
xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:LingxiIOSAppTests
```

Expected: PASS; changing layout persists/reloads, the row is hidden for Shuangpin, and a failed save does not claim success or leave the control on an unsaved value.
- [ ] **Step 5: Commit** as `feat(ios): add keyboard layout setting`.

### Task 3: Shorten Settings Status and Resource Diagnostics

**Files:**
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/LingxiApp/SettingsCategoryViewController.swift`
- Test: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`

**Interfaces:**
- Keep existing status fields as the view model surface; change their content, not ownership or resource-loading behavior.
- Use concise success text such as `已保存` / `设置已读取`; use concise resource summaries such as `官方下载 · 基础词库与领域词库可用 · 学习存储可用 · CEFR 数据未提供`.
- For unavailable resources or license content, report the unavailable state without absolute paths, localized filesystem errors, implementation owner names, or missing NOTICE filenames.

- [ ] **Step 1: Add failing copy tests** for concise save/reload status, resource summary content and absence of absolute paths / `dictionaryInfo owner` / `Rust path=`, and short complete/partial/unavailable NOTICE statuses while preserving actual NOTICE content behind the existing button.
- [ ] **Step 2: Run the Settings test target to establish the red state.**

Run from `apple/ios`:

```bash
xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:LingxiIOSAppTests
```

Expected: FAIL on existing path-heavy dictionary rows and verbose status text.
- [ ] **Step 3: Replace verbose status strings** in `SettingsModel.swift`: shorten input-method/scheme save and reload feedback; remove the repeated next-activation note; replace `resourceMessage`, dictionary owner/update/failure text, and NOTICE loading text with compact state summaries. In `SettingsCategoryViewController.dictionaryDetails()`, remove raw paths, Rust implementation labels, and internal counts; retain the availability facts needed to distinguish missing domain/learning/CEFR resources. Keep the explicit NOTICE action and full license content unchanged.
- [ ] **Step 4: Run the Settings test target and verify summaries do not leak paths or internals.**

Run from `apple/ios`:

```bash
xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:LingxiIOSAppTests
```

Expected: PASS for available, partial, and unavailable resource/license states; no tested visible summary contains a filesystem path or internal owner explanation.
- [ ] **Step 5: Commit** as `fix(ios): simplify settings status copy`.

### Task 4: Verify Keyboard Shortcut Selection Uses Canonical Preferences

**Files:**
- Modify: `apple/ios/Tests/LingxiKeyboardTests/KeyboardLifecycleTests.swift`
- Modify: `apple/ios/Tests/LingxiKeyboardTests/KeyboardTestSupport.swift`
- Verify without changes: `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`

**Interfaces:**
- The existing `LingxiKeyboardViewController.selectScheme(_:)` remains the quick-switch entry and continues to call `IOSConfiguration.withScheme(_:)` for process and shared-store state.
- Extend the test `ScriptedEngine` to record each `setScheme(_:)` call so the integration test can compare runtime and persisted selection.

- [ ] **Step 1: Add a failing keyboard lifecycle test** that selects `.nineKey`, then a Shuangpin scheme through `selectScheme(_:)`; assert the engine receives both runtime schemes, persisted family/layout match each selection, the nine-key preference survives while Shuangpin is active, and reloading the store returns the same canonical state.
- [ ] **Step 2: Run the keyboard lifecycle test to establish the red state.**

Run from `apple/ios`:

```bash
xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:LingxiKeyboardTests/KeyboardLifecycleTests
```

Expected: FAIL until `ScriptedEngine` records schemes and configuration projection is integrated.
- [ ] **Step 3: Update only the test helper if needed and run the lifecycle test.** The production shortcut should require no independent preference state; if it fails, fix it by routing through the canonical `withScheme(_:)` mapping rather than adding a second keyboard-only setting.
- [ ] **Step 4: Run the focused keyboard suite and shared regression tests.**

Run from `apple/ios`:

```bash
xcodebuild test -project LingxiIOS.xcodeproj -scheme LingxiIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' \
  -only-testing:LingxiKeyboardTests
swift test --filter IOSInputMethodSelectionTests
swift test --filter IOSConfigurationTests
```

Expected: PASS; no Rust FFI or engine protocol changes.
- [ ] **Step 5: Commit** as `test(ios): cover keyboard scheme preference sync`.
