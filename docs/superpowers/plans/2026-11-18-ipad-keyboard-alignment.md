# iPad Keyboard Alignment Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 756pt、834pt、1032pt 竖屏 iPad 上对齐 123、`#+=`、emoji 和颜文字面板，并逐轮用安装后的截图和 Python 差异图校准。

**Architecture:** 在现有纯 `KeyboardLayout` / `KeyboardGeometry` 中加入明确的 iPad 面板几何；绘制、触摸、VoiceOver 共用布局。数字/符号是测量后的逐行 profile；emoji/颜文字是带内容 viewport、标题、底栏与滚动偏移的纯布局。UIKit 继续承担实际绘制与文本字段，不引入第二套 collection view 命中模型。

**Tech Stack:** Swift / Swift Testing、UIKit/Core Graphics、现有 Xcode iOS Simulator 工具链、Python 3 / Pillow（仅开发工具）。

**Spec:** `docs/superpowers/specs/2026-11-18-ipad-keyboard-alignment-design.md`（2026-11-18 用户批准；同日修正原生符号页事实描述）。

## Global Constraints

- 当前范围：756pt、834pt、1032pt 竖屏 iPad；精确视觉基线为 iOS 27.2。
- 每轮布局/绘制修改后必须构建、安装、验证选中 Lingxi、截图，再用 Python 与原图比对。不能累积多轮视觉修改后才截图。
- 目标：无可见布局/文字/样式差异，精确像素差为 0 作为检查目标；保留原始差异。不可消除的系统渲染差异须有量值与图片，由用户裁决。
- 不拉伸/缩放一种 iPad 基准冒充另一尺寸；不全图平移掩盖键盘顶边/高度错误。
- 保留离线 Emoji 18.0 与现有颜文字内容，不使用 Apple 私有 API/数据，不新增云端或持久最近记录。
- 不改手机键盘、iPad 字母主层、候选引擎/候选条或 Rust/FFI 语义；对这些路径做回归验证。
- 底栏导航：iPad 面板左侧进入 emoji，右侧固定为 `123`；旧 iPad compact 的 `.switchToLatin`/`abc` 键帽变动分支已删除。根据用户新增授权，iPad footer 使用六键 `[globe][emoji][dictation][space][123][hide]`；`.dictation` 必须触发复用 `LingxiIOSVoice` 的本地录音/识别并将最终文本上屏，不能是无动作装饰键。公开 API 不提供扩展启动系统听写，因此不绘制第二个 UIKit 听写键，也不调用私有 API。
- 新的 756pt 精确目标为 `/Users/zouguojun/Desktop/Screenshot iPad mini (A20 Pro) 11-18-2026 at 11.22.36 AM.png`；每次修改后必须当前构建安装到 mini、确认 picker 中 Lingxi 高亮、截图、运行 `compare-ipad-panels.py` 并检查 `difference.png`/`metrics.json`。系统拼音或旧构建截图不算验收证据。
- 所有操作控件由同一布局产生可见、hit、AX 几何；不添加只有外观、没有动作的系统按钮。
- 所有代码在 `/Volumes/TBU/Workspace/Lingxi-ipad-keyboard-alignment` 工作树执行。基于本地 `main` 的 `0d12ed22`，包含此前未推送的词库修复；不重置到 `origin/main`。完成验证后按仓库工作流 `--ff-only` 合入 main；不推送。
- 写测试前读取适用的测试 skill；执行前读取 `executing-plans` 与相关 iOS 测试指南。现有 gstack bootstrap 不可用，不修复/升级个人工具作为本任务前置。

## Review Focus

1. 滑动后的手指抬起不得误插入原先触碰的 emoji；Task 3 的真实生产触摸测试覆盖。
2. 搜索无结果、末尾分类和长颜文字不得生成整行“拼音”兜底或越界 hit；Task 3 覆盖。
3. 组合中进入面板、类别切换、返回拼音必须保留已有结算/拒绝旧 epoch 规则；Task 3 路由回归覆盖。
4. 756→834→1032 尺寸变化和 safe area 改变时，滚动偏移须夹紧，底栏保持可点击；Task 3 布局参数测试覆盖。
5. 参考图文件、错误键盘身份或旧构建不能混入验收；Task 1 工具测试与 Task 4 安装收据覆盖。

## File Structure

