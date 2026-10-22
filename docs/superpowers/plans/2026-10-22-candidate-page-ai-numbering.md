# 候选页数量与 AI 候选数字键 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 macOS 输入法的 page size 收敛为 5–8（默认 8），并把最多两个 L2 AI 补充候选纳入统一的 1–9/0 数字键、鼠标、Tab/行导航和 AX 选择身份，同时把 AI 星标移到右上角并缩小。

**Architecture:** 保持 L1 与 L2 的选择身份域分离。`VisibleCandidateSnapshot` 继续负责 L1 / promotion payload 的 freshness 校验，`CandidatePanelController` 负责把当前实际绘制的首行 L1 与已绘制 L2 supplement 组成统一的 visible slot 序列，并为数字键、绘制、命中和 AX 提供同一映射。配置层显式使用 `[5, 6, 7, 8]`，不再依赖 popup 的 `index + 1` 假设；展开态继续保留现有多行浏览，数字键只针对当前统一前十个位置。

**Tech Stack:** Swift 6.4, Swift Package Manager, AppKit, XCTest, existing Rust FFI bridge.

**Spec:** `docs/superpowers/specs/2026-10-22-candidate-page-ai-numbering-design.md`

## Global Constraints

- page size UI / persisted configuration / host installed-bundle normalization must accept only `5...8`; default is `8`.
- Old page size values `1...4` normalize to `5`, and `9...45` normalize to `8`; final values must always be in `5...8`.
- `l2ReplacementSlots` remains an independent `1...2` setting and must not be changed by page-size work.
- L1 candidates keep priority and remain selectable when AI is disabled, offline, stale, or unavailable.
- L2 selection must continue to use token/generation/stamp or promotion stable identity; no text reverse lookup and no L1 index fallback.
- AI supplements must not silently disappear because the existing width cap is reached; layout may place them in a following AI row when needed.
- AI supplement markers use a smaller upper-right star and do not reserve leading text width.
- No new dependency, protocol change, Keychain change, or L2 request/prompt change.
- Work in a separate git worktree and merge the verified branch into `main`; do not push remote changes.

## Review Focus

- Old persisted `page_size` values and missing fields must normalize into the new range without changing `l2ReplacementSlots`; test in Task 1.
- Key code `0` must select the tenth visible slot while Shift/CapsLock/text-symbol/no-composition paths remain passthrough; test in Task 2.
- A page with 5 or 8 L1 candidates plus zero, one, or two L2 candidates must map numbers to the actual visible payload domain, including a split AI row; test in Task 3.
- A stale or hidden L2 supplement payload must be rejected by the same freshness checks as mouse/AX; test in Task 3.
- Narrow-screen geometry must retain L1 cells and keep AI candidates selectable/visible in a following row; test in Task 4.

---

### Task 1: Constrain page-size configuration and preferences binding

**Files:**
- Modify: `apple/macos/Sources/HostSupport/LingxiConfiguration.swift` page-size constants, decoding, and `normalizedPageSize(_:)`.
- Modify: `apple/macos/Sources/RustHostBridge/HostConfig.swift` `installedBundle(...)` defaults, comments, and clamping.
- Modify: `apple/macos/Sources/InputController/PreferencesWindowController.swift` `refreshGeneralControls()`, `pageSizeChanged(_:)`, popup titles, and hint text.
- Test: `apple/macos/Tests/HostSupportTests/LingxiConfigurationTests.swift` and `apple/macos/Tests/TrackBTests/PreferencesSidebarTests.swift` / `PreferencesBindingTests.swift`.
- Test: `apple/macos/Tests/BridgeTests/HostConfigSchemeTests.swift`.

**Interfaces:**
- Produces `LingxiConfiguration.defaultPageSize == 8`, `LingxiConfiguration.pageSizeRange == 5...8`, and `LingxiConfiguration.pageSizeOptions == [5, 6, 7, 8]` (or an equivalent explicit ordered value collection used by both popup read and write).
- `LingxiConfiguration.normalizedPageSize(_:) -> Int` returns 5 for values below 5, 8 for values above 8, and the input for 5...8.
- `PreferencesWindowController` maps popup index through the explicit page-size options in both directions.

