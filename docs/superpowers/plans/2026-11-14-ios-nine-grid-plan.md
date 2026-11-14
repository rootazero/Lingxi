# iOS 九宫格输入法实施计划

> 对应设计：[`docs/superpowers/specs/2026-11-14-ios-nine-grid-design.md`](../specs/2026-11-14-ios-nine-grid-design.md)
>
> 工作树：`/Volumes/TBU/Workspace/Lingxi/.worktrees/ios-nine-grid`
>
> 本计划实现一个可验证的 iPhone 竖屏九宫格闭环：切换方案、输入数字、显示并选择拼音、选词、固定拼音、退格回退、空格/回车确认、分页和旧帧保护。它复用现有 Rust 词库/候选/学习、Swift 单画布交互和 `KeyboardSession` 生命周期，不先重写通用 InputRuntime。

## 全局约束

- 所有实现只发生在 `ios-nine-grid` 工作树；不得直接修改 `main`。
- Rust 是九宫格组合状态的唯一事实源。Swift 不保存数字串、切分结果、循环索引、超时状态或字典候选逻辑。
- 九宫格只扩展现有输入方案；全拼和双拼的行为、AI/L2/L3/L4 语义保持不变。
- 方案协议码追加为 `8`，现有 `0...7` 不变；内部规范名采用 `ninekey`，显示名采用本地化“九宫格”。未知方案、事件、保留位和非法 payload 必须在边界拒绝。
- 组合未完成时保持组合态：回车不提交；空格有候选时选择首候选；没有候选时不提交、不清空；固定前缀和剩余数字同样保留。
- `commit` 永远独立于显示拼音、preedit 和拼音选择；旧帧/旧候选/旧触摸不能作用于新 generation。
- 输入路径不得联网；沿用现有 App Group 资源和词库路径；不引入 Keychain。
- 每次执行 Cargo 命令前，第二行必须做内存 guard，使用当前环境允许的内存检查方式；内存不足时停止并报告，不用 swap 或删改系统文件规避。
- 不声称“完全复刻原生”。原生数值必须通过同一设备、方向、safe area、Dynamic Type 和键盘高度条件的观察测量后才可写入校准配置。
- 生成的 FFI 头文件必须由仓库现有 cbindgen 流程产生；不得手改生成头文件作为源码。

## 工作波次和依赖

### Wave 1：冻结跨边界契约，分两条线并行

- **Line 1 — Rust 九宫格核心**：实现 `InputScheme::NineKey`、数字到拼音的分段/候选选择、固定和回退语义，并让引擎 frame 暴露拼音选择。
- **Line 2 — 原生行为测量和 Swift 契约草图**：使用 Simulator/REA 可观察能力确认键盘高度、safe area、按键行列、候选/拼音反馈和触摸时序；同时整理 Swift 侧需要的值类型和测试夹具，但不绕过 Rust 写解码器。

Line 2 不依赖 Cargo，不能用静态 SDK 头文件推断按键几何。REA 对 Xcode SDK 本身只能确认公开 host contract；真正的原生参考来自系统键盘运行时的截图、可访问性树、输入结果和触摸时序。若当前环境无法启动系统键盘，记录为测量阻塞并保留显式校准来源。

### Wave 2：协议实现，依赖 Wave 1 的稳定字段

- **Line 1 — C ABI/FFI**：把 Rust 事件和 frame 可靠地编码给 Swift，更新严格校验、FrameStore、生成头和 ABI 测试。
- **Line 2 — Swift Shared/Layout 模型**：加入 `nineKey` 方案、digit/pinyin-choice 事件、frame choice 解码和纯值布局输入；测试可独立运行的布局、身份和旧帧拒绝。

两条线只通过计划中冻结的 ABI 字段协作；各自不得在另一条线的目录写代码。合并前先在各自工作树运行焦点测试，再在集成工作树验证。

### Wave 3：iOS 交互闭环

