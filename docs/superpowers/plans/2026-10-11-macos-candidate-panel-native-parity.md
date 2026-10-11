# macOS 候选窗原生近似复刻 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 按截图探测值实现默认无拼音、398pt 圆端单行/展开顶行+网格+底栏的近似原生候选窗，加拼音偏好窗口与候选态 `[`/`]` 截获。

**Architecture:** 只改 Swift 宿主。偏好是纯值快照，组合边界读取；布局由同一打包函数同时供 `CandidateRowChain` 与 `CandidatePanelLayoutEngine` 使用；控件（chevron/底栏）有独立几何，不进入候选选择 payload。

**Tech Stack:** Swift 6、AppKit、IMK、XCTest、SwiftPM（`apple/macos/Package.swift`）。

**Spec:** `docs/superpowers/specs/2026-10-11-macos-candidate-panel-native-parity-revision.md`（§10 为本计划的执行契约，§4–§6 为行为背景）。

## Global Constraints

- 工作树固定 `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`；所有 git 命令写 `git -C /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`。不得操作 `/Volumes/TBU4/Workspace/Lingxi`（根树脏，必须保留）。
- 所有 swift build/test 写成 `/tmp/lingxi-cargo-guard.sh swift ...`；guard 需 ≥4GiB，输出 BLOCKED 或拒绝非 cargo 参数时停止报告，不绕过、不杀其他项目进程（允许 purge 缓存）。
- 不改 Rust/FFI、不加依赖、不用私有 API/资源、不重采旧 once 证据、不改高亮行始终置顶的导航方案与现有 `=`/`-`/Tab/数字/Space 语义。
- 拼音 key：`com.lingxi.inputmethod.showPinyinInCandidatePanel`，严格 Bool，缺失/非 Bool 为 false。
- 默认宽 398（仅 key 缺失时）；显式值仍钳 280…800。近似常量注释 `// approx-2026-10-11`。
- 「近似实现完成」不等于可合 main；#28 包/性能/许可/195 矩阵与人工 checkpoint 仍是门（spec §10.1）。

## Review Focus

- 展开态数字键：高亮移到第 3 行后按 `2`，必须选中新顶行第 2 项，而不是旧 greedy 行第 2 项（Task 4 `testDigitAfterRowMoveUsesSpanRow`）。
- 超宽长词（宽 > 6 列）：独占一行、不丢项、不跨行（Task 4 `testOverwideItemOwnsRow`）。
- 有 Raw 组成但无候选时按 `]`：不得吞键、不得双写（Task 2 `testBracketWithoutCandidatesMatchesGenericPunctuation`）。
- 组合中切换拼音偏好：当前面板高度不跳变，下一组合生效（Task 1 `testPreferenceAppliesAtNextComposition`）。
- 点击 disabled 底栏项：零提交、零状态变化（Task 4 `testDisabledFooterHitIsInert`）。

## 并行与串行

- 串行主链：Task 1 → Task 2 → Task 3 → Task 4 → Task 5。Task 1/2/3/4 都写 `InputController.swift` 或 `CandidatePanelController.swift`/`CandidateGeometry.swift`，同文件写入不得并行。
- 可并行：Task 1 的 `PreferencesWindowController.swift`（新文件）可与 Task 2 的 `KeyEventNormalizer` 改动并行；Task 4 的 `CandidateGridPacking.swift` 纯函数+测试可在 Task 3 期间先写（不接线）。接线步骤一律串行。

---

### Task 1: 拼音偏好、默认宽度与偏好窗口

