# NSH 0.12.0 桌面设置、候选与跨平台展开 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 Windows 设置、输入预览和系统浮窗复现 macOS 的使用路径，并统一所有支持展开的平台对 AI 结果的处理。

**Architecture:** 平台沿用各自的文本测量、事件循环和原生绘制。每端以纯本地首行的几何和身份为基准派生可见项，绘制、导航、读屏与提交共用该视图。以同一批合成数据和行为断言校验各实现。

**Tech Stack:** NSH 0.12.0、TypeScript/TSX、Rust、Windows TSF、Swift/AppKit/UIKit、PowerShell。

**Spec:** [已批准设计](../specs/2027-01-01-nsh-desktop-candidate-parity-design.md)，任务编号引用其章节。任务间共享一份规范和验收数据，各端可以分别验证。

## Global Constraints

- 仅在 `design/nsh-012-parity` 的 `.worktrees/nsh-012-parity` 下操作。下文路径相对工作树根，除 NSH 命令在 `nsh/desktop` 运行外均在根目录执行。仅按路径提交，保留 main 原样。
- 先修订键盘规范再动产品。每项先记录旧行为的失败，再做最小替换并移除过期实现。已有正确行为保留通过证据。新增取舍随时写进设计 §6，附替代方案及代价。
- `page_size` 5–8 默认 8，`l2_replacement_slots` 1–2 默认 2，本地宽度 W 为 280–800 默认 398。展开行最多五行，列数 N 来自纯本地首行实排。竖排不展开。第十项标 0，之后不分配数字。
- 仅用隔离配置和合成输入。各宿主保留完整 L1、独立授权和 Scheduler 代次校验。禁止修改系统注册、生产信任或借预览授权发送。词库单独分发。构建目录、测试临时目录均在工作树下，退出清理本次临时目录。
- 原生命令成功以进程退出 0、目标断言实际运行且无失败为准。缺少 Apple 运行环境、合作宿主或可用的显示条件，保留具体缺口，禁止以静态扫描代替通过。

## Review Focus

1. 云服务编辑了一半再改数量，保存草稿不能倒写旧值或提前提交密钥。任务 2。
2. 最小窗口放大后切换类别，隐藏页的焦点和清理确认都应失效。任务 3。
3. 词宽恰好多一个像素或跨屏取整时，首行与点击区域仍重合。任务 4、6、7。
4. 按下 AI 后展开再收起，旧的松开事件不得选择同位置的新词。任务 5、6、7、8。
5. 用户翻到短末行时收到旧请求或撤权，不能回到首行、复活 AI 或提交两次。任务 5–8。

---

### Task 1 — 固定契约、用例和改前测量

**Files** 修改 `docs/superpowers/plans/2026-10-20-keyboard-input-v2-spec.md`、`docs/architecture/desktop-candidate-navigation.md` 和设计状态。新增 `nsh/desktop/scripts/tests/candidate-parity.json`、`nsh/desktop/scripts/tests/desktop-parity.ps1`、`nsh/desktop/scripts/tests/desktop-parity.test.ps1`。

**Interfaces** 脚本参数 `-Phase Baseline|After|Test`，可选 `-DictionaryRoot <path>`。用例为 `{id, width, workWidth, pageSize, slots, local, ai, actions, expected}`，词条包含 `id,text,width`，预期含 `columns,rows,numbers,selected`，以逻辑单位表示宽度。各平台测试以相同 id 对照数据，禁将测试 JSON 引入产品资源。

- [ ] 在键盘规范和导航文档标记实际日期修订，替换保留 AI 行、旧编号、固定列数和旧设置归属，用设计 §4 处理提升、补查与回退。
- [ ] 写 `MissingDictionary`、`CleanupOnFailure`、`StableCases`，断言 `exitCode != 0`、`Test-Path $temporaryRoot` 为假、`width398Six.expected.columns == 6`、`eightPlusTwo.expected.numbers` 收起尾部为 `[9,0]`，展开仅 `[1..8]`。
- [ ] 执行 `powershell.exe -NoProfile -File nsh/desktop/scripts/tests/desktop-parity.test.ps1`，确认尚无验证入口而失败。
- [ ] 实现预检与清理，按 `.github/workflows/app-build.yml` 指向官方清单及哈希验证方式。矩阵覆盖设计 §5 全部取值、空数据、混合宽度、超长词、短末行、超过五行和 11 项。
- [ ] 重跑脚本测试，再执行 `powershell.exe -NoProfile -File nsh/desktop/scripts/tests/desktop-parity.ps1 -Phase Baseline`。记录四文件原生回归、真实预览相同输入的首候选、展开、移动高亮、帧位置与进程内存，分冷启动与预热记录样本数、P50/P95/P99 和异常，保存于 `graphify-out/`。缺测指标注明原因。
- [ ] 按上述路径提交 `test: 固定跨平台候选行为用例及桌面验收基线`。

