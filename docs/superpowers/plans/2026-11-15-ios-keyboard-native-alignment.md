# iOS Keyboard Native Alignment Implementation Plan

> **For agentic workers:** Read the linked design and handoff prompt first, use the available implementation/testing skills, and execute the checkboxes in order. This document is the next session's work; the planning session intentionally makes no product changes. Do not require another blanket design approval for this already requested continuation. Ask only if a new decision cannot be resolved from evidence or the agreed scope.

**Goal:** 在全拼、双拼、九宫格中补齐字母、数字、符号、emoji、颜文字切换及组合结算，并在公开扩展边界内继续修正原生布局余差。

**Architecture:** 保留 `KeyboardInputState`、纯布局与 `layout.keys` 共享绘制/命中/AX；router 管导航，Session 独占文字与结算。面板按 Layer 显式分派，不再以“非字母=符号”或九项模板兜底。先完成操作闭环，再调整状态相关高度和坐标。

**Tech Stack:** Swift 6、UIKit input extension、Swift Testing、Xcode 27.2、iOS 27.2 Simulator；保持现有 FFI event ABI，允许经后续用户明确授权修改 Rust engine composition semantics，禁止在 Swift 伪造引擎状态。

**Spec:** [操作与布局设计](../specs/2026-11-15-ios-keyboard-native-alignment-design.md)。

**Evidence:** [交互勘察](../../eval/2026-11-15-ios-keyboard-native-interactions.md)、[九宫格修复](../../eval/2026-11-15-ios-native-nine-key-ui.md)、[hosting 测量](../../eval/2026-11-15-ios-keyboard-host-sizing.md)。

## Global Constraints

- 已有修复 `1df7bb2b` 在 main。从启动时最新 main 新建短分支/worktree，例如 `keyboard-panels`；先核对 HEAD 与本地改动，不 reset 或覆盖其他会话。
- 本次规划时主目录另外有未跟踪 `2026-11-15-ios-input-layout.md` / `2026-11-15-ios-input-layout-design.md`，属于 `Lingxi-ios-input-layout` worktree；不提交、不删除、不重做其中配置拆分。重启时重新检查，不把这个快照当永远事实。
- L1 离线可用；键盘路径不联网，不打包词库，不加凭据/授权抽象。内部中英是 raw 结算，Globe 是系统切换；普通 Return raw 与“确认候选”分开。
- `showPinyinInCandidates` 默认 false，显式 true 尊重；可点击的拼音消歧始终独立。九宫格属于全拼，space 不得再标“双”。
- 不让可见控件落在 `layout.keys`/AX 之外；不在 router 直接写 proxy；不缓存旧 candidate/pinyin token 伪造选择。
- Backend follow-up（后续用户明确扩展本任务范围）：FFI8 映射/学习审计已通过；ASCII 数字继续组合现已由 Rust literal-position metadata 拥有，Rust composition/候选/学习语义可在不改 FFI ABI 下调整。不得让 Swift 拼接 marked tail。`mi` → `mi'` 已有测试；连续消歧高亮仍是单独未完成项。
- 不用 `advanceToNextInputMode()` 承诺指定 Emoji/英文。内部 emoji 是有限本地目录，提供真实导航，不画未实现的搜索/肤色/贴纸功能。
- 每个有意义的回归先证明失败、实现后通过。Swift/ UIKit 测试在 `apple/ios` 运行；不套用本仓无关 Bun/TypeScript 检查。每次提交只纳入本任务文件；最终本地合 main，不 push。

## Review Focus

1. **结算副作用：** emoji 入口候选确认一次；失败不切层；数字/符号仅进入不结清；内部中英 raw；literal 不重复旧组合。
2. **导航闭环：** 每种 scheme/language 的入口、返回、数字更多、符号、emoji/颜文字都有实际操作；无隐藏的 symbolRows 兜底。
3. **瞬态生命周期：** 展开候选、scroll、held shift、触摸、delete repeat 与切方案/重新激活交互；失败保持旧状态。
4. **模型一致：** 纯布局、绘制、命中与 AX 同源，动态高度/单个跨行确认 target/大字与 iPad 不回退。
5. **证据真实性：** 原生与 Lingxi 同设备/宿主/坐标；安装版本确认；逐步检查键盘菜单；剩余后端语义和几何余差写清楚。