**Files:**
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateLayout.swift`（`CandidateLayoutPreferences`）
- Create: `apple/macos/Sources/InputController/PreferencesWindowController.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift`（`override func menu() -> NSMenu!`）
- Modify: `apple/macos/Sources/CandidatePanelController/CandidatePanelController.swift`（`preeditText`、`contentTop`、`measuredSize()`、`draw(_:)`）
- Test: `apple/macos/Tests/PanelGeometryTests/CandidateLayoutPreferencesTests.swift`

**Interfaces:**
- Produces: `CandidateLayoutPreferences.showPinyinKey: String`；`let showPinyinInPanel: Bool`；`init(orientation:horizontalWidth:showPinyinInPanel: Bool = false)`；`defaultHorizontalWidth = 398`；`static func strictBool(_ object: Any?) -> Bool`（仅 `CFBoolean` 为真值来源）；`@MainActor final class PreferencesWindowController { static let shared; func showWindow() }`。

- [ ] **Step 1: 写失败测试**：`testShowPinyinDefaultsFalse`（空 suite → false）；`testShowPinyinRejectsNonBool`（存 `1`(Int)、`"true"` → false）；`testShowPinyinTrueWhenBoolStored`；`testDefaultWidthIs398WhenMissing`；`testExplicit420StillHonoured`（存 420 → 420）；`testPreferenceAppliesAtNextComposition`（控制器 `beginCompositionIfNeeded()` 前后读快照：组合中写 true 不改变 `layoutPreferences`，结束后新组合为 true）。
- [ ] **Step 2: 运行确认失败**：`/tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos --filter CandidateLayoutPreferencesTests`，预期编译失败（`showPinyinInPanel` 未定义）。
- [ ] **Step 3: 实现**：偏好字段与严格读取；`preeditText` 在 `!showPinyinInPanel` 时为空串且 `contentTop`/`measuredSize()` 不留行；true 时只显示 Pending/Raw，行高 22。`PreferencesWindowController`：标题「灵犀偏好设置」，单复选框「在候选窗显示拼音」+ 说明「内联拼音仍显示；当前输入结束后生效」，切换即 `UserDefaults.standard.set(_:forKey:)` 后回读显示，单例前置；`menu()` 增「偏好设置…」调用 `showWindow()`；打开前调用面板 `hide()` 以失效旧 click/AX。
- [ ] **Step 4: 运行确认通过**：同 Step 2 命令，预期 PASS；再跑 `--filter PanelGeometryTests` 全绿（更新只断言 420 默认的旧测试为 398）。
- [ ] **Step 5: 提交**：`git -C /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout add <上述文件> && git -C ... commit -m "feat: add pinyin panel preference window"`

### Task 2: 候选态 `[`/`]` keyCode 优先路由

**Files:**
- Modify: `apple/macos/Sources/KeyEventNormalizer/KeyEventNormalizer.swift`（两处 `normalize`）
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateGeometry.swift`（`CandidatePanelDirectiveRouting.consumes`）
- Modify: `apple/macos/Sources/InputController/InputController.swift`（`handle(_:client:)`、`handlePanelDirective(_:)`）
- Test: `apple/macos/Tests/KeyEventNormalizerTests/KeyEventNormalizerTests.swift`、`apple/macos/Tests/PanelGeometryTests/PanelGeometryTests.swift`

**Interfaces:**
- Produces: `normalize(_ stroke: KeyStroke, hasComposition: Bool, hasCandidates: Bool, nowMs: UInt64) -> SemanticEvent`（NSEvent 重载同步加参数）；`CandidatePanelDirectiveRouting.consumes(_:orientation:isExpanded:hasCandidates:) -> Bool` 在 `hasCandidates` 时恒 true；InputController 新增私有 `hasAcceptedCandidates: Bool`（应用含非空 `frame.candidates` 的已接受帧时置真，`hide`/deactivate/切 client/空候选帧置假）。

- [ ] **Step 1: 写失败测试**：`testBracketKeyCodeWinsOverCharacters`（keyCode 33/30 × chars `"["`/`"【"`/`"】"`/nil，hasCandidates=true → `.candidateCollapse`/`.candidateExpand`）；`testBracketWithoutCandidatesMatchesGenericPunctuation`（hasComposition=true、hasCandidates=false 的结果 == 同 stroke 走非 bracket 通用分支的结果，即现有 passthrough 不变）；`testBracketWithModifiersPassesThrough`（Shift/Cmd/Ctrl/Option）；`testRoutingConsumesBoundaryAndVerticalWithCandidates`。替换原 `testBracketsPassthroughWithoutComposition` 为以 hasCandidates 为判据。
- [ ] **Step 2: 运行确认失败**：`/tmp/lingxi-cargo-guard.sh swift test --package-path .../apple/macos --filter KeyEventNormalizerTests`，预期编译失败。
- [ ] **Step 3: 实现**：bracket 分支 `guard hasCandidates else { return .passthrough }`；`handlePanelDirective` 在 `hasAcceptedCandidates` 时无论是否移动/竖排/stale 都返回 true，且不调 `process`、不 insertText。
- [ ] **Step 4: 运行确认通过**：`--filter KeyEventNormalizerTests` 与 `--filter PanelGeometryTests`、`--filter NavigationTests` PASS。
- [ ] **Step 5: 提交**：`feat: consume bracket keys only with candidates`