### Task 2 — 两端候选窗口的数量与独立保存

**Files** 修改 `nsh/desktop/Preferences.tsx`、`nsh/desktop/Workbench.tsx`、`nsh/desktop/native.ts`、`nsh/desktop/src/lib.rs`、`nsh/desktop/src/ai_bridge.rs`、`platform-only/windows/src/host.rs`、`apple/macos/Sources/InputController/PreferencesWindowController.swift`。测试 `nsh/desktop/Preferences.test.tsx`、`nsh/desktop/Workbench.test.tsx`、`platform-only/windows/tests/host_ai.rs`、`apple/macos/Tests/TrackBTests/PreferencesBindingTests.swift`。

**Interfaces** 复用 `apply_settings(&mut self, next: DesktopSettings) -> SettingsResult`、`pageSizeChanged(_:)`、`tailSlotsChanged(_:)`。NSH 增加 `onCandidateSlotsChange(slots: number): void`，桥接 `set_candidate_slots(&mut self, slots: u32) -> AiSettingsResultObject`，从已持久化配置仅合并数量。

- [ ] 写 `candidateCountsOnlyInPanel`、`slotChangePreservesDraft`、`slotFailureRollsBack`。断言两处旧页匹配数为 0，候选页两项各 1，缺省 `[8,2]`，旧值 `[5,1]` 重开不变，`saved.provider == original.provider`、`draft.replacementSlots == saved.replacementSlots`、`requests == 0`。覆盖非法值、未知字段、写失败和活动宿主应用失败。
- [ ] 跑 `nsh test --offline Preferences.test.tsx Workbench.test.tsx`、`cargo test --manifest-path platform-only/windows/Cargo.toml --test host_ai`、`swift test --package-path apple/macos --filter PreferencesBindingTests`，核实旧入口或保存行为不符合新断言。
- [ ] 将两项移入「候选窗口 → 候选数量」，顺序和文案按设计 §3.1。保存成功只更新对应基线与草稿，写失败复原并提示，应用失败保留已写值并给出重试及生效时机。删除旧行、状态和无用分支。
- [ ] 重跑同组命令，重开隔离配置检查真实字段，验证下一组合采用新值、已有前缀和高亮不被重置。
- [ ] 提交 `fix: 在候选窗口独立保存本地和 AI 补充数量`。

### Task 3 — 逐页对照原生设置和实际操作

**Files** 以 `apple/macos/Sources/InputController/PreferencesCategories.swift`、`apple/macos/Sources/InputController/PreferencesWindowController.swift` 为对照。修改 `nsh/desktop/PreferenceLayout.tsx`、`nsh/desktop/SettingsWindow.tsx`、`nsh/desktop/Preferences.tsx`、`nsh/desktop/Workbench.tsx` 和对应宿主回调。测试 `nsh/desktop/NativeUi.test.tsx`、`nsh/desktop/Preferences.test.tsx`、`nsh/desktop/voiceWorkbench.test.tsx`、`nsh/desktop/DictionaryUpdates.test.tsx`、`nsh/desktop/OptionalDictionaries.test.tsx`。新增 `docs/reference/desktop-preferences.md`。

**Interfaces** 沿用现有设置类别、原生控件和任务 2 的回调。按设计 §3 每项记录标题、组、值域和默认、启用条件、保存、配置、消费处、失败反馈、测试及平台例外。