- `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift`：iPad 分支选择；继续负责行放置、装饰和命中框。不重写 phone 分支。
- 新建 `apple/ios/Sources/LingxiIOSLayout/IPadPanelGeometry.swift`：测量后的 iPad 数字/符号 profiles 与 emoji/颜文字网格。避免继续扩张已有约 600 行的 Geometry 文件；仅提取此次新增的职责。
- `apple/ios/Sources/LingxiIOSLayout/KeyboardLayout.swift`：增加可选 iPad 面板元数据与滚动输入，将可见面板按键纳入现有 `keys`。
- `apple/ios/Sources/LingxiIOSLayout/KeyboardKey.swift`：仅增加实际需要的面板搜索动作；保留现有 literal、类别和层切换动作。
- `apple/ios/Sources/LingxiIOSLayout/KeyboardInputState.swift`：可选搜索开启状态，默认值维持 phone 现状。
- `apple/ios/LingxiKeyboard/{KeyboardRootView,KeyboardInteractionRouter,LingxiKeyboardViewController,KeyboardAccessibility,KeyboardKeyView}.swift`：消费统一面板布局、接线滚动/搜索、按测量值绘制。仅当高度测量确有需求才修改 controller 的 iPad 面板高度选择；字母层高度不变。
- 新建 `apple/ios/Tests/LingxiIOSLayoutTests/IPadPanelLayoutTests.swift`；扩充现有 `Tests/LingxiKeyboardTests/KeyboardInteractionRouterTests.swift`、`KeyboardAccessibilityTests.swift` 和现有生产触摸测试文件（先用 `rg --files` 确认文件名）。
- 新建 `apple/ios/Scripts/compare-ipad-panels.py` 和 `apple/ios/Tests/Tooling/test_ipad_panel_visuals.py`：实际安装截图比较；旧 `compare-ios-visuals.py` 继续负责其历史 hostless/字母证据，不改变历史结果含义。
- `docs/eval/assets/2026-11-18-ipad-keyboard-alignment/`：原始参考、裁切、测量 JSON、逐轮收据/差异图及 SHA 清单。
- `docs/eval/2026-11-18-ipad-keyboard-alignment.md`：最终验证结果、残差与范围限制。

---

### Task 1: 固定原生基准与可复现截图比较

**Files:**
- Create: `apple/ios/Scripts/compare-ipad-panels.py`
- Test: `apple/ios/Tests/Tooling/test_ipad_panel_visuals.py`
- Create: `docs/eval/assets/2026-11-18-ipad-keyboard-alignment/reference-manifest.json`
- Update: 已批准 spec 的实测附录（事实修订标记日期）。

**Interfaces:**
- CLI: `python3 Scripts/compare-ipad-panels.py --reference REF --actual ACTUAL --reference-box X Y W H --actual-box X Y W H --output OUT`；裁切框单位为原始图片像素。
- Produces: `overlay.png`、`difference.png`、`side-by-side.png`、`metrics.json`。JSON 含两图 SHA256、框/尺寸、meanAbsoluteChannelDifference、fractionPixelsDifferent、maxChannelDifference、每个语义键的矩形与 glyph ink bounds 差异（有测量映射时）；残差非零不自动判通过。
- Manifest: profile、runtime、UDID、host bundle/字段、原生键盘身份、截图 scale、panel、原图 SHA、键盘全表面框、逐键 label/Unicode scalars/secondaryLegend、原始像素矩形和对应 action。手工确认歧义字形；不从栅格猜测 Unicode 即宣称精确。