## Task 1 — 建立当前基线并补齐操作参照

**Files:** Read `apple/ios/LingxiKeyboard/{KeyboardInteractionRouter,KeyboardSession,KeyboardRootView,LingxiKeyboardViewController}.swift` and `apple/ios/Sources/LingxiIOSLayout/{KeyboardInputState,KeyboardGeometry,KeyboardLayout,KeyboardKey}.swift`; update the linked spec/eval only when new observations change it.

- [ ] 核对 main、worktree、未提交内容及设备。创建自己的 worktree；先读 `CLAUDE.md`、父目录与子目录适用规则及相关技能。本轮技能路径是 `~/.agents/skills/xcode-devicehub-ios-testing/SKILL.md`，以重启时可用技能为准。
- [ ] 从 `1df7bb2b` 的既有结果开始：Swift Package 278、Keyboard 144、App 69 通过。这是历史基线，不是重启后新验证。先运行 `cd apple/ios && swift test`，记录当前数量与结果，避免误归因。
- [ ] 固定同一个测试宿主和原生输入法，逐步截图补录：全拼/双拼字母→数字→符号→emoji→返回；九宫格标点快捷键 idle/composing/第二次点击/关闭；颜文字入口结算；内部 Latin 往返。不确定的行为必须先局部实验，不猜。
- [ ] 对照已归档证据更新转换表。已有约定可直接实施；仅对未采样的快捷标点细节补实测。若原生不可达，记录系统键盘配置/宿主条件，不把切错键盘的截图当证据。
- [ ] 确认有限本地 emoji 目录范围、返回当前语言 alphabet、scheme 成功后 Chinese/alphabet 的契约。不要为此新建架构审批流程。

**Commands**（示例 UDID；启动时先用 `xcrun simctl list devices booted` 核对）：

```sh
cd /Volumes/TBU/Workspace/Lingxi
git status --short
git worktree list
git log -3 --oneline
git worktree add -b keyboard-panels ../Lingxi-keyboard-panels main
cd ../Lingxi-keyboard-panels/apple/ios
swift test
xcrun simctl list devices booted
```

**Checkpoint:** 有可重放的动作序列及前后文字/marked text/当前层；无未经说明的系统键盘替代。仅有证据变更时提交 `docs(ios): record keyboard transition baseline`，否则不造空提交。

## Task 2 — 修复 emoji/颜文字入口的候选结算

**Files:** Modify `apple/ios/LingxiKeyboard/KeyboardLiteralPolicy.swift`, `KeyboardSession.swift`, `KeyboardInteractionRouter.swift`; test `apple/ios/Tests/LingxiKeyboardTests/{KeyboardSessionTests,KeyboardInteractionRouterTests}.swift`.

**Interface:** `KeyboardHostCommand.case settleCandidate`; `KeyboardSession.perform(_:nowMs:)` 复用已有私有 `settle(.candidate, engine:nowMs:)`。router 入口成功后才更新 Layer。

- [ ] 先在 router 实际路径写回归：有组合及候选 → `.key(.emoji)`，此时宿主已是候选文本、无 marked text、frame 无组合；尚未点 emoji。对 `.emoticons` 同样验证。
- [ ] idle 入口不写宿主；结算后仍有组合/engine 报错时不换层、不插入空字符串、不追加 raw，旧文本仍一致。用现有 scripted engine 与 UIKit proxy host，避免另造全局 mock。
- [ ] **RED：** 用下方 focused 命令跑，当前实现应在“入口已确认候选”断言失败；保存失败证据。不要让 test 因 fixture 缺失而“代替”语义失败。
- [ ] 增加 `.settleCandidate` 并处理；复用 session 的候选结算，不能 `.literal("")` 或重复发 space。确认尚有组合时沿用 `.compositionNotSettled`。
- [ ] **GREEN：** 同组通过；同时跑原有 `languageLayerAndWidthTransitionsAreRealAndLayerChangesDoNotSettle` 和 confirmation/ordinaryReturn 回归，数字/符号切层、中英与 Return 语义不变。
- [ ] 提交 `fix(ios): settle composition before emoji panels`。