- [ ] 对照十页建立逐控件清单。先检查通用、候选窗口、中文输入和模糊音，再检查云服务、语音输入、词库、统计、高级和关于。每组记录能从界面触达的实际结果。
- [ ] 对缺项增加对应操作断言。`switchPageClearsConfirmation` 要求 `pendingClear == false`，`inactivePageCannotAct` 要求 `writes == reloads == requests == 0`，`pageDefaults` 要求 `categories.length == 10`、候选宽度默认 398，竖排禁用并保留值。覆盖权限拒绝、热键冲突、缺库、清空模糊音、零统计与不可用、文件位置失败、版本和更新状态。
- [ ] 执行 `nsh test --offline NativeUi.test.tsx Preferences.test.tsx voiceWorkbench.test.tsx DictionaryUpdates.test.tsx OptionalDictionaries.test.tsx`，记录差异对应失败。
- [ ] 按清单逐组修复控件顺序、绑定、反馈和缺失的可用动作。窗口 820×600，最小 780×540，侧栏 200/30，正文最大 520，边距 20，标签 110，列间距 10，行高至少 24，行距 8，组距 16，标题 15/13。保留原生焦点、菜单、主题及 Windows 特有恢复入口。
- [ ] 重跑测试，实际切换十页检查焦点、滚动、重启、放大文字及危险操作确认。无平台能力的操作列为差异，标明现有替代入口。
- [ ] 提交 `feat: 按 macOS 逐页对齐 NSH 原生设置和反馈`。

### Task 4 — NSH 本地首行与展开网格

**Files** 修改 `nsh/desktop/candidate/candidate-layout.ts`、`nsh/desktop/CandidateView.tsx`、`nsh/desktop/CandidateView.fixture.tsx`。测试 `nsh/desktop/candidate/candidate-layout.test.ts`、`nsh/desktop/CandidateView.test.tsx`。

**Interfaces** 保留 `layoutCandidates(input: CandidateLayoutInput): CandidateLayoutResult`、`appendCandidateSupplements(input: CandidateSupplementInput): CandidateSupplementLayout`。纯 L1 结果的 `panelWidth` 和 `rows[0].cells` 是 W 与列边界，补充输入的 `maxPanelWidth` 传可用工作区。

- [ ] 加 `width398Six`、`onePixelOverflow`、`mixedColumns`、`lastShortRow`。断言 `expanded.panelWidth === 398`、`expanded.rows[0].cells.length === 6`、各行同列起点差不超过 1 设备像素、`expanded.supplementRow === undefined`、`wide.panelWidth > 800` 且不越屏。覆盖空、首词过长、缩放、窄屏换行和竖排。
- [ ] 执行 `nsh test --offline candidate/candidate-layout.test.ts CandidateView.test.tsx`，定位总宽被截断或展开保留 AI 的旧断言。
- [ ] 以实测首行冻结 N 和列边界，余行按 N 切片并缩略，末行留空。先处理可用工作区再追加补充，展开直接取基线。保持完整文本用于读屏与提交，删除旧装箱分支。
- [ ] 重跑命令和任务 1 矩阵，比较首行坐标、命中、末行及窗口边界。
- [ ] 提交 `fix: 按首行实测列对齐预览候选并独立追加 AI`。

### Task 5 — 输入预览的导航、身份和异步回包

**Files** 修改 `nsh/desktop/Workbench.tsx`、`nsh/desktop/workbenchController.ts`、`nsh/desktop/CandidateView.tsx`、`nsh/desktop/src/ai_bridge.rs`、`nsh/desktop/src/lib.rs` 和 `platform-only/windows/src/host.rs`。测试 `nsh/desktop/workbenchController.test.ts`、`nsh/desktop/Workbench.test.tsx`、`platform-only/windows/tests/host_ai.rs`。

**Interfaces** `reportCandidateNavigation(lastL1: number, supplements: AiWord[])` 只接收任务 4 的可见项。沿用 `select_ai(&mut self, token: String, generation: u64) -> DesktopSnapshotObject` 并在提交前校验当前发布身份。

- [ ] 写 `lateReplyWhileExpanded`、`pressExpandCollapseRelease`、`eleventhItem`、`shortRowKeepsIdentity`。断言 `manualRequests == 0`、`oldTokenCommits == 0`、`digit0 == item10`、`click11 == item11`，展开 9、0 不命中，回包不改变滚动位置，撤权后仅本地可选。
- [ ] 跑 `nsh test --offline Workbench.test.tsx workbenchController.test.ts CandidateView.test.tsx` 和任务 2 的 `host_ai` 命令，验证旧选择路径失败。
- [ ] 将点击、数字、方向、读屏统一映射到当前视图。展开撤销提升、退回本地高亮、停用补查并显示「当前无法补查」，不可用快捷键交还宿主。收起复核设计 §4.2 全部条件后重发选择身份。按需取后续本地切片，保持可见五行和活动行编号。
- [ ] 重跑并实际连续展开、滚动、点击、换输入、失焦，核对完整上屏文本和请求计数。
- [ ] 提交 `fix: 统一预览展开状态下的导航和选择校验`。

