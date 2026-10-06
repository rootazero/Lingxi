# macOS Track A 候选窗布局与快捷键实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 macOS Track A 候选窗改为默认横排、固定宽度动态容纳候选，支持一行/五行展开、横竖布局配置和 Tab 高亮导航，并完成真实 macOS 验收矩阵。

**Architecture:** Rust 继续提供最多 45 项候选、绝对下标、高亮、generation 和分页；Swift 以 `CandidateLayoutPreferences`、纯布局计算和 `CandidatePanelController` 的局部视口负责 macOS 排版。`[`/`]` 是 Swift 宿主私有布局事件，Tab 复用现有 Rust `moveSelection`，不提交文本。

**Tech Stack:** Swift 6、AppKit、InputMethodKit、SwiftPM XCTest、Rust workspace/Cargo FFI、确定性 bundle packaging script。

**Spec:** `docs/superpowers/specs/2026-10-07-macos-track-a-candidate-panel-design.md`

## Global Constraints

- 最低平台为 macOS 26+；Swift 6 严格并发。
- 不使用 SwiftUI、第三方 UI 依赖、`@unchecked Sendable`、`fatalError`、`try!` 或 `as!`。
- Rust 不调用 Apple API、网络、时钟、线程或 timer；Rust 不知道 macOS 排版类型。
- `UserDefaults` 配置 key 必须是 `com.lingxi.inputmethod.candidateOrientation` 与 `com.lingxi.inputmethod.candidateHorizontalWidth`。
- 默认方向为 `horizontal`，默认宽度为 420 logical points，读取宽度限制到 `280...800`。
- 候选窗口上限为 45；横排收起 1 行、展开最多 5 行；竖排最多 9 行。
- Rust 保持候选绝对下标和 generation 的唯一真相；Swift 不重排候选。
- 任何真实验收缺少输入事件或系统状态证据时保持未完成，禁止 mock 截图。
- Cargo 命令前逐条检查约 4 GiB 资源门槛并串行执行；不足时按用户授权只清理系统页缓存后复查，不删除项目、词库或构建文件。
- 代码操作只在 `/Volumes/TBU/Workspace/Lingxi-macos-track-a-design`，不修改 main worktree。

## Review Focus

- 长候选超过内容区时既要保持固定面板宽度，也要保留可点击的绝对下标：由 Task 1 的截断/命中测试覆盖。
- Tab 到达当前 FFI 窗口边界时不能提交或丢失高亮：由 Task 2 的语义测试和 Task 4 的 frame/视口测试覆盖。
- `[`/`]` 必须只在有组成且横排时消费，竖排和无组成必须交还应用：由 Task 2 的归一化测试和 Task 3 的路由测试覆盖。
- 非法、NaN、无穷和越界 `UserDefaults` 不能改变 Rust 状态或使面板崩溃：由 Task 1 的配置测试覆盖。
- 多显示器、全屏 Space、显示器消失和浅深色切换不能让面板越界或丢失会话：由 Task 4 的几何测试和 Task 5 的真实矩阵覆盖。

---

### Task 1: 候选布局配置与纯布局计算