将九宫格 geometry、按键 action、拼音列、候选列和 `KeyboardSession` 路由接到现有 canvas。该波次依赖 Wave 2 的 Swift/C ABI 契约，但不改变现有 QWERTY 路由的行为。保留多指、气泡、无障碍、长按方案切换、删除重复和 system fallback。

### Wave 4：端到端验证、清理和交付

用真实 Rust FFI 运行集成流，执行原生测量对照、性能分位数、生命周期/AI 失败验证；删除被新 action/profile 取代且无调用点的旧映射；完成独立审查、合并、构建、提交和最终状态核验。

## Task 1：实现 Rust 九宫格输入方案和引擎语义

**目标**：让现有引擎在不复制字典逻辑的前提下理解数字串，并产生可用于候选/整句排序的拼音替代。

**修改文件**：

- `core/crates/pinyin/src/lib.rs`
- `core/crates/pinyin/src/scheme.rs`
- 新增 `core/crates/pinyin/src/nine_key.rs`
- `core/crates/pinyin/Cargo.toml`（仅在现有依赖不足时修改）
- `core/crates/engine/src/types.rs`
- `core/crates/engine/src/engine.rs`
- `core/crates/engine/src/composition.rs`（若当前 composition 所有权需要承载固定音节；优先复用现有结构）
- 新增或修改 `core/crates/engine/tests/nine_key.rs`
- 必要时修改 `core/crates/engine/tests/display_pinyin.rs` 和 `core/crates/engine/tests/golden.rs`

**接口和数据结构**：

1. 在 `pinyin::InputScheme` 追加 `NineKey`，保持现有枚举变体和协议序号不动。实现：
   - `canonical_name() -> Option<&'static str>` 返回 `"ninekey"`；
   - `by_name("ninekey") -> ...`；
   - `protocol_key()` 返回 `"ninekey"`；
   - `display_pinyin(&str)` 对九宫格返回当前最优可显示拼音或原始数字展示，且不能被当作 commit；
   - `edges_at` 对现有全拼/双拼保持原路径，九宫格进入专用分段器。
2. 在 `core/crates/pinyin/src/nine_key.rs` 提供纯 Rust、无平台依赖的值和函数。建议最小接口：
   - `pub fn digit_of(letter: u8) -> Option<u8>`；
   - `pub fn is_key(byte: u8) -> bool`；
   - `pub struct Position { start: usize, len: usize, alternatives: Vec<String>, complete: bool, prefix: bool }`；
   - `pub struct Shape { positions: Vec<Position> }`；
   - `pub fn segment(input: &[u8], table: &NineKeyTable) -> Vec<Shape>`；
   - `pub fn choices(shape: &Shape, limit: usize) -> Vec<String>`。
   这些名称可按现有模块风格调整，但职责必须保持：数字映射、边界 DP/beam、首个开放位置选择、固定字母和 `'` 分隔符处理分开。
3. 九宫格映射固定为 `2=abc`、`3=def`、`4=ghi`、`5=jkl`、`6=mno`、`7=pqrs`、`8=tuv`、`9=wxyz`。`1` 作为分隔符/固定边界的协议入口按设计和测试确定；不得把 `0` 当成隐式确认键。
4. 在 `core/crates/engine/src/types.rs` 新增 Rust frame 层拼音选择值，例如：
   - `pub struct PinyinChoice { pub text: String, pub key_span: u16 }`；
   - `Frame { ... pub pinyin_choices: Vec<PinyinChoice>, ... }`。
   选择值只描述当前首个开放位置及覆盖范围，不携带 host generation；generation 由 FFI host 绑定。