## Task 3 — 明确切层状态、返回与方案重置

**Files:** Modify `apple/ios/Sources/LingxiIOSLayout/{KeyboardInputState,KeyboardKey}.swift`, `apple/ios/LingxiKeyboard/{KeyboardInteractionRouter,LingxiKeyboardViewController}.swift`; test `KeyboardInteractionRouterTests.swift`, `KeyboardLifecycleTests.swift` and layout state tests.

**Interfaces:** `.numbersMore` Layer/action；必要时 `panelPage: Int` / `.panelPage(Int)`；router 私有 `transition(to:nowMs:) throws(KeyboardSessionError)` 负责真实转换，不新增导航服务。

- [ ] 用真实 router 测试 alphabet→numbers→numbersMore→emoji→alphabet，Chinese/Latin 各自返回；page 出入复位、language/scheme/width 保留符合设计。覆盖候选展开、pinyin/candidate scroll、held shift、一次性 uppercase 和 caps 的策略。
- [ ] 单独测试切方案成功从旧 Latin/emoji 回到 Chinese/alphabet/lower，并保留新的 scheme；失败时旧 scheme、language/layer、宿主文本一致。复用 controller 实际 `selectScheme` 路径，不能只测配置 reducer。
- [ ] **RED：** 证明当前 switch 仅改 layer、scheme 保留旧 router 状态的断言失败。新增 case 导致的编译错误只能作为接口未实现证据，仍需有行为断言。
- [ ] 集中成功后清理；结算失败前不修改 UI 状态。width 切换不顺带结算；中英仍 raw；字母返回不误调用 switchToLatin。
- [ ] **GREEN：** state/router/controller 回归通过；不增加持久化面板状态、不改配置 schema。
- [ ] 提交 `fix(ios): make keyboard panel transitions explicit`。

## Task 4 — 实现各面板及所有方案的入口

**Files:** Modify `apple/ios/Sources/LingxiIOSLayout/{KeyboardGeometry,KeyboardLayout,KeyboardKey}.swift`, optional new `KeyboardPanelCatalog.swift`; modify `apple/ios/LingxiKeyboard/{KeyboardRootView,KeyboardKeyView,KeyboardAccessibility}.swift` when needed; test `apple/ios/Tests/LingxiIOSLayoutTests/{KeyboardLayerTests,KeyboardLayoutTests}.swift`, `KeyboardAccessibilityTests.swift`.

**Layout interfaces:** rows/bottomActions 都并入现有 `layout.keys`；header 标点条如需新增 `panelKeys`，也并入该集合。目录仅提供 value/可读 label/有限分页；无网络/数据库。

- [ ] 扩展当前只测 alphabet/numbers/symbols 的矩阵：quanpin/xiaohe/nineKey × Chinese/Latin × 所有 Layer，覆盖 402/440 pt 与代表性 iPad。对每个面板断言必需入口/返回/导航以及 actual action，而非只见 space 就算可达。
- [ ] 添加当前 `.emoji` 在非九宫格仍生成 symbolRows 的回归；emoji 面板必须有真实多标量 String、可读 label 和返回，不能含拼音选择/分隔辅助键。确认组合 candidate token 与本地项目不混用。
- [ ] **RED：** 先证明现有入口缺失、面板内容错误或数字更多缺失。补齐 `.numbersMore`、独立 numeric/symbol/emoji/emoticon 分派；九宫格专用数字按实测 0/标点/空格位置与更多，完整符号用完整键盘布局。
- [ ] 为 26 键全拼/双拼及内部 Latin 加可见 emoji、数字和内部中英入口，保留 Globe、长按方案菜单及可触尺寸；不要只给九宫格提供功能。
- [ ] 快捷标点按 Task 1 冻结的行为提交一次默认标点并展示本地条；换页/关闭不重复插入。符号项通过既有 literal policy；保留候选/消歧身份边界，禁止伪造 engine items。
- [ ] 完成本地 emoji/颜文字分页或类别按钮、删除、字母返回；分页按钮切换内容不写宿主。没有搜索实现时不画搜索框。用真实目录测输出与 AX label，不复制实现数组当测试 oracle。
- [ ] **GREEN：** 验证视觉 frame 在 hit frame 内、hit frame 在 root 内、目标不重叠、所有项目出现在 `layout.keys` 和 AX；九宫格跨行确认仍是单 target，unsupported fallback 仍只有可用系统出口。
- [ ] 提交 `feat(ios): complete keyboard panels and navigation`。