- [ ] **Step 1: Write failing tests** for default 8, exact range/options, old values `0`, `1`, `4`, `9`, `45`, `46`, `99`, valid values `5...8`, JSON decode of missing/legacy page size, and popup index/value mapping.
- [ ] **Step 2: Run the focused configuration tests** with `swift test --package-path apple/macos --filter LingxiConfiguration` and the relevant preferences/host-config filters; confirm failure against current 1...45 behavior.
- [ ] **Step 3: Implement the constants, normalization, host clamp, and explicit popup mapping** without touching L2 tail-slot defaults or wire keys.
- [ ] **Step 4: Run the focused tests again** and confirm all page-size assertions pass.
- [ ] **Step 5: Commit** with `git add apple/macos/Sources/HostSupport/LingxiConfiguration.swift apple/macos/Sources/RustHostBridge/HostConfig.swift apple/macos/Sources/InputController/PreferencesWindowController.swift apple/macos/Tests/HostSupportTests apple/macos/Tests/TrackBTests apple/macos/Tests/BridgeTests && git commit -m "feat: constrain candidate page size"`.

### Task 2: Add the tenth numeric key and preserve modifier behavior

**Files:**
- Modify: `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift` candidate key table and comments.
- Modify: `apple/macos/Sources/HostSupport/SemanticEvent.swift` comments only if the slot contract needs to document `0` as slot 9.
- Test: `apple/macos/Tests/KeyEventNormalizerTests/KeyEventNormalizerTests.swift` and `apple/macos/Tests/NavigationTests/CandidateNavigationTests.swift`.

**Interfaces:**
- `KeyEventNormalizer` continues emitting `.candidateSlot(slot: UInt8, nowMs: UInt64)`, with key codes `1...9` mapping to slots `0...8` and key code `0` mapping to slot `9`.
- Existing guards for `hasComposition`, shifted text symbols, and `textModifiers` remain authoritative.

- [ ] **Step 1: Add failing tests** for key code 29 / character `"0"` mapping to slot 9, and for Shift+0, CapsLock+0, no composition, and shifted symbol cases remaining passthrough.
- [ ] **Step 2: Run `swift test --package-path apple/macos --filter KeyEventNormalizerTests`** and verify the new 0-key test fails while existing 1–9 behavior remains green.
- [ ] **Step 3: Extend `candidateKeys` to include 0** and update the slot-range comments; do not change non-numeric text input routing.
- [ ] **Step 4: Re-run the focused normalizer and navigation tests** and confirm slot 9 is emitted only for the allowed unmodified composition path.
- [ ] **Step 5: Commit** with `git add apple/macos/Sources/KeyEventNormalizer apple/macos/Sources/HostSupport/SemanticEvent.swift apple/macos/Tests/KeyEventNormalizerTests apple/macos/Tests/NavigationTests/CandidateNavigationTests.swift && git commit -m "feat: map zero key to tenth candidate slot"`.

### Task 3: Create one visible slot mapping for L1 and L2 selection

**Files:**
- Modify: `apple/macos/Sources/HostSupport/CandidateSelectionPayload.swift` slot validation only where needed for a 0...9 L1 visible row; preserve existing per-row L1 semantics for non-unified callers.
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` add a panel-level visible-slot payload/label mapping that combines the current top-row L1 cells and actually laid-out L2 supplements; update supplement focus helpers and dispatch validation.
- Modify: `apple/macos/Sources/InputController/InputController.swift` route `.candidateSlot` through the panel-level unified mapping and keep normal L1 `VisibleCandidateSnapshot` behavior for frames without a panel mapping.
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` add explicit optional number labels/slot metadata for `CandidateSupplementCell` or `CandidatePanelLayout`, preserving hit-test indices and L2 supplement indices.
- Test: `apple/macos/Tests/NavigationTests/CandidateSelectionTests.swift`, `apple/macos/Tests/PanelGeometryTests/L2SelectionPanelTests.swift`, `apple/macos/Tests/PanelGeometryTests/PerRowNumberingTests.swift`, and a new focused test file if the existing fixtures cannot express mixed L1/L2 slots.