5. 在 `KeyEvent` 增加九宫格专用事件，避免把数字误转成 `.Char`。采用显式变体，例如 `Digit(u8)` 和 `SelectPinyin(u32)`；选择事件只允许引擎消费当前 frame 可见的 choice index。若现有 engine 需要区分候选选择和拼音选择，保持两者的语义和边界分开。
6. 在 `Engine::handle_with_selection_intent` 的事件分派中接入九宫格路径。普通 `.Char`、全拼、双拼必须走原有行为；九宫格 `Digit` 进入数字组合；`SelectPinyin` 固定第一个开放音节并保留剩余数字；`Backspace` 先解除最近固定音节，再删数字；候选选择继续使用现有 candidate ranking/learning。
7. 空格和回车规则必须直接落在 engine/host 组合确认路径：
   - 有可覆盖当前组合的首候选时，空格选择首候选；
   - 没有候选时，空格返回保持组合态的 frame；
   - 未完成九宫格组合时，回车返回保持组合态的 frame，不把剩余数字原样提交；
   - 已固定前缀加未完成数字时，回车仍不提交；
   - 普通全拼/双拼和无组合态的既有空格/回车行为保持原样。
8. 使用既有字典 `lookup_pattern_alt`、句图、候选排序和 learner；不要从 Swift 或新表重新实现候选查询。特殊 `ng`/`hm`/`hng` 只在现有 pinyin 表和行为测试支持时加入，不为覆盖率虚构特殊词。

**测试步骤**：

- 先写失败测试，再实现：数字映射、非法数字、`52432 -> 开发`、`kai'fa` 显示、未完成末音节、固定前缀保留剩余数字、分隔符消费、`643226` 的长/短/首字母 choices、选择 `ni` 后变为 `ni'3226`、固定音节优先退格、候选 pinyin learning、`ng/hm/hng`（若启用）。
- 新增 property/golden 覆盖：每个输出 choice 只能使用对应数字；固定后剩余输入不丢失；无候选时 Space/Enter 不提交；普通 scheme 的既有 golden 不变。
- 运行：`cargo test -p pinyin`、`cargo test -p engine --test nine_key`、相关 `cargo test -p engine --test display_pinyin` 和 `cargo test -p engine --test golden`。每个 Cargo 命令前执行内存 guard。

**完成标准**：Rust 测试证明九宫格状态、候选和 commit 分离；没有 Swift-side decoder；全拼/双拼现有测试不变。

## Task 2：完成原生运行时测量和校准输入

**目标**：获得可追溯的 iPhone 竖屏参考数据，并明确哪些数据因系统内部实现不可见。

**新增/修改文件**：

- `docs/superpowers/specs/2026-11-14-ios-nine-grid-design.md`（只补充测量来源、设备和未决限制；不改变已批准边界）
- 新增 `docs/reviews/2026-11-14-ios-nine-grid-native-measurement.md`
- 若仓库已有测量工具，修改对应 `apple/ios/Tools` 或测试夹具；否则不为一次测量引入第三方依赖

**测量内容**：

- 在同一 iPhone 模拟器/设备、portrait、safe area、Dynamic Type 和输入上下文记录键盘总高度、顶部/底部 inset、四行布局或原生九宫格实际行数、列宽、横纵 gap、圆角、主副字 baseline、候选区域、拼音选择区域、按压反馈和无障碍 label。
- 逐个记录：输入数字、出现 choices、选择 choice、出现候选、选择候选、退格固定音节、退格数字、空格无候选、回车未完成组合、系统切换/隐藏键。
- 记录触摸到 frame/marked text 的 P50/P95/P99；区分系统键盘不可观测的内部时间和 Lingxi 自身可测时间。
- 优先使用 Simulator/REA 的截图、可访问性层级、键盘输入结果和触摸回放。REA 对 `/Applications/Xcode.app/Contents/Developer` 和 `iPhoneOS27.2.sdk` 的公开头文件只能作为 host contract 参考；不把 `UIInputViewController.h`、`UITextInputTraits.h` 或 `UIKeyboardLayoutGuide.h` 当作内部键位几何来源。

**测试/证据标准**：

- 每个校准数字记录设备、系统、方向、traits、safe-area、截图/日志路径和采样日期。
- 无法启动原生九宫格时，保留“未测量”状态，使用设计文档中的临时 project calibration，并在最终报告列出限制；不得把估值写成 native metric。