### Task 6 — Windows TSF 的原生几何与系统选择

**Files** 在 `platform-only/windows/tsf/` 修改 `src/candidate_layout.rs`、`src/candidate_view.rs`、`src/candidate_render.rs`、`src/candidate_popup.rs`、`src/runtime.rs`、`src/keys.rs`，测试 `src/candidate_tests.rs`、`src/runtime_tests.rs`、`src/field_tests.rs` 和 `tests/com_lifecycle.rs`。保留 `tests/fixtures/run-l2-field-property.ps1` 的原字段探针，另建 `tests/fixtures/l2-candidate-host.cpp`、`tests/fixtures/run-l2-candidate-host.ps1`，只使用进程内加载的测试构建和隔离文本存储。

**Interfaces** 保留 `attach_supplements(&mut self, measured: Vec<(SupplementCandidate, CellMeasure)>)`、`validate_hit(&self, hit: CandidateHit) -> Option<CandidateHitAction>`、`navigate(&self, key: Key) -> Option<Selection>`。`SelectSupplement` 只消费已授权的当前身份，经现有编辑会话提交一次。

- [ ] 复用任务 4、5 场景增加 `dpi_grid_retains_first_row`、`stale_release_is_rejected`、`authorized_commit_once`、`unknown_field_never_sends`。断言 `abs_diff <= 1`、`validate_hit(old).is_none()`、合格合成输入 `commits == 1`、撤权或未知输入 `sends == 0`。覆盖焦点变化、屏幕边缘、超时、切换显示器和短末行。
- [ ] 运行 `cargo test --manifest-path platform-only/windows/tsf/Cargo.toml`，确认旧布局和直接忽略选择不能通过正向用例。
- [ ] 在实测矩形上复用纯 L1 列和页区间。同步更新窗口锚点、绘制、活动行数字和点击目标，拒绝过期点击。
- [ ] 按设计 §4.3 连接独立授权、字段判定、Scheduler 异步结果、当前视图发布和编辑会话。发送、发布、上屏分别检查，受控测试的身份及回包仅在测试中生效。
- [ ] 重跑 Rust 测试，从 x64 Developer PowerShell 在隔离 TEMP 下运行 `& ./platform-only/windows/tsf/tests/fixtures/run-l2-candidate-host.ps1`。独立进程使用合成字段执行真实 TSF 事件、受控回包、选择与撤权，断言编辑缓冲区仅插入选中的完整文本一次。核对普通宿主仅 L1 和无发送。无生产合作宿主时单列生产正例未通过。
- [ ] 提交 `fix: 对齐 Windows 系统候选布局并校验补充词提交`。

### Task 7 — macOS 候选面板和输入控制器

**Files** 在 `apple/macos/` 修改 `Sources/CandidatePanelController/CandidateExpandedLayout.swift`、`Sources/CandidatePanelController/CandidateLayout.swift`、`Sources/CandidatePanelController/CandidatePanelController.swift`、`Sources/InputController/CandidateNavigationCoordinator.swift`、`Sources/InputController/InputController+V2Navigation.swift`、`Sources/InputController/InputController+V2Publication.swift`。测试 `Tests/PanelGeometryTests/CandidateLayoutPreferencesTests.swift`、`Tests/TrackBTests/InputControllerV2UITests.swift`。

**Interfaces** 保留 `expandCandidates()`，以本地首行测量结果替代 `CandidateExpandedLayout.columns` 的常量，传递 `[CGRect]` 作为列边界。导航和发布读取相同的纯本地快照。

- [ ] 替换要求展开保留 AI 的断言，新增 `testExpandedColumnsFollowFirstRow`、`testDelayedPromotionCannotReenterGrid`、`testStaleMouseUpCannotCommit`。断言 `XCTAssertEqual(columns, firstRow.count)`、`XCTAssertTrue(visibleSupplements.isEmpty)`、`XCTAssertEqual(commits, 0)`，覆盖五至八列、实排少于上限、翻页、读屏及任务 5 的身份条件。
- [ ] 跑 `swift test --package-path apple/macos --filter 'CandidateLayoutPreferencesTests|InputControllerV2UITests'`，记录固定六列和补充行冲突。
- [ ] 删除固定六列和展开补充行路径，使用纯本地首行排列、按需分页，重建命中和读屏目标。展开时停止补查，恢复和编号按设计 §4.2。
- [ ] 重跑两组测试与 `PreferencesBindingTests`，在 macOS 原生面板检查键鼠、辅助功能及窄屏。
- [ ] 提交 `fix: 统一 macOS 展开列、AI 可见性和选择身份`。