## Task 5 — 验证触摸、展开与重激活生命周期

**Files:** `apple/ios/LingxiKeyboard/{KeyboardRootView,KeyboardInteractionRouter,LingxiKeyboardViewController}.swift`; existing `KeyboardLifecycleTests.swift`, `KeyboardInteractionRouterTests.swift`, `KeyboardAccessibilityTests.swift`.

- [ ] 用 RootView begin/move/end API 重现：持有字母/删除，另一操作切面板，再回原层，旧 touch up 不写文字，repeat 取消。先证明实际失败；若现有 contacts 检查已足够，不增加多余 epoch。
- [ ] 展开候选后切数字/emoji/语言/方案，新面板导航不能被展开面板盖住；同层分页/AX 激活也覆盖。取消触摸应在真正转换时完成，失败不能留下 held shift。
- [ ] 复用 `cancelTouches` 与现有 delete repeat owner；只在现有取消路径不足且有测试证明时增加局部机制，不新增全局 coordinator。
- [ ] 重激活/宿主焦点变化后回归现有 session/lease 逻辑。只验证所需状态，不共享 composition、不删 deactivate、不顺带做启动性能优化。
- [ ] **GREEN：** 实际代理文本与 marked text、Session.frame、UI层一致，AX 激活与 touch action 结果相同；提交 `fix(ios): clear transient keyboard panel state`（仅确有改动时）。

## Task 6 — 统一状态相关高度，定位 3/4 pt 余差

**Files:** `apple/ios/Sources/LingxiIOSLayout/{KeyboardGeometry,KeyboardLayout}.swift`, `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`, layout/lifecycle tests；更新验收报告。

**Interface:** `KeyboardLayout.phoneContentHeight(canvasWidth:scheme:inputState:)` 默认 state 为 `.init()`；布局和 controller 选用同一状态规则、同一高度 owner，root 仍四边约束。

- [ ] 先记录每层实测的 view/root/window 屏幕 frame、safe area、高度约束与可见 key frame，覆盖 Chinese9、Latin、symbols、emoji。诊断日志不含输入文字，测试完成后移除临时输出。
- [x] 用原生/Lingxi 屏幕像素边界对照定位布局余差：402pt 九宫格同高/pitch、整组约 −3pt；440pt 26键同高/pitch、整组约 +7pt，footer 约 72/75pt 与 82/75pt 随设备变化。根因相关性指向宿主 content origin/footer reservation，不是行高；没有证据支持统一高度常数修正，因此未改 metrics。26键旧约 4pt 差异本轮未重新采样，不能与 440pt 读数合并声称已消除。
- [x] 通过公开边界尝试寻找可跨设备调整的 footer/origin owner；未发现可证实的统一调整点。报告仍明确这是测量定位，不声称 UIKit API 不可能做到。
- [ ] 同一设备完成 scheme/layer 全矩阵 view/root/window/safe-area 与键坐标测量；保留未测量面板的列表。
- [ ] 提交 `fix(ios): align keyboard panel sizing` 仅在有不引入跨设备回退的修复时执行；否则记录余差而不作无依据偏移。

## Task 7 — 全量验证、证据与 main 交接

**Files:** 更新 `docs/eval/2026-11-15-ios-keyboard-native-interactions.md` 或新增执行日期报告及 assets；更新本计划勾选与未完成项。不得改写旧报告成未发生过的成功。

