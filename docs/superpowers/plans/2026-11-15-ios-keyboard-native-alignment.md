# iOS Keyboard Native Alignment Implementation Plan

> **For agentic workers:** Read the linked design and handoff prompt first, use the available implementation/testing skills, and execute the checkboxes in order. This document is the next session's work; the planning session intentionally makes no product changes. Do not require another blanket design approval for this already requested continuation. Ask only if a new decision cannot be resolved from evidence or the agreed scope.

**Goal:** 在全拼、双拼、九宫格中补齐字母、数字、符号、emoji、颜文字切换及组合结算，并在公开扩展边界内继续修正原生布局余差。

**Architecture:** 保留 `KeyboardInputState`、纯布局与 `layout.keys` 共享绘制/命中/AX；router 管导航，Session 独占文字与结算。面板按 Layer 显式分派，不再以“非字母=符号”或九项模板兜底。先完成操作闭环，再调整状态相关高度和坐标。

**Tech Stack:** Swift 6、UIKit input extension、Swift Testing、Xcode 27.2、iOS 27.2 Simulator；复用现有 Rust FFI，不变更 Rust 算法/ABI。

**Spec:** [操作与布局设计](../specs/2026-11-15-ios-keyboard-native-alignment-design.md)。

**Evidence:** [交互勘察](../../eval/2026-11-15-ios-keyboard-native-interactions.md)、[九宫格修复](../../eval/2026-11-15-ios-native-nine-key-ui.md)、[hosting 测量](../../eval/2026-11-15-ios-keyboard-host-sizing.md)。

## Global Constraints

- 已有修复 `1df7bb2b` 在 main。从启动时最新 main 新建短分支/worktree，例如 `keyboard-panels`；先核对 HEAD 与本地改动，不 reset 或覆盖其他会话。
- 本次规划时主目录另外有未跟踪 `2026-11-15-ios-input-layout.md` / `2026-11-15-ios-input-layout-design.md`，属于 `Lingxi-ios-input-layout` worktree；不提交、不删除、不重做其中配置拆分。重启时重新检查，不把这个快照当永远事实。
- L1 离线可用；键盘路径不联网，不打包词库，不加凭据/授权抽象。内部中英是 raw 结算，Globe 是系统切换；普通 Return raw 与“确认候选”分开。
- `showPinyinInCandidates` 默认 false，显式 true 尊重；可点击的拼音消歧始终独立。九宫格属于全拼，space 不得再标“双”。
- 不让可见控件落在 `layout.keys`/AX 之外；不在 router 直接写 proxy；不缓存旧 candidate/pinyin token 伪造选择。
- backend 待办：FFI8 方案/学习审计、数字继续组合、mi → `mi'` 后 choices 清空。此轮可记录和定位，不能悄悄扩成引擎重写。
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
- [ ] 把 `screenY = rootScreenY + localY` 和 root bottom 写入测量；判断差异来自 hosting 还是 local metrics。已知九宫格行高47/pitch54正确，只整体约−3 pt；26键约−4 pt。不要先给 metrics 加常数。
- [ ] 添加“scheme 相同而 panel/language 改变”高度/留白回归，再按测量修正 header/面板高度。若增加内容高导致 origin 上移，算清抵消关系。
- [ ] 同屏同坐标测量首行/末行/header/边距/分隔线/字体；402 pt 最终截图，440 pt复核。禁止将键盘 crop 平移后宣称屏幕坐标已一致；禁止绘制/命中/AX 越界。
- [ ] 如公开边界内仍无法解决，记录实际尝试、精确余差与限制证据；不凭猜测声称 UIKit 无法实现。保持已完成操作功能，不用未解余差阻塞交付。
- [ ] 回归大字/深色/高对比与代表性 iPad，theme semantic/材质不应只针对截图白色写死；提交 `fix(ios): align keyboard panel sizing`（仅确有修复时）。

## Task 7 — 全量验证、证据与 main 交接

**Files:** 更新 `docs/eval/2026-11-15-ios-keyboard-native-interactions.md` 或新增执行日期报告及 assets；更新本计划勾选与未完成项。不得改写旧报告成未发生过的成功。

- [ ] 跑完整 Swift Package、Keyboard 与 App targets。第一次语义 RED、各步 GREEN、最终全量结果均记录；不要用历史 278/144/69 代替当前运行。
- [ ] 安装最终 build，确认 extension 产物与安装版本一致；同一宿主实际操作字母→数字→更多→emoji→字母、字母→符号→字母、颜文字、中英、快捷方案、展开和确认。逐步记录宿主文本/marked text/当前层，并分别检查 composing 与 idle。
- [ ] 每个 scheme 都实际操作；至少九宫格与一种 26 键提供原生/Lingxi同坐标对照，440 pt/iPad/深色/高对比/VoiceOver标明实测或缺项。外观与文字顺序正确不等于引擎语义完全等价。
- [ ] 验收报告写当前commit/build/UDID/截图与操作证据；分列仍未处理的数字组合、FFI8/学习、消歧清空和任何几何余差。没有真机/Release/性能分位数就明确不声称。
- [ ] 自审 diff、`git diff --check`、文件归属、文档链接；提交 `docs(ios): verify keyboard panel interactions`。
- [ ] 所有本任务提交用 `git merge --ff-only keyboard-panels` 本地合 main；若 main 前进，先理解变化再按项目规则整合，不强制 reset。核对祖先关系和主目录改动；不 push、不清理其他 worktree。最终说明实现内容、验证及未做项。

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
- 执行状态：以上实现任务全部待下一会话执行；本轮文档提交不意味着任何 checkbox 已完成。