- [x] **Step 1:** 读取 iOS 原生测试指南，核对用户七张 Desktop 原图身份；保留所有原图，分别标 native / Lingxi-before。尤其 `11.47.42 PM` 为完整三行原生符号，`12.03.56 AM` 才是旧 Lingxi 宽拼音缺陷。
- [x] **Step 2:** 从同版本 756/834/1032 设备采集原生 123、`#+=`、emoji。记录键盘 picker 身份及面板切换动作；用 Python 测量所有行和逐键边界。若设备/runtime缺失，先列出确切阻塞，不虚构数字写入 profile。
- [x] **Step 3:** 写失败测试 `test_identical_crop_is_zero`、`test_one_pixel_change_is_counted`、`test_size_mismatch_refuses_resampling`、`test_out_of_bounds_crop_fails`、`test_reference_is_never_overwritten`。小型临时 RGB 图断言：同图不同像素比例 0；4×4 图一个像素改变比例 1/16；不相等尺寸抛 ValueError/CLI 非零；reference 输入 SHA 不变，拒绝 output 覆盖其目录/文件。
- [x] **Step 4:** 在 `apple/ios` 执行 `python3 -m unittest discover -s Tests/Tooling -p test_ipad_panel_visuals.py`，确认因工具缺失而失败。
- [x] **Step 5:** 实现上述 CLI；使用 Pillow 原尺寸 crop / ImageChops.difference / Image.blend。只允许独立裁切坐标，不实现自动形变配准。输出既含键盘全表面位置误差，也含局部控件误差；不得只报平均像素差。
- [x] **Step 6:** 重跑工具测试通过，并对修改前已安装 Lingxi 截图生成首份比较，检查叠图与差异图确实暴露现有差距。
- [x] **Step 7:** 将所有目标尺寸的逐键数据及系统动作映射追加 spec 测量附录。麦克风/撤销/重做若无现有公开可用动作，记录具体 API 与实验结果，再提交范围冲突供用户裁决，禁止画假按钮或静默省略；不能用静态图决定语义。
- [x] **Step 8:** `git diff --check`，提交 `test(ios): add iPad panel comparison baselines`（只 stage 本任务文件与 spec）。

### Task 2: 用显式 iPad profiles 替换数字/符号切分

**Files:**
- Create: `apple/ios/Sources/LingxiIOSLayout/IPadPanelGeometry.swift`
- Modify: `KeyboardGeometry.swift`、必要的 `KeyboardKeyView.swift`
- Test: `apple/ios/Tests/LingxiIOSLayoutTests/IPadPanelLayoutTests.swift`

**Interfaces:**
- `IPadPanelGeometry.rows(mode: KeyboardLayoutMode, width: Double, action: KeyboardReturnAction, state: KeyboardInputState, policy: KeyboardLiteralPolicySnapshot) -> [KeyboardGeometry.Row]`。
- `KeyboardGeometry.presentedRows(...)` 仅在 compact/full iPad 且指定 panel 层分派到此函数；`.alphabet`、phone/nine-key 路径保持原调用。
- 字形、动作、键宽、行高、顶部/底部与副字符的精确值消费 Task 1 实测附录，不能消费旧设计草图。

- [ ] **Step 1:** 新增参数化 Swift Testing：`iPadNumericRowsMatchNativeMeasurements`、`iPadSymbolRowsMatchNativeMeasurements`，参数为三种尺寸×numbers/numbersMore/symbols，逐项断言行数、action、label、secondaryLegend、visualFrame 与测量 JSON 派生的常量；使用 `layoutTraits`、`layoutFrame` 现有 helper。
- [ ] **Step 2:** 添加 `iPadPanelHitsAndAccessibilityShareGeometry`：每个 hit 包含自身键面、可见 bounds 内且 AX==hit，任意同层控件 hit 交集面积为 0，ID 唯一；`iPadSymbolsHaveNoFallbackAlphabetRows` 断言符号内容行均为实测内容且无 `.alphabet` 整行。
- [ ] **Step 3:** 在 `apple/ios` 执行 `swift test --filter IPadPanelLayoutTests`，确认当前旧布局断言失败。
- [ ] **Step 4:** 实现每个实测 iPad profile 的显式 Row；选择 `.numbersMore` 的目标语义依据 Task 1，而不是无依据新增另一套 123。用现有 `state.literal` 保留 width/engineKeys 策略；只在必要的展示字段将目标 glyph 与动作分开。副字符不能向用户承诺未实现的 alternate action。
- [ ] **Step 5:** 同包重跑目标测试与已有 `swift test --filter LingxiIOSLayoutTests`，通过后执行一次下述视觉迭代协议。修改任何绘制/布局常量后重新执行截图协议，再依据差异决定下次改动。
- [ ] **Step 6:** 实际触摸每行代表字符、删除、123↔`#+=`、返回拼音、空格及 return/search；核对屏幕标签和上屏文字。保留输出与收据。通过后提交 `fix(ios): align iPad numeric and symbol panels`。

### Task 3: iPad emoji/颜文字共享 viewport、分组、搜索与滚动