- [x] 跑完整 Swift Package、Keyboard 与 App targets。Swift Package 281 tests、全 Debug Xcode scheme 249 passed / 0 failed；Rust engine/FFI 全量结果和各阶段 RED/GREEN 见续作状态与执行报告。
- [x] 九种方案均有真实键盘 UI/AX 布局覆盖；实机 GUI 七种双拼、全拼、九宫格均验证代表流程。440pt 与 iPad、深色/高对比已有宿主验证；VoiceOver 只确认焦点，系统手势激活仍未确认。
- [x] 验收报告记载 build/UDID/截图与操作证据；分列已实现 Rust mixed literal、未实现的连续消歧及未解决几何余差。没有真机、Release 性能或 OS 可见延迟结论。
- [ ] 最新 mixed-literal archive 安装后在 Files 重放数字、候选确认及 emoji 结算；本次 DeviceHub frame 与可见画面坐标不一致，尚未确认。
- [ ] 自审 diff、`git diff --check`、manifest 所有 SHA 与 JSON/文档链接；提交本次 backend/validation follow-up 并本地 fast-forward 合 main，不 push、不清其他 worktree。

## 可复用的验证命令与故障恢复

所有命令从**执行 worktree 的 `apple/ios`**运行。下面路径是本机已验证环境快照，重启先核对；结果目录每次用新后缀，`xcodebuild` 不接受已存在的 result bundle。

```sh
swift test
bash Scripts/prepare-ios-ffi-tests.sh
mkdir -p /tmp/lingxi-keyboard-panels
LINGXI_IOS_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/core/target/aarch64-apple-ios-sim/release/libffi.a \
xcodebuild -project LingxiIOS.xcodeproj -scheme LingxiIOS -configuration Debug \
  -destination 'platform=iOS Simulator,id=CE492DAC-44A0-4953-A567-795F4AA405FF' \
  -derivedDataPath /tmp/lingxi-keyboard-panels/DerivedData \
  -resultBundlePath /tmp/lingxi-keyboard-panels/router-red.xcresult \
  -only-testing:LingxiKeyboardTests/KeyboardInteractionRouterTests test \
  > /tmp/lingxi-keyboard-panels/router-red.log 2>&1
```

新回归跨多个 suite 时去掉 test-class 后缀。全量用新 `.xcresult` 路径，改为：

```sh
LINGXI_IOS_FFI_ARCHIVE=/Volumes/TBU/Workspace/Lingxi/core/target/aarch64-apple-ios-sim/release/libffi.a \
xcodebuild -project LingxiIOS.xcodeproj -scheme LingxiIOS -configuration Debug \
  -destination 'platform=iOS Simulator,id=CE492DAC-44A0-4953-A567-795F4AA405FF' \
  -derivedDataPath /tmp/lingxi-keyboard-panels/DerivedData \
  -resultBundlePath /tmp/lingxi-keyboard-panels/final.xcresult \
  -only-testing:LingxiKeyboardTests -only-testing:LingxiAppTests test \
  > /tmp/lingxi-keyboard-panels/final.log 2>&1
xcrun simctl install CE492DAC-44A0-4953-A567-795F4AA405FF \
  /tmp/lingxi-keyboard-panels/DerivedData/Build/Products/Debug-iphonesimulator/Lingxi.app
xcrun simctl launch CE492DAC-44A0-4953-A567-795F4AA405FF com.apple.DocumentsApp
xcrun simctl io CE492DAC-44A0-4953-A567-795F4AA405FF screenshot /tmp/lingxi-keyboard-panels/final-host.png
```