**完成标准**：生成可复核的测量报告或明确阻塞记录，足以让 Task 5 区分测量值、平台常量和项目默认值。

## Task 3：扩展 C ABI、FFI host 和生成头

**依赖**：Task 1 的 Rust `KeyEvent`/`Frame` 字段和协议命名稳定。

**修改文件**：

- `core/crates/ffi/src/abi.rs`
- `core/crates/ffi/src/decode.rs`
- `core/crates/ffi/src/frame.rs`
- `core/crates/ffi/src/host.rs`
- `core/crates/ffi/src/lib.rs`
- `core/crates/ffi/src/host/tests/auxiliary.rs` 及相关 host tests
- `core/crates/ffi/cbindgen.toml`（仅在已有配置需要暴露新 public repr(C) 类型时）
- 生成输出对应的 `apple/ios` C header/modulemap 文件（只能由现有生成命令更新）

**ABI 设计**：

1. 为九宫格事件增加独立 kind：`LX_EV_DIGIT` 和 `LX_EV_SELECT_PINYIN`。沿用 `LxEvent { size, version, kind, flags, now_ms, arg0, arg1, ... }` 的严格 size/version/flags 校验；digit 只接受 `2...9` 及设计规定的 separator，choice 只接受无符号 index，保留字段必须为零。
2. `scheme_code()` 将 `ninekey` 映射为 `8`；`scheme_from()`、配置解码、`lx_host_set_scheme` 和 Swift scheme table 必须双向支持。现有 `0...7` 编码和旧配置行为不变。
3. 在 `LxFrame` 追加 pinyin choice 指针/count/stride 或等价的稳定字段，并在 `FrameStore` scratch 生命周期内复制 choice 文本。frame choice 要能够由 Swift 解码为 `{ text, keySpan, identity }`；identity 至少绑定当前 `generation` 和 `session_id`，不能只传裸 index。
4. 现有 `LxFrameV1` 保持可识别；若新增字段导致 `LxFrame` size 改变，更新 ABI/version/size 断言和 `FrameDecoder` 的严格校验，同时保留明确的旧前缀兼容路径。不要让 Swift 在看到未知 frame 版本时“尽量解析”。
5. `process_decoded` 和 `key_event` 将 digit/choice 映射到 Task 1 的 engine 事件；`event_now_ms`、generation invalidation、explicit selection intent、reset/navigation stale 规则必须覆盖新事件。choice 在 generation 不匹配时返回现有 stale 状态，不得执行。
6. `FrameStore` 在 frame 清空、reset、错误和零 choices 时释放/清空对应 scratch；不能留下上一次 choice 的 dangling pointer 或同代旧侧视图。

**测试步骤**：

- ABI struct size/alignment/offset 测试；更新现有 `size_of::<LxFrame>() == 120` 断言为新布局的明确断言，并保留 `LxFrameV1` 旧布局断言。
- decode tests：合法 digit/choice、非法 digit、未知 kind、非零 reserved、错误 size/version/flags、越界 choice index。
- host tests：scheme code 8、digit→Rust event、choice selection、generation stale、reset 清空 choices、frame commit 与 display/preedit 分离、未完成 Space/Enter 保持组合态。
- 运行：`cargo test -p ffi` 及受影响的 `cargo test -p engine`；每个 Cargo 命令前执行内存 guard。
- 使用仓库现有 cbindgen 配置生成临时 header，与预期 diff 比较后再更新受跟踪生成文件；不要直接编辑生成声明。

**完成标准**：C ABI 能在严格边界下传输 digit、pinyin choice、generation/session identity 和新 frame；旧 scheme/旧 frame compatibility 测试通过。

## Task 4：扩展 Swift Shared 和纯值布局模型

**依赖**：Task 3 的公开 ABI 字段名称和 Task 1 的 pinyin choice 语义；可与 Task 3 在独立目录并行开发，合并时以 ABI 生成结果为准。

**修改文件**：