**Files:**
- Create: `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift`
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` only if shared placement helpers need extraction
- Create: `apple/macos/Tests/PanelGeometryTests/CandidateLayoutTests.swift`
- Create: `apple/macos/Tests/PanelGeometryTests/CandidateLayoutPreferencesTests.swift`

**Interfaces:**
- Produces `public enum CandidateOrientation: String, Sendable` with `.horizontal` and `.vertical`.
- Produces `public struct CandidateLayoutPreferences: Equatable, Sendable` with `orientation`, `horizontalWidth`, `init(orientation:horizontalWidth:)`, and `init(defaults: UserDefaults = .standard)`; its initializer clamps width to `280...800` and invalid orientation to `.horizontal`.
- Produces `public struct CandidateLayoutItem: Equatable, Sendable` containing `absoluteIndex: UInt32`, `text: String`, and measured `width: Double`.
- Produces `public enum CandidateLayoutEngine` with pure functions `horizontalRows(items:availableWidth:rowLimit:spacing:) -> [[UInt32]]` and `verticalWindow(items:start:limit:) -> [UInt32]`.

- [ ] **Step 1: Write failing configuration tests**

  Add tests for the exact defaults, both legal orientation values, invalid orientation fallback, width clamp at 280 and 800, NaN/infinity fallback, and isolated `UserDefaults` suites. Assert that reading preferences does not mutate Rust bridge configuration.

- [ ] **Step 2: Run the focused tests and verify they fail**

  Run: `swift test --package-path apple/macos --filter CandidateLayoutPreferencesTests`

  Expected: FAIL because `CandidateLayoutPreferences` does not exist.

- [ ] **Step 3: Implement `CandidateLayoutPreferences`**

  Keep `UserDefaults` access in the initializer only. Store the normalized result as value-type `Double`/enum properties so layout code does not read global defaults during drawing.

- [ ] **Step 4: Write failing layout tests**

  Assert that short items pack in order until `availableWidth`, long items reduce the count in a row, `rowLimit == 1` produces one row, `rowLimit == 5` produces at most five rows, and every item appears at most once with its original `absoluteIndex`. Assert vertical windows are contiguous and clamped.

- [ ] **Step 5: Run the focused layout tests and verify they fail**

  Run: `swift test --package-path apple/macos --filter CandidateLayoutTests`

  Expected: FAIL because the pure layout functions do not exist.

- [ ] **Step 6: Implement `CandidateLayoutEngine`**

  Use measured item widths plus spacing; stop adding items before a row exceeds the available width. Do not sort, merge, or regenerate items. Leave text measurement and AppKit truncation to Task 4.

- [ ] **Step 7: Run Task 1 tests and commit**

  Run: `swift test --package-path apple/macos --filter 'CandidateLayout|CandidateLayoutPreferences'`

  Expected: PASS. Commit with `feat(apple/macos): add candidate layout model`.

### Task 2: Semantic events and complete key normalization

**Files:**
- Modify: `apple/macos/Sources/HostSupport/SemanticEvent.swift`
- Modify: `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`
- Modify: `apple/macos/Tests/KeyEventNormalizerTests/KeyEventNormalizerTests.swift`

**Interfaces:**
- Add host-private `SemanticEvent.candidateCollapse` and `SemanticEvent.candidateExpand`; neither case may be accepted by the FFI encoder.
- Extend `KeyCode` with Tab (`48`), right bracket (`30`) and left bracket (`33`) mappings.
- Preserve existing `.moveSelection(delta:nowMs:)` for Tab and existing passthrough modifier policy.

- [ ] **Step 1: Add failing normalization tests**

  Add exact assertions for: composition + unmodified Tab → `.moveSelection(delta: 1, nowMs:)`; no composition + Tab → `.passthrough`; composition + `[`/`]` → private events; no composition, vertical-independent normalizer input, Shift/CapsLock, Cmd/Ctrl/Option/Fn and Shift+Tab → `.passthrough` where applicable. Keep existing Space, Enter, Backspace, arrows, page keys and numeric tests unchanged.

- [ ] **Step 2: Run the focused tests and verify they fail**

  Run: `swift test --package-path apple/macos --filter KeyEventNormalizerTests`

  Expected: FAIL because the new private event cases and key mappings do not exist.

- [ ] **Step 3: Implement the event cases and normalizer rules**

  Evaluate navigation before handed-back modifiers as the existing code does. Only no-modifier composition input can produce the new events. Do not add bracket or Tab handling to Rust.

- [ ] **Step 4: Run the complete normalizer suite and commit**

  Run: `swift test --package-path apple/macos --filter KeyEventNormalizerTests`

  Expected: PASS with all existing and new cases. Commit with `feat(apple/macos): normalize candidate panel shortcuts`.

### Task 3: Host routing and 45-item FFI window

**Files:**
- Modify: `apple/macos/Sources/RustHostBridge/HostConfig.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift`
- Modify: `apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift` only to reject private events defensively if a caller bypasses `InputController`
- Modify: `apple/macos/Tests/BridgeTests/BridgeTests.swift`
- Modify: `apple/macos/Tests/HostSupportTests/HostSupportTests.swift` or add the existing target's focused routing fixture

**Interfaces:**
- `HostConfig.installedBundle(bundle:)` keeps dictionary precedence and changes the production default `pageSize` from 9 to `45`.
- `InputController` handles `candidateCollapse` and `candidateExpand` on the main-actor panel path and never calls `RustHostBridge.process` for either event.
- Existing `.moveSelection(delta:nowMs:)` continues through `RustHostBridge.process` and `FrameGate`.

- [ ] **Step 1: Add failing bridge/config tests**

  Assert `HostConfig.installedBundle` returns `pageSize == 45` while preserving downloaded `base.lx` precedence and bundled `seed.lx` fallback. Add a fake bridge test proving Tab reaches `moveSelection`, while private layout events produce no bridge call. Add a regression assertion that private events cannot be encoded as a valid `LxEvent`.

- [ ] **Step 2: Run focused tests and verify the new assertions fail**

  Run: `swift test --package-path apple/macos --filter 'BridgeTests|HostSupportTests'`

  Expected: FAIL on the old page size and missing private-event routing.

- [ ] **Step 3: Implement page size and host routing**

  Update only the Swift host configuration and routing boundary. The FFI ABI and Rust engine page semantics remain unchanged; `page_size == 45` is already within the Rust `1...64` validation range. Private events must be consumed or returned to the target application before bridge processing.

- [ ] **Step 4: Run focused tests and commit**

  Run: `swift test --package-path apple/macos --filter 'BridgeTests|HostSupportTests'`

  Expected: PASS. Commit with `fix(apple/macos): route candidate layout events in host`.

### Task 4: Render horizontal/vertical panel and local candidate viewport

**Files:**
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift` to connect `handlePanelDirective(_:)` to the panel state machine
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift` if fixed-width placement needs a focused helper
- Modify: `apple/macos/Tests/PanelGeometryTests/PanelGeometryTests.swift`
- Modify: `apple/macos/Tests/PanelGeometryTests/CandidateLayoutTests.swift`
- Modify: `docs/eval/macos-track-a/README.md` only after real screenshots are collected in Task 5

**Interfaces:**
- `CandidatePanelController` owns `CandidateLayoutPreferences` and an `expanded` state; add `collapseCandidates()` and `expandCandidates()` as main-actor methods.
- `CandidateListView` consumes `FrameSnapshot` and computes horizontal/vertical cell frames from `CandidateLayoutEngine`; its click and AX paths report `CandidateClick.absoluteIndex(row:windowStart:nowMs:)`-equivalent absolute indices.
- `hide()` resets expanded state; ordinary `update(frame:)` preserves it; a new composition begins collapsed.

- [ ] **Step 1: Add failing panel tests**

  Add pure assertions for fixed horizontal width, one-row collapse, five-row expansion, dynamic short/long candidate counts, vertical nine-row viewport, local viewport following an absolute highlight, absolute click indices after wrapping, and geometry clamping below/above a cursor on a small or secondary display.

- [ ] **Step 2: Run panel tests and verify the new layout assertions fail**

  Run: `swift test --package-path apple/macos --filter 'PanelGeometryTests|CandidateLayoutTests'`

  Expected: FAIL against the current single-column `CandidateListView`.

- [ ] **Step 3: Implement the panel layout**

  Replace the single-column size/draw loop with a layout pass that measures candidate text, calls `CandidateLayoutEngine`, and draws each returned cell. Use a fixed horizontal panel width, AppKit text truncation for a single over-wide item, and the existing `CandidateTheme`. Keep `NSPanel` nonactivating and preserve `.canJoinAllSpaces`, `.fullScreenAuxiliary`, and target-screen `visibleFrame` placement.

- [ ] **Step 4: Implement expand/collapse lifecycle and host routing**

  Wire `collapseCandidates()` and `expandCandidates()` to redraw and resize without changing the frame or Rust state. Update `InputController.handlePanelDirective(_:)` in this task: consume collapse only when the current orientation is horizontal and the panel is expanded; consume expand only when horizontal and collapsed; return the event to the client for vertical mode or when no state change is possible. Neither directive may call `RustHostBridge.process`. Ensure `update(frame:)` preserves expansion and `hide()`/Escape/Space/Enter/composition end/client switch resets it. Keep candidate click, AX labels, highlight and absolute index behavior intact.

  Add routing/lifecycle coverage for both consume conditions, vertical/no-op passthrough, reset triggers, and the guarantee that neither directive invokes the bridge.

- [ ] **Step 5: Run Swift tests and commit**

  Run: `swift test --package-path apple/macos`

  Expected: all suites pass, including existing 83-test baseline plus the new layout and shortcut coverage. Commit with `feat(apple/macos): render configurable candidate layouts`.

### Task 5: Build, install, and complete real Track A acceptance

**Files:**
- Modify: `docs/eval/macos-track-a/README.md`
- Create: `docs/eval/macos-track-a/candidate-layout/` screenshots and metadata only from real macOS captures
- Modify: `.superpowers/sdd/2026-10-06-macos-track-a-host-implementation/task-5-report.md`
- Modify: `.superpowers/sdd/2026-10-06-macos-track-a-host-implementation/progress.md`

**Interfaces:**
- Uses the packaged `seed.lx` fallback and locally installed Rime-derived `base.lx` precedence already documented by the dictionary fix.
- Uses the build script at `apple/macos/Scripts/build-input-method.sh`; no mock bundle or mock screenshots.

- [ ] **Step 1: Run Rust gates after the resource check**

  Check the approved reclaimable-memory estimate immediately before each Cargo command. Run serially:

  ```sh
  cargo test --workspace --manifest-path core/Cargo.toml
  cargo build -p ffi --release --manifest-path core/Cargo.toml
  ```

  Expected: both commands pass without changing Rust source.

- [ ] **Step 2: Run Swift gates and packaging checks**

  ```sh
  swift test --package-path apple/macos
  swift build --package-path apple/macos -c release
  bash -n apple/macos/Scripts/build-input-method.sh
  bash apple/macos/Scripts/build-input-method.sh --install
  git diff --check
  ```

  Expected: tests pass, release executable and bundle are built, `Contents/Resources/seed.lx` and its NOTICE are packaged, and the installed bundle is signed and launchable.

- [ ] **Step 3: Verify TIS activation in the real session**

  After activating Lingxi in System Settings or refreshing the login session, record `TISCreateInputSourceList(nil, false)` and `TISCopyCurrentKeyboardInputSource`. If the session cannot refresh, record the exact external blocker and keep acceptance incomplete.

- [ ] **Step 4: Execute the real application matrix**

  In TextEdit, Terminal, Xcode and a browser, verify full pinyin input, marked text, number selection 1–9, Space, Enter, Backspace, Escape, arrows, PageUp/PageDown, Tab, `[` collapse, `]` expansion, and long/short candidate packing. Repeat in full-screen Space, multiple Spaces, multiple displays/HiDPI, light/dark appearance and secure input.

- [ ] **Step 5: Capture and register evidence**

  Capture Retina PNGs for each supported matrix cell. Record macOS version, display resolution/scale, application, input text, orientation, expansion state and capture time. Confirm the screenshot belongs to Lingxi by selecting the exact Lingxi TIS after the target application is active; do not attribute SCIM screenshots to Lingxi.

- [ ] **Step 6: Update report and commit**

  Update the README, Task 5 report and progress file with passed, skipped and externally blocked cases. Mark Task #19 complete only if real input and screenshot requirements all pass. Commit with `test(apple/macos): verify candidate layout matrix`.

## Self-review

- Spec coverage: configuration and defaults are covered by Task 1; event semantics by Task 2; 45-item host window and FFI boundary by Task 3; rendering, viewport, geometry, AX and lifecycle by Task 4; all real matrix and evidence requirements by Task 5.
- Step scan: each task separates failing test, failure confirmation, minimal implementation, passing verification and commit; no task relies on an undefined subsystem.
- Type consistency: Task 1's `CandidateOrientation`, `CandidateLayoutPreferences`, `CandidateLayoutItem` and `CandidateLayoutEngine` are the only layout interfaces used by Task 4; Task 2's private `SemanticEvent` cases are consumed by Task 3 and never sent to Rust.
- Review focus: all five failure modes are mapped to explicit tests in Tasks 1–4 and real evidence in Task 5.
- Proportion: the plan is limited to five independently testable tasks and does not prescribe implementation bodies beyond fixed values, signatures and algorithms required by the spec.