- FFI fixtures 缺失会报 `The file “ffi-fixtures” couldn’t be opened because there is no such file.`。先运行 canonical `prepare-ios-ffi-tests.sh`；已验证 sample/builder 相同且 guard 不宜重复编译时，可复制主 worktree 的 `.build/ffi-fixtures` 到执行 worktree 同路径，并记录来源。不得用用户词库替代。
- 本地已有 archive 可复用的前提是 Rust/ABI 未改；若不存在或 ABI 变更，按 iOS build skill 的 simulator build 路径准备，不从设备 arm64 archive 偷换。构建 scheme 是 **LingxiIOS**，不是 Lingxi。
- GUI taps 必须前台 `bash` 执行并截图确认，context-mode 中的 GUI 子进程曾出现未送达。旧脚本 `/tmp/lingxi-keyboard-height/tap.py` 和 DeviceHub 手机坐标都可能失效，先重新识别窗口/AX与截图。菜单行坐标随当前键盘改变，不能复用一串盲点。
- 安装后可能短暂显示旧键盘快照；先等稳定并核对 binary/截图，避免误判为构建未更新。键盘不弹先看宿主焦点与 Simulate Hardware Keyboard，不反复重启 DeviceHub。
- Mac 锁屏时不要尝试解锁或改安全设置。此类 GUI 阻塞需报告缺项；可继续纯测试/文档工作，不伪造视觉验证。

## 本轮计划自审记录

- 覆盖：视觉余差与操作逻辑均有专门任务，包含全拼/双拼/九宫格、内部 Latin、数字更多、符号、emoji/颜文字、标点、方案与触摸生命周期。
- 类型与边界：新的 candidate-only command 放在 Session；面板 action 是本地值；layout.keys 为唯一目标集合；无第二配置事实源。
- 比例：仅为已确认问题增加状态与局部导航；不预建历史栈、插件框架、emoji搜索服务、第二引擎或全局代际协议。
- 证据：明确 native 数字继续组合属于后端差异；ABC 系统英文不覆盖内部中英契约；3/4 pt 为待定位测量，不宣称公共 API 已到极限。


## 2026-11-16 续作状态

本节覆盖最初 implementation 计划提交后的用户续作授权；它是本计划中“复用 FFI、不变更 Rust 算法”旧边界的明确后续扩展，不回写成最初执行时已包含的范围。

- Mixed numeric literal 已实现：Rust `Composition` 保存位置标记，拼音 decoder 在标记处断开但原始 keys/marked text 保留；candidate assembly 仅对已标记 literal bound 开放 raw 混合候选；Backspace、NineKey pin undo、partial selection、Space candidate commit、raw Enter、learning provenance 和双拼显示边界均有 engine tests。
- iOS router 只在 Chinese composition + numbers panel + non-ASCII + auxiliary inactive 时将数字送作 literal `Char`；idle/Latin 保留直插。NineKey `Digit` 仍保留拼音数字语义。没有 FFI ABI 变更，也没有 Swift 合成 marked tail。
- 验证：Swift Package 281 tests；完整 Debug Xcode 249/249（device configuration 536 passed runs）；guarded Rust engine 296 passed，FFI 主库 279 passed / 1 ignored，其他集成组与 docs 通过；focused mixed literal tests 5/5，含八种全拼/双拼显示 literal 边界回归；九方案 rendered FFI integration 全通过。Engine scoped fmt 与 `git diff --check` 通过。全 workspace fmt 会要求重排未修改的 `ffi/host.rs` 与 `ffi/lib.rs`，未扩散格式改动。Simulator FFI archive SHA-256 `20b3f6938ea8d8d019dd8cfa8185b34ea2c03ea22f35269b78d77b80280ab00f`。
- 440pt 已有真实 Files GUI 路径和原生 26 键对照；新 archive 安装后只确认扩展可见，本轮 numeric literal 手动重放因 DeviceHub AX frame 与渲染坐标不匹配而未完成。VoiceOver activation 仍未确认。
- 几何实测显示 402 九宫格 −3pt、440 26键 +7pt 的整体位移反向，行高/pitch 匹配；残差与设备 footer/content origin 关联，但未找到可验证的统一公开调整，不改高度常数。26键旧约4pt差异仍不是新鲜对照。
- 完成报告与 manifest 后仅剩对实际新增代码/证据的 diff 自审、提交、在 `/Volumes/TBU/Workspace/Lingxi` 通过 `git merge --ff-only` 本地合并；严禁 push。未确认的手动 numeric GUI、VoiceOver 系统激活、26-key旧值和真机/Release-visible performance 必须留在 final limitations。