**Interfaces:**
- Add a panel-level API with an exact contract equivalent to `CandidatePanelController.visibleSelectionPayload(forSlot slot: UInt8) -> CandidateSelectionPayload?`: slot 0...9 resolves the current visible sequence; L1 entries use `visibleSnapshot.payload(forAbsolute:)`, L2 entries use `l2SelectionPayload(at:)`, and absent/hidden/stale entries return `nil`.
- Add a matching label API or layout property equivalent to `CandidatePanelLayout.numberLabel(forSupplementIndex:) -> String?`, returning the visible key label (`"1"..."9"`, `"0"`) for the actual L2 cell and `nil` when the cell is not in the unified sequence.
- The unified sequence is current top-row L1 absolute indices followed by actually laid-out L2 supplement indices. In collapsed page size 8, AI labels are 9 and 0; with fewer L1 items they immediately follow the actual L1 count.

- [ ] **Step 1: Write failing tests** for the sequence `[L1...] + [L2...]` with page-size-like L1 counts 5 and 8, zero/one/two L2 items, and for payload targets (`.l1` versus `.l2`) and labels.
- [ ] **Step 2: Add failing stale/visibility tests** proving a hidden supplement, old generation, missing stamp, duplicate token, or post-hide slot returns `nil` and does not call the selection callback.
- [ ] **Step 3: Run the focused selection/panel tests** and confirm the current implementation fails because L2 supplements have no slot mapping and `payload(forSlot:)` rejects slot 9.
- [ ] **Step 4: Implement the unified mapping** in the panel layer. Keep identity validation in `VisibleCandidateSnapshot` and `l2SelectionPayload(at:)`; do not convert L2 token IDs into L1 indices. Make `InputController.handleCandidateAction(_:nowMs:client:)` call the new API before any L1 fallback.
- [ ] **Step 5: Update Tab/L2 focus bookkeeping** to derive its count from the actual visible supplement payloads and preserve the existing L1-to-L2 focus transition semantics.
- [ ] **Step 6: Run the focused tests** and confirm mouse, AX, Tab, and numeric selection all resolve the same payload for a visible L2 candidate.
- [ ] **Step 7: Commit** with `git add apple/macos/Sources/HostSupport/CandidateSelectionPayload.swift apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift apple/macos/Sources/InputController/InputController.swift apple/macos/Tests/NavigationTests apple/macos/Tests/PanelGeometryTests && git commit -m "feat: unify candidate number selection"`.

### Task 4: Render numbers for AI candidates and move the star to the upper-right

