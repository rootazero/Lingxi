# Chinese Input Scheme Secondary Selector Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make macOS and iOS settings select 全拼 / 双拼 / 五笔 at the first level, show a specific 双拼 scheme only for 双拼, and keep 五笔 visible but unavailable until its engine exists.

**Architecture:** Keep the existing platform boundaries and runtime scheme values. Add pure two-level selection projections and compatibility-aware configuration fields in the iOS shared configuration and macOS HostSupport configuration, then make each platform’s settings UI consume those projections. The iOS keyboard and macOS host continue to consume the existing runtime scheme keys; both UI layers use their platform’s single persistence/application entry point.

**Tech Stack:** Swift 6.4, UIKit, AppKit, Codable configuration stores, Swift XCTest / Swift Testing as already used by each package, existing Rust FFI scheme ABI.

**Spec:** `docs/superpowers/specs/2026-11-14-chinese-input-scheme-secondary-design.md`

## Global Constraints

- 一级选项固定为“全拼 / 双拼 / 五笔”；五笔本次只显示为“暂未开放”，不可保存为当前运行方案。
- 不实现五笔编码、五笔词库、五笔候选生成或五笔键盘行为。
- 不重写候选窗口、键盘布局、双拼映射表或 Rust 输入引擎。
- 不改变现有双拼方案的协议 key、候选行为和键盘重启生效规则。
- iOS 使用 `IOSConfiguration`；macOS 使用 `LingxiConfiguration`；两端共享用户语义但不跨平台引用 UIKit/AppKit 类型。
- 旧 `inputScheme` 配置必须保留全拼与所有已知双拼方案；未知/不支持值不得静默变成五笔或伪装成已启用的五笔。
- 保留现有工作区的无关未提交修改，不重置、清理或覆盖它们。
- 凭据继续写入 `config.json` 的 `cloudApiKey` 字段，不引入 Keychain 或系统凭据服务。

## Review Focus

- 旧配置只含 `inputScheme` 时，八个已知方案必须映射到等价的一级/二级状态；测试归入 Task 1。
- 用户从双拼切到全拼再切回双拼时，最后一个已验证的双拼子方案必须恢复；测试归入 Task 1。
- 五笔在两个平台都必须可见但不可选、不可写盘，且不能触发全拼 fallback；测试归入 Task 1、Task 2、Task 3。
- macOS 活动宿主应用失败或 FFI setter 失败时，配置和两个控件都必须回到磁盘值；测试归入 Task 3。
- iOS 快捷入口、iOS 中文输入分类页和 macOS 偏好页必须使用同一顺序、文案和协议 key，且无障碍标识稳定；测试归入 Task 2、Task 3。

---

### Task 1: Add two-level selection values and configuration compatibility