**Files:**
- Modify: `IPadPanelGeometry.swift`、`KeyboardLayout.swift`、`KeyboardKey.swift`、`KeyboardInputState.swift`
- Modify: `KeyboardRootView.swift`、`KeyboardInteractionRouter.swift`、`LingxiKeyboardViewController.swift`、`KeyboardAccessibility.swift`
- Test: `IPadPanelLayoutTests.swift`、现有 router / touch / AX 测试。

**Interfaces:**
- 新增纯元数据 `IPadPanelLayout: Equatable, Sendable`：`viewport: KeyboardRect`、`contentHeight: Double`、`scrollOffset: Double`、`sections: [Section]`、`searchFrame: KeyboardRect?`；`Section` 含 `title: String`、`frame: KeyboardRect`。所有可操作按键仍在 `KeyboardLayout.rows` / `keys`，不在元数据中再造另一份按钮集合。
- `KeyboardLayout` 增加 `iPadPanel: IPadPanelLayout?` 与 `make(..., panelScrollOffset: Double = 0)`；非 iPad 面板返回 nil。
- `KeyboardInteractionRouter` 增加 `private(set) var panelScrollOffset = 0.0`、`func setPanelScrollOffset(_ value: Double, maximum: Double)`；只改本地面板展示，不操作引擎或文档。layout 自身也根据内容夹紧偏移。
- `KeyboardKeyAction` 增加 `.panelSearch`；`KeyboardInputState` 增加 `panelSearchPresented: Bool = false`，`replacing` 同步支持。仅 iPad 用该状态控制展开；phone 常驻搜索不变。
- 原有 `setEmojiSearchText(_:)`、`.emojiCategory(Int16)`、`.emoji/.emoticons/.alphabet` 继续承担查询和导航；进入/离开面板、改查询/分类重置偏移，分类保持当前 emoji/颜文字层。搜索结果按当前 layer 查询。

- [ ] **Step 1:** 添加失败布局测试 `iPadPanelsUseMeasuredDensity`（三尺寸实测网格/底栏）、`iPadPanelSearchIsOptIn`（默认 searchFrame nil，打开后非 nil）、`iPadEmptySearchHasNoFallbackKeys`（不存在的 query 无 literal、无伪拼音行，但仍有返回/清空/分类导航）、`iPadPanelScrollClampsAcrossSizes`（0、负值、极大值及 safe area 改变）。断言截断单元格的 hit 与 AX 只在 viewport 内，底栏不参与内容滚动。
- [ ] **Step 2:** 添加 router 失败测试：`panelSearchAndCategoryResetScrollWithoutChangingLayer`、`panelEntryStillSettlesCandidateExactlyOnce`，复用现有 Session fixture；新增生产 touch 测试 `verticalPanelDragDoesNotInsertOriginalLiteral`，调用真实 beginTouch/moveTouch/endTouch，断言上屏记录空、滚动偏移改变。新增 AX 测试：可见 literal 完整标签和 frame，滚出 viewport 的条目不出现；搜索按钮与实际 UITextField 不产生重复可聚焦元素。
- [ ] **Step 3:** 运行纯布局测试及 Xcode 对应 keyboard/router/touch/AX 测试，确认失败原因是缺少接口或当前行为不符。
- [ ] **Step 4:** 实现上述接口。网格数据复用现有目录全分类分页接口，计算稳定内容索引身份，生成分组标题和 viewport 内可见 keys；emoji 与长颜文字分别选实测/可读列宽，长内容保持完整 AX 名称。空结果输出空态文本，禁止通用 nonEmpty 回退。现有 phone 28/45/30 item 分页不变；iPad 不再依赖 router 中写死的 phone pageSize。
- [ ] **Step 5:** Root 按 layout 的 viewport 裁剪绘制、绘制分组标题与固定底栏；竖向拖动连续更新 router 偏移并抑制点击。controller 将 panelScrollOffset 传入 make；AX 由同一可见 keys 和 searchFrame 生成。搜索只在用户启用后展示实际字段，查询不会写入宿主文档。尺寸改变后回收过时 contact，使用夹紧后的偏移。
- [ ] **Step 6:** 重跑目标测试。按视觉迭代协议采集 emoji 和颜文字默认/分类/搜索/空结果/滚动状态；每轮改动后立即重新截图比较。颜文字没有同内容的 Apple 目录基准，使用已测 emoji 的容器/底栏规范与 Lingxi 原有条目分别验证；报告明确内容差异，不能把不同内容像素自动掩掉。
- [ ] **Step 7:** 三尺寸真实触摸：进入→类别→搜索→插入→删除→返回拼音，另测拖动取消插入及长颜文字。检查 phone 与 iPad 字母层回归通过后提交 `feat(ios): align iPad emoji and kaomoji panels`。