**Files:**
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift` supplement measurement, layout append logic, `drawSupplement(_:)`, supplement accessibility labels, and any promotion/supplement geometry helpers.
- Modify: `apple/macos/Sources/CandidatePanelController/CorrectionAccent.swift` only if a reusable small upper-right star geometry is needed; do not alter correction leading geometry.
- Test: `apple/macos/Tests/PanelGeometryTests/CandidateAccentTests.swift`, `CorrectionAccentTests.swift`, `L2SelectionPanelTests.swift`, `CollapsedPanelVisualTests.swift`, and a focused layout test for split AI rows.

**Interfaces:**
- Supplement cells retain their independent `index`, `text`, frame, and L2 payload identity; their displayed number comes from the unified layout mapping rather than from `index + 1`.
- Add a small-star geometry helper equivalent to `CandidateListView.supplementStarRect(for:) -> CGRect?`, placing the star within the cell’s upper-right corner and sizing it below `CorrectionAccent.sideLength(for:)`.
- `drawSupplement(_:)` draws the number at the normal number column, draws text from the normal text origin, and draws the small star in the upper-right without leading reservation. AX labels include the same number for the same supplement.

- [ ] **Step 1: Write failing geometry tests** asserting the supplement number labels for 9/0, star rect upper-right placement, star size below the current correction star, no leading reservation, and no text/star overlap.
- [ ] **Step 2: Add failing narrow-width tests** asserting both AI supplements remain represented by layout cells, with the second supplement placed in a following AI row when the first row cannot fit both.
- [ ] **Step 3: Run the focused panel geometry tests** and confirm current leading-star geometry and unnumbered supplements fail the new assertions.
- [ ] **Step 4: Implement supplement layout retention and rendering**. Preserve L1 cell frames and existing correction/promotion marker behavior. Use the existing panel width/screen constraints but return a following AI row for remaining supplements rather than silently dropping them.
- [ ] **Step 5: Update AX labels and hit testing** from the same supplement cell metadata; ensure the displayed number, mouse hit cell, AX frame, and payload all refer to the same L2 index.
- [ ] **Step 6: Run the focused geometry and selection tests** and confirm full-width and narrow-width cases pass.
- [ ] **Step 7: Commit** with `git add apple/macos/Sources/CandidatePanelController apple/macos/Tests/PanelGeometryTests && git commit -m "feat: refine AI candidate markers"`.

### Task 5: Integrate, verify, review, and merge

**Files:**
- Modify: only files required by failing integration tests or compiler diagnostics discovered after Tasks 1–4.
- Test: all affected Swift package tests; Rust checks required by repository guidance.

**Interfaces:**
- Product behavior is complete when configuration, keyboard normalization, panel mapping, mouse/AX, Tab, and stale identity checks use the contracts from Tasks 1–4.

- [ ] **Step 1: Run `git diff --check` and inspect `git status --short`** in the isolated worktree.
- [ ] **Step 2: Run focused Swift tests** for `LingxiConfiguration`, `Preferences`, `KeyEventNormalizer`, `CandidateSelection`, `L2SelectionPanel`, `PerRowNumbering`, `CandidateAccent`, `CorrectionAccent`, and collapsed/expanded panel tests.
- [ ] **Step 3: Run the full macOS package test suite** with `swift test --package-path apple/macos`; if the Rust archive is required, build it using the repository’s documented command and rerun with the resulting `LINGXI_FFI_ARCHIVE`.
- [ ] **Step 4: Run project Rust checks** from repository root: `cargo fmt --check`, `cargo check`, `cargo clippy`, and `cargo test` as applicable to the current checkout; report any pre-existing failures separately.
- [ ] **Step 5: Dispatch an independent code reviewer** against the final worktree diff, with special focus on L1/L2 identity separation, page-size migration, numeric 0 modifiers, and narrow-screen supplement retention.
- [ ] **Step 6: Fix every confirmed review finding**, rerun the affected tests and `git diff --check`, then commit the fixes.
- [ ] **Step 7: Verify the main worktree has no unauthorized changes** and merge the feature branch into `main` with `git merge --no-ff <feature-branch>`.
- [ ] **Step 8: Run post-merge verification** on `main` and report exact command results, residual risks, and any real-device input-method checks not performed.

## Self-review

- **Spec coverage:** Configuration range/default/migration is Task 1; key 0 is Task 2; unified identity and AI numeric selection is Task 3; visual star/number/layout behavior is Task 4; full verification and merge is Task 5. The approved design’s L1 independence, L2 identity preservation, and no new dependencies are global constraints.
- **Step scan:** Each task separates failing tests, implementation, focused verification, and commit. The new panel API, layout label API, and star helper are named before dependent tasks use them.
- **Type consistency:** `CandidateSelectionPayload` remains the payload type across L1/L2; `visibleSelectionPayload(forSlot:)` returns the same type used by `selectCandidate`; supplement labels are derived from layout supplement indices, not from a new identity domain.
- **Review focus:** Each of the five high-risk input classes has a named test owner in Tasks 1–4.
- **Proportion:** The plan records exact files, contracts, test names/behaviors, and commands without prescribing implementation bodies that the existing architecture already determines.