- `apple/ios/Sources/LingxiIOSShared/IOSInputScheme.swift`
- `apple/ios/Sources/LingxiIOSShared/IOSInputEvent.swift`
- `apple/ios/Sources/LingxiIOSShared/IOSFrame.swift`
- `apple/ios/Sources/LingxiIOSShared/IOSHostError.swift`（仅在需要新增可诊断错误时）
- `apple/ios/Sources/LingxiIOSRustBridge/FrameDecoder.swift`
- `apple/ios/Sources/LingxiIOSRustBridge/RustFFIEngine.swift`
- `apple/ios/Tests/LingxiIOSSharedTests/IOSInputEventTests.swift`
- 新增/修改 `apple/ios/Tests/LingxiIOSSharedTests/IOSFrameTests.swift`

**接口设计**：

1. `IOSInputScheme` 追加 `.nineKey = 8`，`protocolKey` 为 `ninekey`，`displayName` 为“九宫格”；既有 0–7 测试继续冻结。
2. `IOSInputEvent` 追加 `.digit(UInt8, nowMs: UInt64)` 和 `.selectPinyin(index: UInt32, generation: UInt64, sessionID: UInt64, nowMs: UInt64)` 或等价结构化 choice identity。选择事件必须携带 identity，避免路由层把旧的 index 作用到新 frame。
3. `IOSFrame` 新增 `[IOSPinyinChoice]`；choice 至少有 text、keySpan、generation、sessionID、stable identifier。`markedText`/`panelEchoText` 仍只由 preedit/display 生成，commit 不从 choice 推导。
4. `FrameDecoder` 严格验证 ABI size/version、choice count/pointer/stride、UTF-8 和 generation/session；未知字段或损坏指针返回 `IOSHostError`。
5. `IOSRustEngine`/`RustFFIEngine` 暴露现有 process/setScheme 流程，不新建 Swift composition store。新增事件只通过既有 process boundary 发送。

**测试步骤**：

- scheme raw value 0–8 和 protocol key round-trip。
- event equality/encoding：digit、choice identity、非法 digit；旧事件 equality 不改变。
- frame：choice decode、commit 独立、generation/session identity、空 choices/reset、错误 frame 拒绝。
- 运行：`swift test --package-path apple/ios --filter LingxiIOSSharedTests`，再运行相关 bridge tests。

**完成标准**：Swift 只拥有跨边界值和 identity，不拥有九宫格业务状态；shared tests 能发现旧 frame/旧 choice 的误用。

## Task 5：加入 iPhone 九宫格 geometry、pinyin 列和 action binding

**依赖**：Task 4 的 scheme/frame/event 值类型；保留现有 QWERTY profile。

**修改文件**：

- `apple/ios/Sources/LingxiIOSLayout/KeyboardLayoutMode.swift`
- `apple/ios/Sources/LingxiIOSLayout/KeyboardGeometry.swift`
- `apple/ios/Sources/LingxiIOSLayout/KeyboardKey.swift`
- `apple/ios/Sources/LingxiIOSLayout/KeyboardInputState.swift`
- `apple/ios/Sources/LingxiIOSLayout/KeyboardLayout.swift`
- `apple/ios/Sources/LingxiIOSLayout/IOSCandidatePresentation.swift`
- `apple/ios/LingxiKeyboard/KeyboardActionResolver.swift`
- `apple/ios/LingxiKeyboard/KeyboardInteractionRouter.swift`
- `apple/ios/LingxiKeyboard/KeyboardSession.swift`
- `apple/ios/LingxiKeyboard/KeyboardRootView.swift`（只在需要渲染九宫格/choice column 时）
- `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`

**实现顺序**：