**Files:**
- Create: `apple/macos/Sources/HostSupport/InputMethodSelection.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSInputScheme.swift`
- Modify: `apple/ios/Sources/LingxiIOSShared/IOSConfiguration.swift`
- Modify: `apple/macos/Sources/HostSupport/LingxiConfiguration.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesCategories.swift`
- Test: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`
- Test: `apple/ios/Tests/LingxiIOSSharedTests/IOSInputEventTests.swift`
- Test: `apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift`

**Interfaces:**
- Produces `IOSInputMethodFamily: String, Codable, CaseIterable, Sendable` with `.quanpin`, `.shuangpin`, `.wubi`, `displayName`, and `isSelectable`.
- Produces `IOSShuangpinScheme: String, Codable, CaseIterable, Sendable` for `xiaohe`, `ziranma`, `microsoft`, `sogou`, `abc`, `jiajia`, and `ziguang`, with `displayName`, `runtimeScheme: IOSInputScheme`, and `init?(runtimeScheme:)`.
- Adds `IOSConfiguration.inputMethod`, `IOSConfiguration.shuangpinScheme`, `withInputMethod(_:) throws -> IOSConfiguration`, and `withShuangpinScheme(_:) -> IOSConfiguration`. `inputScheme` remains the runtime projection used by existing callers.
- Produces macOS pure values `InputMethodFamily` and `InputShuangpinScheme` in HostSupport, with the same raw values, display names, seven supported double-pinyin entries, and a runtime `inputScheme` projection.
- Adds the corresponding two-level accessors/mutations to `LingxiConfiguration`; legacy `inputScheme` remains readable and writable for existing call sites.
- Adds centralized `SchemeCatalogItem` projections so macOS UI does not parse protocol strings itself.

- [ ] **Step 1: Write failing iOS configuration tests**

  Add tests that assert:
  - each supported `IOSInputScheme` projects to the expected family and, for double pinyin, the expected `IOSShuangpinScheme`;
  - an old JSON object containing `inputScheme: "quanpin"` or each known double-pinyin key loads with equivalent two-level values;
  - a new two-level JSON round trip preserves the selected scheme and existing unknown fields;
  - changing to 全拼 retains the previous double-pinyin sub-scheme for a later return to 双拼;
  - attempting to select `.wubi` throws/returns failure and leaves the previous configuration unchanged;
  - `ninekey` follows the explicitly chosen existing unsupported/legacy path and is covered by a regression assertion.

- [ ] **Step 2: Run the focused iOS tests and verify they fail for the missing two-level API**

  Run from `apple/ios`:

  ```bash
  swift test --filter SettingsTests
  swift test --filter IOSInputEventTests
  ```

  Expected: the new assertions fail because the family/sub-scheme values and new configuration fields do not exist yet; existing unrelated tests should remain diagnosable.

- [ ] **Step 3: Implement iOS selection projections and migration in `IOSInputScheme.swift` and `IOSConfiguration.swift`**

  Add the two enums and keep protocol keys in one mapping. Extend the current configuration schema using its existing migration convention, decode old `inputScheme`/`scheme` aliases centrally, encode the new fields, preserve unknown JSON fields through the existing store path, and keep `withScheme(_:)` as a compatibility wrapper. Reject Wubi at the configuration mutation boundary rather than assigning a fake runtime scheme.

- [ ] **Step 4: Write failing macOS configuration tests**

  Add tests that assert the same family/sub-scheme matrix, legacy `inputScheme` migration, new-field round trip, unknown-field retention, last-double-pinyin retention after switching to 全拼, and rejection/no-write behavior for Wubi. Keep macOS’s existing unknown historical value behavior explicit in the test rather than silently changing it.

- [ ] **Step 5: Run the focused macOS configuration tests and verify they fail**

  Run from `apple/macos`:

  ```bash
  swift test --filter LingxiConfigurationTests
  ```

  Expected: the new two-level assertions fail before the HostSupport implementation is present.

- [ ] **Step 6: Implement macOS HostSupport selection values and configuration decoding/encoding**

  Add `InputMethodSelection.swift` to the HostSupport target’s normal source discovery. Extend `LingxiConfiguration`’s coding keys and custom init/encode path with additive two-level fields while retaining the existing version-1 compatibility behavior. Keep the canonical runtime `inputScheme` projection and make Wubi unavailable to mutation/application code. Map `SchemeCatalogItem` to the HostSupport values without duplicating protocol-key literals in the AppKit controller.

- [ ] **Step 7: Run both configuration test groups and verify they pass**

  Run the iOS and macOS focused commands from the previous steps. Expected: all new migration, round-trip, Wubi, unknown-field, and legacy `ninekey` assertions pass.

### Task 2: Rebuild the iOS settings selectors around the two-level model

**Files:**
- Modify: `apple/ios/LingxiApp/SettingsModel.swift`
- Modify: `apple/ios/LingxiApp/SettingsViewController.swift`
- Modify: `apple/ios/LingxiApp/SettingsCategory.swift`
- Modify: `apple/ios/LingxiApp/SettingsCategoryViewController.swift`
- Test: `apple/ios/Tests/LingxiIOSAppTests/SettingsTests.swift`

**Interfaces:**
- Produces `SettingsModel.selectInputMethod(_:) -> Bool` and `SettingsModel.selectShuangpinScheme(_:) -> Bool`; keep `selectScheme(_:)` for existing runtime/menu callers and route it through the same configuration projection.
- Produces stable iOS control identifiers `settings.inputMethod` and `settings.shuangpinScheme`, plus category item identifiers `inputMethod` and `shuangpinScheme`.
- `SettingsViewController` owns a primary `UISegmentedControl` for the three families and a conditional secondary `UISegmentedControl` for the seven double-pinyin schemes; the Wubi primary segment is disabled and annotated for accessibility.
- `SettingsCategoryViewController` renders the two rows from the same model; the secondary row is absent/hidden for 全拼 and the Wubi row is unavailable.

- [ ] **Step 1: Write failing iOS UI/model tests**

  Extend `SettingsTests.swift` to assert:
  - the shortcut screen exposes exactly the primary order 全拼 / 双拼 / 五笔 and the secondary order of seven double-pinyin schemes;
  - the secondary control is visible only for 双拼;
  - selecting a primary family or secondary scheme persists through `SettingsModel` and refresh/reopen;
  - the Wubi control is disabled and does not change the persisted configuration;
  - the category registry contains `inputMethod` and `shuangpinScheme` rather than the old flat `inputScheme.*` rows;
  - both iOS entry points use stable accessibility identifiers and roll back after a failed save.

- [ ] **Step 2: Run the focused iOS app tests and verify the old flat UI fails the new assertions**

  Run from `apple/ios`:

  ```bash
  swift test --filter SettingsTests
  ```

  Expected: failures identify the existing flat segmented control and flat category rows.

- [ ] **Step 3: Add `SettingsModel` family/sub-scheme selection methods**

  Implement the two methods through the existing `save` closure so runtime-owner persistence, diagnostics, rollback, and success messages remain centralized. Reject Wubi before mutation; selecting a family must preserve the last valid double-pinyin sub-scheme.

- [ ] **Step 4: Replace the iOS shortcut control and refresh logic**

  Replace `schemeControl` with the primary and secondary controls, update layout and labels, dispatch value changes to the new model methods, and refresh selected indexes/visibility from `model.configuration`. Keep export, reload, and existing diagnostics unchanged.

- [ ] **Step 5: Replace flat iOS category rows with two-level rows**

  Update `SettingsCategory.itemIDs`, `SettingsItemDispositionRegistry`, title lookup, row construction, and selection actions. Use the shared iOS selection values for titles and protocol mapping; do not leave a second hard-coded scheme list in the category controller.

- [ ] **Step 6: Run iOS app tests and verify they pass**

  Run `swift test --filter SettingsTests` from `apple/ios`. Expected: all selector, persistence, Wubi-unavailable, rollback, registry, and accessibility assertions pass.

### Task 3: Rebuild the macOS preferences selector around the same semantics

**Files:**
- Modify: `apple/macos/Sources/InputController/PreferencesCategories.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesFieldValues.swift`
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Modify: `apple/macos/Sources/InputController/InputController+Cloud.swift` only if the new selection value needs an application-boundary adjustment
- Test: `apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift`
- Test: `apple/macos/Tests/TrackBTests/PreferencesBindingTests.swift`
- Test: `apple/macos/Tests/TrackBTests/PreferencesSidebarTests.swift`
- Test: `apple/macos/Tests/TrackBTests/InputControllerApplySettingsTests.swift`
- Test: `apple/macos/Tests/TrackBTests/SettingsEndToEndTests.swift`

**Interfaces:**
- `PreferencesFieldSnapshot` exposes `inputMethod` and `shuangpinScheme` alongside the compatibility `inputScheme` projection.
- `PreferencesWindowController` owns `inputMethodPopup` and `shuangpinSchemePopup`; `schemePopup` is removed or retained only as a private compatibility alias if tests or construction code require it.
- `PreferencesWindowController.schemePopupItems()` becomes a pure seven-scheme secondary catalog; add pure primary catalog helpers for tests.
- Selection handlers keep `InputController.applySettings(scheme:jianpin:)` as the only host application entry; Wubi never reaches `schemeCode(for:)`.

- [ ] **Step 1: Write failing macOS binding and sidebar tests**

  Assert that the snapshot exposes the expected family/sub-scheme, the Chinese Input category contains only the two-level rows plus existing input settings, the primary and secondary catalogs have the same order as iOS, Wubi is visible but disabled, and unknown/legacy values are displayed according to the configuration contract without being rewritten.

- [ ] **Step 2: Run focused macOS UI-model tests and verify the flat selector fails**

  Run from `apple/macos`:

  ```bash
  swift test --filter PreferencesBindingTests
  swift test --filter PreferencesSidebarTests
  ```

  Expected: new assertions fail against the current single popup and eight flat category entries.

- [ ] **Step 3: Update macOS catalog, category, and snapshot projections**

  Replace the flat category IDs, add the primary/secondary descriptors and titles, and make `PreferencesFieldSnapshot` derive both values from `LingxiConfiguration`. Keep all unrelated preferences and existing unavailable-item semantics unchanged.

- [ ] **Step 4: Replace the AppKit controls and refresh/apply flow**

  Build the two popup rows in `makeInputSettingsStack()`, populate stable accessibility identifiers, show/hide the secondary popup based on the primary value, and track pending family/sub-scheme values. `applyInputSettings(_:)` must derive an existing runtime scheme, reject Wubi before persistence, call the existing controller/static persistence path, then refresh both controls. Any error must refresh from disk and report through the existing status label.

- [ ] **Step 5: Verify host application and rollback behavior**

  Extend `InputControllerApplySettingsTests` and `SettingsEndToEndTests` to cover double-pinyin application, full-pinyin switching, Wubi no-op/rejection, FFI failure rollback, and no-active-controller persistence. Run:

  ```bash
  swift test --filter InputControllerApplySettingsTests
  swift test --filter SettingsEndToEndTests
  ```

  Expected: the existing host application contract remains intact and all two-level scenarios pass.

- [ ] **Step 6: Run the complete focused macOS test set**

  Run from `apple/macos`:

  ```bash
  swift test --filter LingxiConfigurationTests
  swift test --filter PreferencesBindingTests
  swift test --filter PreferencesSidebarTests
  swift test --filter InputControllerApplySettingsTests
  swift test --filter SettingsEndToEndTests
  ```

  Expected: all configuration, binding, sidebar, application, and end-to-end tests pass.

### Task 4: Cross-platform verification and cleanup review

**Files:**
- Modify: only files identified by Tasks 1–3 if test failures require a correction
- Test: existing iOS and macOS test targets
- Verify: `docs/superpowers/specs/2026-11-14-chinese-input-scheme-secondary-design.md`

**Interfaces:**
- Consumes the completed iOS and macOS two-level configuration/UI behavior.
- Produces a verified implementation with unchanged unrelated worktree files and an updated design status if needed.

- [ ] **Step 1: Run all focused iOS and macOS tests from a clean package context**

  Run the commands in Tasks 1–3 from their package directories, not repository root. Expected: all focused tests pass without changing the unrelated dirty files listed in the session context.

- [ ] **Step 2: Run the repository canonical check**

  From `/Volumes/TBU/Workspace/Lingxi`, run:

  ```bash
  bun run check
  ```

  Expected: the repository check passes, or any pre-existing/unrelated failure is recorded with its exact path and message.

- [ ] **Step 3: Inspect the final diff and verify scope**

  Run `git diff --check`, inspect `git status --short`, and verify that only the approved design/plan and input-scheme implementation/test files changed. Confirm no Wubi runtime code, no Keychain code, no generated client edits, and no unrelated dirty files were modified.

- [ ] **Step 4: Commit the completed feature**

  Use a conventional commit message such as:

  ```bash
  git add docs/superpowers/specs/2026-11-14-chinese-input-scheme-secondary-design.md docs/superpowers/plans/2026-11-14-chinese-input-scheme-secondary.md apple/ios apple/macos
  git commit -m "feat(apple): add two-level input scheme settings"
  ```

  Do not include unrelated pre-existing modifications in the commit.