### Task 4: 安装验证、残差清理与交付

**Files:**
- Update: `docs/eval/assets/2026-11-18-ipad-keyboard-alignment/`
- Create: `docs/eval/2026-11-18-ipad-keyboard-alignment.md`
- Update: 此计划复选框和 spec 实测附录。

**Interfaces:**
- 消费 Task 1 的不可变原图/manifest 与 compare CLI；消费 Task 2/3 的 production layout。
- 输出每个 profile×panel 的原始 screenshot、keyboard picker 身份、构建/App 扩展 hash、SHA 清单、几何/glyph/像素差异和实际触摸结果。

- [ ] **Step 1:** 在 `apple/ios` 运行 `python3 -m unittest discover -s Tests/Tooling -p 'test_*.py'` 与 `swift test`；对真实 UIKit/router/AX 使用 `Scripts/run-ios-gates.sh --simulator --current-receipt RECEIPT --destination EXISTING_UDID`（读取脚本帮助，收据必须来自本分支当前构建）。所有失败先修复并复测，不把 fail 当 skipped。
- [ ] **Step 2:** 三种实际 iPad simulator 各安装当前构建并完成全部面板截图/触摸矩阵。验收同 iOS/宿主/显示比例；不能用 iPhone runner 的 trait override 冒充 iPad runtime 截图。
- [ ] **Step 3:** 按差异图逐轮清理剩余边缘、间距、字号、副字符、底栏、标题误差。每轮保留图片与指标历史；若公开 API 无法消除差异，先展示具体残差和证据等待用户裁决，不标记视觉验收通过。
- [ ] **Step 4:** 报告全部已验证与未覆盖条件、几何/字形/材质剩余误差、检查命令/exit code、真实设备是否测过。现有启动延迟及词库下载安装不是此次修复，不夹带修改。
- [ ] **Step 5:** `git diff --check`、检查 staged diff 无用户配置/词库/API key。提交 `docs(ios): record iPad panel alignment verification`。只有验收通过才在主工作树 `git merge --ff-only ipad-keyboard-alignment`；若 main 已前进，先审阅分歧而非 reset/force。验证 main clean；不推送。

## 每轮视觉迭代协议（Task 2/3 每轮必须执行）

1. 在当前工作树按 `Scripts/build-ios.sh --help` 使用 signed simulator lane 与明确 UDID 生成当前构建/receipt；沿用现有本地签名，不输出凭据。用 `simctl install` 安装；缺词库时使用已完成的 `copy-simulator-dictionaries.py` 和独立源快照，不内置资源。
2. 重新获取 Device Hub 当前窗口/设备屏幕边界，确认目标 UDID；不要复用移动或最小化前的桌面坐标。键盘 picker 确认 Lingxi；记录安装扩展 hash 与 receipt。
3. 在同宿主字段激活目标 panel，`xcrun simctl io "$IPAD_UDID" screenshot "$ITERATION_DIR/actual.png"`。变量由当前矩阵任务明确设置，不使用含糊 `booted`。
4. 按 manifest 的原始像素框调用 Task 1 compare CLI。读取 metrics，并实际打开 side-by-side/overlay/difference 图片；先看完整表面顶边/高度，再看按键/字符。不得仅报“脚本运行成功”。
5. 若不一致，记录该轮具体差异、下一次修正及对应文件；完成下一轮代码改动后从第 1 步重来。测试/纯文档修改无需伪造 UI 截图；任何改变像素或交互几何的代码都必须走此协议。

## 计划自查

- 范围对应 Task 1 全尺寸参考、Task 2 数字/符号、Task 3 emoji/颜文字、Task 4 全矩阵交付。
- 明确纠正原生符号页误读；尚未测量的 834/1032 值由 Task 1 实测产生，不允许在编码步骤任意猜值。
- 接口的 state/scroll/search 参数一致，所有命中来自单一布局；phone 行为有回归测试。
- Review Focus 五项均在所属任务有具名断言；hostless 与安装截图证据严格标明。
- 截图残差不自动验收；麦克风/撤销等系统能力的具体冲突有明确前置验证和决策点。