1. 增加独立 `KeyboardLayoutMode.nineKey`/profile，不修改 QWERTY 的 `phoneRows`。九宫格 geometry 从已有 `KeyboardTraits`、safe area 和测量报告读取；所有矩形仍由 `KeyboardGeometry.place` 产生。
2. 为 2–9 产生 digit action；为 separator、backspace、space、return、numbers/globe/hide 产生明确 action。digit key 的 label/secondary glyph/accessibility label 来自固定映射，不在 Swift 计算拼音。
3. 增加 choice column 的纯值 layout，使用 frame choices 的 stable identity；choice activation 发送 `.selectPinyin`，带当前 frame generation/session ID。
4. candidate strip 继续使用现有 `IOSCandidatePresentation`/`CandidateStripLayout`；普通 candidate identity 和 pinyin choice identity 不混用。
5. Router 在 activation 时验证 epoch、layout/input state、generation、session ID，再发送 `KeyboardSession` 的九宫格事件。旧绑定返回 no-op/diagnostic，不重试到新 frame。
6. `KeyboardSession` 只负责把 event 交给 `IOSRustEngine`、发布 frame、处理 commit/write；不得新增 Swift-side digit sequence、cycle timer 或 dictionary lookup。
7. space/return 的 UI enabled/feedback 根据当前 frame 显示，但最终确认规则由 Rust frame 决定；当未完成且无候选时，space/return 不能清空组合。
8. 保留现有单画布、多指、气泡、无障碍、scheme long press、delete repeat、AI async 和 system fallback。九宫格 profile 不引入 speculative multi-tap 或计时器。

**测试步骤**：

- `KeyboardLayoutTests`：九宫格 profile 的行列、测量 inset、key action、label/accessibility、choice column 和宽度边界；QWERTY snapshot/行为不变。
- `CandidateStripLayoutTests`：choice identity、滚动/截断、重复文本和无 choices。
- Router tests：旧 epoch/generation/session 拒绝、digit/choice action 映射、space/return 保持组合态。
- 运行：`swift test --package-path apple/ios --filter LingxiIOSLayoutTests`。

**完成标准**：iPhone 竖屏可以从九宫格按键进入 Rust，并能把 frame choice/candidate 反馈到真实画布；Swift 没有第二份组合状态。

## Task 6：接通真实 FFI 集成流和生命周期

**依赖**：Task 3、4、5。

**修改文件**：

- `apple/ios/LingxiKeyboard/KeyboardSession.swift`
- `apple/ios/LingxiKeyboard/LingxiKeyboardViewController.swift`
- `apple/ios/Tests/LingxiIOSIntegrationTests/KeyboardFlowIntegrationTests.swift`
- 必要时修改 `apple/ios/Tests/LingxiIOSIntegrationTests/TestFixtures.swift` 或同目录真实 bridge fixture

**集成场景**：

- 真实 `KeyboardRootView`/canvas 输入 `52432`，确认 candidate/preedit/display pinyin 由 Rust 返回，选择首候选并验证 commit。
- 输入 `643226`，显示 pinyin choices，选择 `ni` 后验证 frame 变为 `ni'3226` 语义；固定后退格先解除固定，再删除数字。
- 无候选时 Space 不提交/不清空；未完成组合 Enter 不提交；固定前缀加剩余数字 Enter 仍保持组合。
- candidate/choice frame 更新后，旧触摸、旧 choice、旧 candidate token 全部拒绝；reset、scheme switch、view reactivation 使旧 generation 失效。
- Rust/FFI 错误、AI 超时/失败、空词库、host destroy/recreate 不阻塞按键且不破坏 L1；AI 不可写 document。
- 生命周期：keyboard extension 激活、trait 变化、布局重算、系统 hide/globe、idle maintain、persist/destroy。

**验证命令**：

- `swift test --package-path apple/ios --filter LingxiIOSIntegrationTests`
- 从仓库根目录运行 canonical `bun run check`（只在 Rust/Swift focused checks 通过后运行）。
- 需要 Cargo 的集成命令仍逐条执行内存 guard；Swift 命令不替代 Rust/FFI 验证。

**完成标准**：真实 Rust FFI 闭环通过；测试不使用一个复制算法的假 bridge 来冒充九宫格实现。

## Task 7：性能、原生对照、清理和审查

**依赖**：Task 6。

**性能数据**：