### Task 3: 收起态视觉（主题、编号、胶囊、chevron）

**Files:**
- Modify: `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift`、`StableNumberMetrics.swift`、`CandidateGeometry.swift`（`CandidatePanelLayout`、`numberLabel(forAbsolute:)`）、`CandidatePanelController.swift`（`draw(_:)`、`mouseDown(with:)`、AX）
- Test: `apple/macos/Tests/PanelGeometryTests/PerRowNumberingTests.swift`、`StableNumberMetricsTests.swift`、`PanelGeometryTests.swift`

**Interfaces:**
- Produces: `CandidateTheme` 角色属性 `candidateFont`(16)、`numberFont`(9 monospacedDigit)、`footerFont`(14)、`selectionFill`(#007AFF)、`selectedTextColor`(white)、`numberColor`(secondaryLabel)、`chevronColor`(#B6B6B6)、`dividerColor`(#E4E4E4)、`panelFill`(#F0F0F0)、`cornerRadius = 14`、`rowHeight = 28`、`pillHeight = 24`；`CandidatePanelLayout.controlFrame: CGRect?`（右 28pt）；`enum CandidatePanelHit { case candidate(CandidateCell), toggle, footer(Int), none }` 与 `func hit(at: CGPoint) -> CandidatePanelHit`；`CandidatePanelController.onToggleRequest: (@MainActor () -> Void)?`。

- [ ] **Step 1: 写失败测试**：`testNumberLabelHasNoPeriod`（`"1"`）；`testOnlyTopRowNumbered`（展开时 row≥1 返回 nil）；`testCollapsedSize398x29`；`testCollapsedReservesControlFrame`（候选 cell 不与 `controlFrame` 相交）；`testToggleHitDoesNotProduceCandidate`；`testStableMetricsMeasureDigitsOnly`（宽度不含 `.`）。
- [ ] **Step 2: 运行确认失败**：`--filter PanelGeometryTests`。
- [ ] **Step 3: 实现**：圆端胶囊 radius 12 不透明蓝白字；外框 radius 14；chevron 用 `NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "展开候选")`，nil 时 `NSBezierPath` 绘制；`mouseDown` 经 `hit(at:)` 分派，`.toggle` 调 `onToggleRequest`；chevron 为 AX button（`isAccessibilityElement`、press → 同回调）。InputController 在初始化设置 `onToggleRequest = { [weak self] in self?.handlePanelDirective(panel.isExpanded ? .collapse : .expand) }`（展开态 collapse 直接收起，不走首行导航分支：调用前传入标记或拆出 `togglePanel()` 私有函数供两处复用）。
- [ ] **Step 4: 运行确认通过**：`--filter PanelGeometryTests`、`--filter NavigationTests` PASS。
- [ ] **Step 5: 提交**：`feat: draw native-like collapsed candidate panel`

### Task 4: 展开态 span 网格、底栏与行链同规则

**Files:**
- Create: `apple/macos/Sources/CandidatePanelController/CandidateGridPacking.swift`
- Modify: `CandidateRowChain.swift`（`append(_:)` 行边界）、`CandidateGeometry.swift`（`CandidatePanelLayoutEngine.layout(viewport:...)`、`panelHeight`）、`CandidatePanelController.swift`（`visibleSnapshot` 绑定、`draw(_:)`）、`apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`（`configure`）
- Test: `apple/macos/Tests/PanelGeometryTests/CandidateGridPackingTests.swift`（新）、`CandidateRowChainTests.swift`、`apple/macos/Tests/NavigationTests/CandidateNavigationTests.swift`

**Interfaces:**
- Produces: `enum CandidateRowPacking: Equatable, Sendable { case greedy; case spanGrid(columns: Int, columnWidth: Double) }`；`enum CandidateGridPacking { static func span(itemWidth: Double, columnWidth: Double, columns: Int) -> Int; static func rows(_ items: [CandidateLayoutItem], columns: Int, columnWidth: Double) -> [[CandidateLayoutItem]] }`；`CandidateRowChain.init(candidateRevision:layoutRevision:availableWidth:spacing:packing: CandidateRowPacking = .greedy)`；`CandidateNavigationCoordinator.configure(availableWidth:spacing:packing:)`，packing 变化即 `invalidateLayout()`；`static let footerTitles = ["词频","部首","笔画","表情","拆字"]`，仅索引 0 enabled。

- [ ] **Step 1: 写失败测试**：`testSpanCeilAndClamp`（宽 0→1、61→1、62→2、1000→6）；`testOverwideItemOwnsRow`；`testRowChainAndLayoutAgree`（同输入 `rows` 与 chain `confirmedRows` 边界相等）；`testExpandedSize398x183`；`testDigitAfterRowMoveUsesSpanRow`（导航到第 3 行后 `numberedRows.first` == 该 span 行）；`testModeSwitchBumpsLayoutRevision`；`testDisabledFooterHitIsInert`；`testFortyFiveCapHeld`。
- [ ] **Step 2: 运行确认失败**：`--filter PanelGeometryTests` 与 `--filter NavigationTests`。
- [ ] **Step 3: 实现**：展开模式 chain 与 layout 都调用 `CandidateGridPacking.rows`；顶行=高亮行，按 span x 定位并带编号；下 4 行画在 28pt 步长网格，行间 `#E4E4E4` 水平线、无竖线；网格后 4pt 留白+分隔；底栏 301×25 居中五段，索引 0 选中底色，其余 `tertiaryLabelColor`，AX `isEnabled=false`；超宽项截断用 `NSString.draw(with:options: .truncatesLastVisibleLine)`。
- [ ] **Step 4: 运行确认通过**：`--filter PanelGeometryTests`、`--filter NavigationTests`、`--filter NavigationPerformanceTests` PASS；性能测试不得改 `baseline.json`。
- [ ] **Step 5: 提交**：`feat: lay out expanded candidates as span grid`

### Task 5: 全量验证、像素差异报告与安装（需用户授权安装步骤）

**Files:**
- Modify: spec §10.6（填入差异数值，标「2026-10-11 修订」或实际日期）
- 报告：`docs/eval/macos-track-a/candidate-layout/`（新子目录，只放我方截图与数值，不放 N1/N2 原图）

- [ ] **Step 1: 全量测试**：`/tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos`，预期全部 PASS；`/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos/Scripts/verify-navigation-bundle.sh` 退出 0。
- [ ] **Step 2: 构建 bundle**：`/tmp/lingxi-cargo-guard.sh /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos/Scripts/build-input-method.sh`，记录 bundle commit 身份。
- [ ] **Step 3: 安装（先问用户）**：安装与 IMK 重注册影响系统输入法，执行前取得用户确认。
- [ ] **Step 4: 人工 checkpoint**：TextEdit/Terminal/Xcode/浏览器中验证：默认无拼音；收起 398×29、展开 183；chevron 点击收展不抢焦点；有候选 `[`/`]` 零字面输出、无候选恰一次标点（记 R9）；数字/Space/鼠标选词仍单次提交；偏好切换下一组合生效。
- [ ] **Step 5: 差异报告**：同字号放大截图与 N1/N2 半透明叠加，按 §8.1 报 MAE/ΔE00/轮廓，只报告不自判通过；结果写入 §10.6。
- [ ] **Step 6: 提交**：`docs: record native candidate approximation diff`。合 main 仍需 #28 门与用户授权。

## Self-Review

- 覆盖：§10.2 尺寸→Task 1/3/4；§10.3 字体颜色→Task 3；§10.4 底栏/chevron/bracket/偏好→Task 1–4；§10.1 门→Global Constraints 与 Task 5。
- 类型一致：`showPinyinInPanel`、`hasCandidates`、`CandidateRowPacking`、`onToggleRequest`、`hit(at:)` 在各 Interfaces 定义后才被引用。
- 未在计划内：R1–R12 真实采集（非阻塞，保留登记）。
