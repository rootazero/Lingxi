# macOS 候选窗原生复刻校准（UI-N）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans。步骤用 `- [ ]` 跟踪。

**Goal:** 按 2026-10-13 新截图 N3/N4（spec §11）校准候选窗的颜色、字体字号与几何，并补完 2026-10-11 计划 Task 4 未接线的展开态（span 网格布局、分隔线、底栏、高度 183）。

**Spec:** `docs/superpowers/specs/2026-10-11-macos-candidate-panel-native-parity-revision.md` §11（2026-10-13 修订）为执行契约；§10 未被 §11 覆盖处继续有效。

**插队位置：** Track B/C 计划 Task 4（`9a5e88f`）之后、Task 5 之前（用户 2026-10-13 指定）。

## Global Constraints

- 工作树 `/Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout`（branch `impl/macos-native-panel-ui`）；根工作树只读，提交前五指纹 MATCH（`.local/worktree-cleanup/root_fingerprint.py .local/track-bc-plan/root-before.json`）。
- Swift 命令一律 `bash /tmp/lingxi-cargo-guard.sh swift test --package-path /Volumes/TBU4/Workspace/Lingxi-nav-bundle-closeout/apple/macos [--filter …]`；本任务不改 `Package.swift`，Swift 仍链接既有 release `libffi.a`（UI 测试不依赖 AI 符号；Track B/C 的 debug 归档切换属 T5）。
- 只改 Swift 宿主（CandidatePanelController / InputController 模块）与测试；不改 Rust/FFI、不加依赖、不用私有 API；不改既有导航语义（`=`/`-`/Tab/数字/Space、高亮行置顶）。
- TDD：先写失败测试并跑出真实 RED（断言或缺符号），再实现；不得为通过而放宽既有断言。§11 明确改变的旧契约值（固定 `#007AFF`、底栏 14pt、展开 chevron）按 spec 修订更新对应断言，并在报告逐条列出。
- 截图中的候选词不写入提交的测试；像素对照用的候选清单只放 `.local/ui-n/`，由受环境变量门控的渲染测试读取。
- 安装、IMK 重注册、真实输入源人工 checkpoint 需用户另行授权（本计划最后一步停在构建产物与差异报告）。

## Task U1：主题与强调色

**Files:** `apple/macos/Sources/CandidatePanelController/CandidateTheme.swift`、新建 `apple/macos/Sources/CandidatePanelController/CandidateAccent.swift`、`CandidatePanelController.swift`（`present` 取主题处）、`apple/macos/Sources/InputController/InputController.swift`（client 强调色注入）；测试 `apple/macos/Tests/PanelGeometryTests/CollapsedPanelVisualTests.swift`、新建 `CandidateAccentTests.swift`。

- [ ] RED：`CandidateAccent.resolve(systemAccentIsExplicit:clientAccent:systemAccent:)` 纯值规则（显式全局 → system；多色且有 client → client；否则 system）；`CandidateTheme.make(appearance:reduceMotion:accent:)` 选中胶囊 = accent（不透明）、选中字白；底栏字体 16pt；底栏文字/描边/选中段颜色按 §11.3；外框 hairline 角色。（编号后间距 4pt 会改变全部测宽与行链边界，移到 U5 以像素对照确认后再改。）
- [ ] 实现：`CandidateAccentSource`（AppKit 适配，只读 client bundle 的 `NSAccentColorName` + `NSColor(named:bundle:)`，按 bundle id 缓存；全局 `AppleAccentColor` 是否存在）；面板 `setAccent(_:)`，`present` 用当前 accent 生成主题。
- [ ] GREEN：`--filter PanelGeometryTests`。

## Task U2：展开态纯值布局（span 网格、183、底栏几何、hit）

**Files:** `CandidateRowChain.swift`（`CandidateViewport.packing`）、`CandidateGeometry.swift`（`layout(viewport:…)` 展开分支、`panelHeight`、`CandidatePanelLayout` 增 `dividers`/`footer`/`collapseAccessibilityFrame`、`hit` 的 footer 分支）、`CandidateGridPacking.swift`（列几何）；测试 `PanelGeometryTests.swift`（替换 `ExpandedPanelGeometryTests` 四个占位/常量测试为真实断言）、`CandidateGridPackingTests.swift`。

- [ ] RED：展开 5 行视口布局高 183、宽 398；顶行与网格同列对齐（cell.x = inset + spanStart × columnWidth，宽 = span × columnWidth）；分隔线 y = 28.5、56.5…140.5 与 144.5；底栏组 301×25 居中于 y=151；`hit` 在底栏第 0 段返回 `.footer(0)`，其余段返回 `.none`（disabled 惰性）；展开态 `controlFrame == nil`；收起态 control 区 28pt 不与候选相交（回归）。
- [ ] 实现并 GREEN。

## Task U3：行链与协调器的 packing 接线

**Files:** `apple/macos/Sources/InputController/CandidateNavigationCoordinator.swift`（`configure(availableWidth:spacing:packing:)`，packing 变化 → `invalidateLayout`）、`InputController.swift`（展开/收起后按当前帧重新 `displayCandidates` 建立对应 packing 的视口，取代以旧 visible 快照做 delta 0）、`CandidatePanelController.swift`（`navigationMeasurement` 输出两种 packing 的几何）；测试 `apple/macos/Tests/NavigationTests/CandidateNavigationTests.swift`（替换 `testDigitAfterRowMoveUsesSpanRow` 占位）。

- [ ] RED：展开态导航到第 3 行后，`numberedRows.first` 等于 span 行、数字 2 选中该行第 2 项；收展切换推进 `layoutRevision`、旧 payload stale；超宽项独占行。
- [ ] 实现并 GREEN：`--filter NavigationTests`、`--filter PanelGeometryTests`。

## Task U4：绘制

**Files:** `CandidatePanelController.swift`（`draw(_:)`、AX）。

- [ ] RED（可测部分）：展开态 AX 子元素含 disabled 底栏项（`isEnabled=false`）与无视觉的「收起候选」按钮；选中胶囊几何 = [cell.minX − 4, 下一项起点 − 4.5]（展开按 span）；收起态竖分隔线帧。
- [ ] 实现：收起竖分隔 + chevron；展开分隔线、底栏（描边/填充/选中段/分隔/文字）；外框 hairline；展开不画 chevron。GREEN。

## Task U5：像素对照、全量验证与构建

- [ ] 门控渲染测试（`LINGXI_UI_RENDER_SPEC` 指向 `.local/ui-n/render-spec.json`）把收起/展开面板 @2x 渲染到 `.local/ui-n/render/`；`.local/ui-n/scripts/diff.py` 与 N3/N4 内框 ROI 对齐（整数平移），报告逐角色 MAE/ΔE00/轮廓与叠加图；按差异校准 §11 工程近似值（含编号后间距 6→4pt、内容左缩进、收起胶囊右缘）并回写 spec。
- [ ] 全量 `swift test` 与既有性能门；`build-input-method.sh` 构建 bundle 并记录身份。
- [ ] 停：安装与人工 checkpoint 请用户授权。
- [ ] 每个 Task 结束独立复核（spec + quality）后提交：U1 `feat: follow accent color in candidate panel`、U2–U4 `feat: draw native expanded candidate grid`（可按复核意见拆分）、U5 `docs: record candidate panel calibration`。