- 对按键处理、Rust digit/segmentation/frame、choice 应用、首次候选可见分别采集 P50/P95/P99；不报告只有平均值的结果。
- 至少覆盖短码、长码、多个开放位置、候选溢出、choice 固定和快速退格；记录设备/模拟器、系统、词库规模、构建模式。
- 任何超过设计基线的结果写入报告并定位在 Rust、FFI、Swift layout 或 host write-back，不用“平均值达标”掩盖尾延迟。

**清理**：

- 用 `rg` 检查九宫格迁移后无 Swift-side numeric composition/cycle decoder、旧的不可达 QWERTY-only action 或重复 pinyin lookup。
- 只删除有证据无调用点、已被新 profile/action 取代的代码；每项删除先用测试和 `git grep` 证明无依赖。
- 检查 `rg -i "keychain|SecItem" apple/macos/Sources/`、`rg "Security\.framework" apple/macos/`，确保本任务没有引入凭据存储回归。

**审查重点**：

- Rust/Swift 是否只有一个组合状态源。
- Space/Enter 未完成组合规则是否在 engine、FFI、Swift integration 三层一致。
- generation/session/identity 是否覆盖 candidate 和 pinyin choice。
- ABI size/version/reserved 字段和旧 frame 前缀是否严格处理。
- 既有 full/double pinyin、L1 independence、AI asynchronous、platform-only boundaries 是否保持。
- 原生测量数据是否有来源；未测量值是否仍明确标记为 project calibration。

**验证和交付**：

1. 在工作树运行所有 focused Rust/Swift tests。
2. 运行 `bun run check`。
3. 使用独立只读审查，审查对象为相对 `origin/main` 的完整 diff；审查后先修复阻断问题，再重跑受影响测试。
4. 按仓库 conventional commit 规范提交，例如 `feat(ios): add Rust-backed nine-key input`；提交前确认 `git diff --check`、工作树状态、无敏感文件和无冲突标记。
5. 只在用户要求的集成步骤中把分支合入 `main`；合入前保留审查报告和验证报告。

## 执行时的提交切片

建议按以下可回滚提交切片推进，每个切片都必须通过自己的焦点验证：

1. `feat(core): add nine-key composition semantics` — Task 1。
2. `feat(ffi): expose nine-key events and choices` — Task 3。
3. `feat(ios): model nine-key frame and profile layout` — Task 4–5。
4. `test(ios): cover real nine-key keyboard flow` — Task 6。
5. `test(ios): measure nine-key latency and native alignment` — Task 2、7 的报告和测试。

若并行子 agent 各自在独立 worktree 修改，合并顺序必须遵守 Task 1 → Task 3/4 → Task 5 → Task 6；同一目录只能有一个写入者。每次合并后立即做冲突检查和受影响测试，不把多个未验证分支一次性堆进主工作树。

## 计划自检

- 设计目标覆盖：Rust 唯一状态源、iPhone 竖屏闭环、native measurement、candidate/pinyin choice、pin/backspace、Space/Enter、generation/stale、AI/L1 隔离、未来 host reuse。
- 设计非目标保持：没有全引擎重写、没有 Swift decoder、没有其他平台 UI、没有第三方 UI 框架、没有 speculative multitap、没有未测量的原生参数承诺。
- 依赖方向保持：pinyin/engine → ffi → Apple bridge/shared/layout/app；Rust core 不依赖 Swift，平台 UI 只在 `apple/ios`。
- builder 已解决的关键产品问题（未完成组合的 Space/Enter）已在 Task 1、Task 3、Task 6 三层重复验证，避免协议和 UI 各自解释。
- REA/SDK 限制已转化为测量任务和证据要求，没有把“无法打开 SDK 内部键盘实现”伪装成静态逆向结果。
- 计划保留了实现者可在不改变边界的范围内选择具体私有 helper/type 名称，但跨边界字段、scheme code、事件语义和确认规则已冻结。

本计划不包含产品代码实现、真实设备操作、分支合并或推送；这些属于计划接受后的执行阶段。