### Task 8 — iOS 展开与其他平台适用性

**Files** 在 `apple/ios/` 修改 `LingxiKeyboard/LingxiKeyboardViewController.swift`、`LingxiKeyboard/KeyboardInteractionRouter.swift`、`LingxiKeyboard/CandidateStripView.swift`、`Sources/LingxiIOSLayout/IOSCandidatePresentation.swift`、`Sources/LingxiIOSLayout/CandidateStripLayout.swift`、`Sources/LingxiIOSAI/IOSAIKeyboardCoordinator.swift`。测试 `Tests/LingxiIOSLayoutTests/CandidateStripLayoutTests.swift`、`Tests/LingxiIOSAITests/IOSAIKeyboardCoordinatorNativeTests.swift`。

**Interfaces** `renderKeyboard(traits: KeyboardTraits)` 从 `router.candidatesExpanded` 确定使用本地帧还是仍有效的展示帧，触摸、布局、VoiceOver 共用 `[IOSCandidatePresentation]`。

- [ ] 添加 `testExpandedRestoresLocalOrder`、`testLateResultAndOldTouchDoNotCommit`，断言 `XCTAssertEqual(visibleIDs, localIDs)`、`XCTAssertEqual(accessibilityIDs, visibleIDs)`、`XCTAssertEqual(oldTouchCommits, 0)`，覆盖滑动、收起及保留非 AI 项。
- [ ] 执行 `swift test --package-path apple/ios --filter 'CandidateStripLayoutTests|IOSAIKeyboardCoordinatorNativeTests'`，确认旧展示项混入 AI。
- [ ] 在构造展示列表前选择原始帧，处理触摸取消、滚动和过期选择。保留移动端触控尺寸。检查 `platform-only/android/app/src/main/java/dev/lingxi/android/LingxiInputMethodService.kt` 与 `platform-only/linux/fcitx5/src/engine.cpp` 的候选来源、展开入口与提交路由，记录无对应路径的依据，分别核对 `CandidateTokenTest.kt` 和 `platform-only/linux/fcitx5/test/unit_tests.cpp` 的选择覆盖。
- [ ] 重跑并在 iOS 键盘验证 VoiceOver、触摸和翻页。对有对应能力的其他端复用任务 5 的展开断言。
- [ ] 提交 `fix: 统一移动端展开候选与辅助功能目标`。

### Task 9 — 原生验收、性能复测和文档校对

**Files** 修改 `FEATURE_LOCATOR.md`、`docs/reference/FEATURE_LOCATOR.md`、`docs/reference/desktop-preferences.md`、`docs/architecture/desktop-candidate-navigation.md`、设计 §6。新增 `docs/superpowers/verification/2027-01-01-nsh-desktop-candidate-parity.md`。扩充任务 1 脚本测试。

**Interfaces** `-Phase After` 使用 Baseline 的脚本、词库、构建模式和输入序列。每条记录注明环境、操作、期望、实际结果和证据。

- [ ] 为两个定位入口增加 `LocatorTargetsExist`、`PanelSettingsHaveSingleOwner` 检查，断言 `missingPaths.Count == 0`、当前说明将两项数量仅归入候选窗口。运行任务 1 脚本测试，定位失效项。
- [ ] 运行 `powershell.exe -NoProfile -File nsh/desktop/scripts/tests/desktop-parity.ps1 -Phase After`、`nsh test --offline`、任务 2 和 6 的 Cargo 测试及可用的 Apple 测试。对比同条件分位数、内存、跳动、样本和净代码量，定位并复测回退。
- [ ] 真机查看默认和最小窗口、浅深色、高对比度、100/125/150/200% 缩放、十页交互、预览及系统上屏。分列实际运行、受控回包、未验证与生产限制。截图和报告不得包含真实输入或凭据。
- [ ] 依结果改正两个定位文档、逐页清单、平台差异、导航、测试入口和设计取舍。检查旧路径的引用、过期逻辑、文档链接和临时目录，保留用户文件。
- [ ] 重跑脚本测试及 `git diff --check 5619a1e1`，核实没有打包词库或提交图谱、配置、构建缓存。
- [ ] 提交 `docs: 校对桌面功能定位和原生验收记录`，独立审查整个分支并以相同用例复验修正项。
