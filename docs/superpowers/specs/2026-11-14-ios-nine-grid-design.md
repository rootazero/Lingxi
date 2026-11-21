# Lingxi iOS 九宫格输入键盘设计

- 日期：2026-11-14
- 分支：`ios-nine-grid`
- 工作树：`/Volumes/TBU/Workspace/Lingxi/.worktrees/ios-nine-grid`
- 状态：待审批

## 目标与动机

为 Lingxi iOS 增加与原生 iOS 中文九宫格体验对齐的输入键盘，并借此修复当前键盘层、Rust 输入引擎、FFI 帧协议和测试之间的功能断点。用户要得到的是可日常使用的九宫格中文输入：按键外观、尺寸、间距、触摸命中、按下状态、候选区、拼音选择、退格、上屏和无障碍行为都应接近原生；实现上仍由 Lingxi 的 Rust 核心保有唯一输入状态，Swift 负责 iOS 宿主和视觉交互。

当前 Lingxi 已有单画布键盘、候选身份/generation 校验、`KeyboardSession`、`KeyboardInteractionRouter`、`KeyboardGeometry`、`IOSFrame` 和 Rust pinyin/词库管线，但只支持 QWERTY 视觉与全拼/双拼方案。九宫格数字序列、同码拼音、拼音选择、定字回退和九宫格帧输出都不存在。只在 Swift 中实现九宫格会复制词库切分和候选语义，造成两套输入引擎，因此本设计把九宫格作为 Rust 输入方案接入现有链路。

## 目标

1. 在 iPhone 竖屏上提供原生风格的中文九宫格布局，并沿用现有候选、状态、无障碍和系统退出机制。
2. 支持数字序列到拼音候选的歧义切分，复用现有词库、候选排序、整句转换和学习逻辑。
3. 支持拼音选择列：用户可以将当前未确定的数字位置固定为某个拼音，继续处理后续数字。
4. 支持正确的候选选择、空格/回车、退格、分页、重置、上下文失效和 stale frame 拒绝。
5. 保持 AI 为异步辅助层；九宫格 L1 在 AI 关闭、离线、超时或失败时完整工作。
6. 让协议和核心逻辑可被未来 Android 或其他宿主复用，但本次实现范围只承诺 iOS 垂直闭环。
7. 以原生设备测量和行为回放作为验收依据，不把未经测量的项目校准值描述为原生参数。

## 非目标

- 本次不重写整个 Rust engine、候选排序器或 Session 架构。
- 本次不把九宫格解码器放入 Swift，也不新增一个 Swift 侧词库查询或候选排序实现。
- 本次不同时实现 Android、macOS 或其他平台的九宫格 UI。
- 本次不改变全拼、双拼、AI、L2/L3/L4 的产品语义；九宫格只作为新增 L1 输入方案接入。
- 本次不引入第三方键盘 UI 框架；KeyboardKit 只作为模块化布局/动作组织参考。
- 本次不凭猜测加入多击轮转、超时提交或非原生手势。若原生探针证明某个时序需要，才将其写入明确的行为契约。

## 失败条件与反目标

- Swift 和 Rust 各自维护一份九宫格组合状态，导致显示与上屏不一致。
- 数字键直接被转换成猜测的单个字母，丢失同码拼音、整句切分和候选排序。
- 九宫格为了展示 AI 结果改变 L1 首选或覆盖用户已经固定的拼音。
- 未完成组词时误插入标点或把数字序列当作应用文本上屏。
- 候选/拼音列更新后旧触摸仍能选择新内容。
- 使用一组未经原生设备测量的固定尺寸，却声称已经完全复刻原生。
- 为支持九宫格复制一套 candidate/session/AI 逻辑，增加长期维护分叉。

## 约束

- 所有修改继续在 `/Volumes/TBU/Workspace/Lingxi/.worktrees/ios-nine-grid` 的 `ios-nine-grid` 分支进行，不能直接修改 `main`。
- 共享输入算法留在 `core/`；iOS 视觉、生命周期、触摸和资源适配留在 `apple/ios`。
- 使用现有词库和资源加载路径；键盘输入路径不能联网。
- 现有 `IOSCandidateIdentity`、generation/session 校验、`KeyboardSession` 单一引擎所有权和 AI 隔离必须保留。
- 不使用 Keychain 或系统凭据服务。
- Rust 侧新增公共协议或 FFI 后，按仓库规则更新对应生成物并运行规定检查。
- 运行 cargo 前，线 2 子任务必须检查 `MemAvailable`；低于 4G 时等待。主线也应尽量合并 2–3 个相互独立的改动后再做完整编译。

## 参考项目结论

### qingjian

`/Volumes/TBU4/Github/qingjian/crates/qingjian-core/src/nine_key/` 将九宫格实现为 Core 输入方案。`segment` 在边界做动态规划并保留最多 12 种形状；每个 `Position` 保存同码的多个拼音写法。Core 输出 `pinyin_choices`，`pin_nine_key` 将选定写法固定为字母段，退格先取消固定再删除数字；查询、整句、学习和候选消耗复用普通拼音管线。Android 的 `Frame` 将拼音列作为单独字段交给壳。

它提供了 Lingxi 需要的算法和状态边界，但代码不能直接复制：Lingxi 的 engine、FFI、candidate identity 和 iOS frame 都是自己的协议。

### msime

`/Volumes/TBU4/Github/msime/README.md` 的边界是共享 Rust `engine`、负责会话/焦点取消/候选分页/generation 的 `input-runtime`、版本化 `host-api` 和原生平台宿主。这个分层证明输入方案和宿主视觉可以分离，且宿主可以只传 ASCII/按键动作并消费带身份的帧。

msime 当前检索到的九键命中主要是统计键位命名，不构成可直接移植的九宫格解码实现。

### KeyboardKit

`/Volumes/TBU4/Github/KeyboardKit/README.md` 展示了动态布局、动作处理、callout、反馈、宿主服务和 SwiftUI 组件化方式。它是商业闭源框架，不提供可复用的九宫格中文解码器；本项目只借鉴布局 profile 与 action handler 的分层思想。

## 方案选择

### 方案 A：Rust Core 输入方案 + Swift 原生键盘壳（采用）

Rust 保存九宫格组合状态并产生候选、拼音列和显示帧；Swift 增加九宫格 geometry、拼音列视图和带 generation 的动作绑定。现有候选/session/AI 管线继续复用。

选择原因：状态只有一份；词库、整句和学习语义不会复制；未来平台可以复用协议；改动边界与 Lingxi 当前架构一致。

### 方案 B：Swift 九宫格会话层

Swift 保存数字串、切分、固定拼音和退格状态，再把生成的字母交给现有 `.char`。

放弃原因：Swift 无法正确重现词库驱动的多切法、整句排序、候选消耗和学习 key span，最终形成第二个输入引擎。

### 方案 C：先全面抽象通用 InputRuntime

先重写全拼、双拼、候选身份和所有方案的公共 runtime，再接九宫格。

暂不采用：长期方向有价值，但会把本次任务扩大成全引擎重构，难以先交付一个可验收闭环。实现中只吸收其最小协议思想。

## 设计

### 1. Rust 输入方案与算法

在现有输入方案抽象中新增九宫格方案，使用数字到字母的标准映射：`2=abc`、`3=def`、`4=ghi`、`5=jkl`、`6=mno`、`7=pqrs`、`8=tuv`、`9=wxyz`。`0`、`1` 和底部系统动作是否作为输入字符，由 iOS layout profile 与当前输入状态决定；不能把 UI 上的数字键直接等同于 Rust 组合字符。

Rust 侧新增或扩展的职责：

- 根据数字串在音节边界上做有限 beam search，保留完整音节、末尾前缀和必要的简拼声母形状。
- 每个位置输出同码拼音 alternatives，并将这些 alternatives 作为现有词库/整句查询的多写法输入。
- 以候选和整句模型对多种切分排序；不在 Swift 侧猜测首选拼音。
- 输出当前第一个未固定位置的拼音 choices，顺序由可产生候选的拼音及其排序决定。
- 固定一个拼音时，将该位置转为字母段并保留后续数字；新的查询从下一个开放位置继续。
- 退格时按“先撤销已固定拼音/待上屏词，再删除数字”的顺序处理，保持与普通组合状态一致。
- 九宫格候选的 `keySpan`、学习输入和消耗长度按实际拼音位置计算，不能把数字字符数误当成候选文本长度。
- 对叹词或其他普通词库无法覆盖的特殊读法，只有在产品行为和测试明确后加入专门表；先复用现有 pinyin 数据，不扩张到其他输入方案。

九宫格不能使用猜测的多击轮转状态作为核心模型。若原生探针确认某个按键长按/重复时序影响选择，只将该时序作为宿主事件映射，不把候选语义复制到 Swift。

### 2. Swift/Rust 协议

保持 `IOSFrame` 的 commit 与 display 分离，并增加九宫格所需的显式数据：

- `inputScheme` 或等价方案状态，使 Swift 能根据当前帧确认九宫格是否生效。
- `pinyinChoices`：当前开放位置的可选拼音列表，顺序稳定，空列表表示没有开放位置或当前不是九宫格。
- 每个拼音 choice 应带当前 frame generation/session identity，或由选择事件显式携带 generation；不能只用屏幕索引。
- 需要区分“数字仍在组合中”“拼音已固定”“候选已选择”这几种 display 状态，优先复用现有 preedit segment/`displayPinyin` 结构，只有现有字段无法表达时才新增字段。

`IOSInputEvent` 增加明确的九宫格事件，而不是让 router 发送无语义的字符：

- 九宫格数字键输入事件，携带数字和 host `nowMs`。
- 九宫格拼音 choice 选择事件，携带 choice 文本和 frame generation/session identity。
- 现有 backspace、space、enter、candidate select、page、reset 事件继续复用；Rust 根据当前方案解释其语义。

`IOSInputScheme` 追加九宫格枚举值时只追加尾部值，避免改变现有 ABI 数字。FFI 解码和编码必须显式处理未知值并返回既有 typed host error。

### 3. iOS layout profile

扩展 `KeyboardLayoutMode` 或等价 profile，保持 geometry 纯值类型：

- iPhone 中文九宫格 profile：三行三列数字键，底部动作区按原生设备测量结果布置；不把 QWERTY row builder 复用于九宫格。
- iPad 与横屏：先依据现有 traits 明确是否进入九宫格 profile；不为未测量的尺寸声称完全原生。缺少支持时按既有 unsupported/system escape 规则处理。
- 每个键仍使用 `KeyboardKeyLayout`，新增 action 类型只表达九宫格数字、拼音 choice、以及已有系统动作。
- 标题、次要字母、符号、无障碍 label、identifier、pressed/highlight/bubble 状态都由 profile 和 layout 统一生成。
- geometry 的 visual rect、hit rect、行高、列宽、间距、底部动作区和安全区域偏移来自原生测量表；不把当前 QWERTY 的项目校准常量复制过去。

原生对齐参数分两层：

1. 行为层：键位顺序、数字/字母标识、候选和拼音列出现规则、触摸反馈、长按/重复、退格与上屏时序。
2. 几何层：扩展高度、横向 inset、行间距、圆角、文字基线、主次字形、触摸命中范围、底部动作键宽度和可访问性顺序。

几何层先用原生 iOS 键盘在相同设备、方向、safe area、content size category 和 input traits 下采集，再进入常量表和 snapshot 测试。没有测量证据的参数只能标为项目选择，不能标为原生复刻值。

### 未完成九宫格组合的确认规则

采用保持组合态的规则：

- 只要仍有未解析数字，就不能因为回车把数字或猜测的字母直接上屏。
- 回车在未完成组合状态下不提交，保留当前数字、已固定拼音和候选状态，等待继续输入或明确的候选/拼音选择。
- 空格继续选择当前首候选；没有可用候选时不提交、不插入数字，也不清空组合。
- 已固定的前缀与后续未解析数字仍属于同一 Rust 组合状态；只有明确候选选择，或组合已经通过既有确认语义完成时，才产生 `commit`。
- 这条规则覆盖“完全未解析”“固定前缀后仍有数字”“候选列表为空”三种状态，并加入 Rust、FFI 和 iOS 集成测试。

### 4. Router/Session 连接

`KeyboardSession` 继续是唯一引擎调用者。router 只负责：

- 从当前 layout 绑定数字键和拼音 choice 的 generation/epoch。
- 在 activation 时校验 contact、input state、frame generation 和 session ID。
- 把九宫格数字、拼音固定、候选选择、backspace、space、enter 转成 Session 操作。
- 在 frame 更新后让当前拼音列和候选区重新绑定，旧绑定立即失效。

不在 `KeyboardInputState` 保存数字组合、切分或 cycle index。它只保存键盘视觉/层状态以及当前输入方案对应的 layout choice；Rust frame 是组合内容的事实源。

`KeyboardRootView` 继续使用单画布和现有多点触控/气泡/无障碍机制。九宫格只增加 profile-specific draw/activation 分支，不新增每键 UIKit control。

### 5. AI 与敏感输入

九宫格数字和本地组合内容属于 L1。AI 只能读取已有允许的 L1 frame，并通过现有异步协调器提供辅助结果；AI 不改变数字切分、固定拼音、用户已选候选或 Rust 主状态。敏感输入、私密字段和拒绝 AI 的上下文继续按现有 privacy gate 处理。

### 6. 测试与验收

Rust/core：

- 数字码到多个拼音 alternatives 的查询。
- 边界歧义和 beam 保留。
- 末尾未完成拼音、简拼声母和单字母。
- 拼音列排序、固定拼音、固定后继续数字。
- 退格撤销固定拼音、删除数字、保留词回退。
- 候选 `keySpan`、整句、学习和特殊读法。
- 九宫格方案与全拼/双拼互不污染，切换和 reset 清理状态。

FFI/shared：

- 新事件编码/解码、未知枚举、错误传播。
- `IOSFrame.pinyinChoices` 的空值、顺序、generation/session identity。
- displayPinyin、preedit、commit 的互不混淆。
- stale choice、stale candidate、跨 session 选择拒绝。

iOS layout/keyboard：

- 九宫格 geometry 的行列、尺寸、safe area、supported/unsupported 分支。
- 键标题、无障碍元素、pressed/bubble/高对比度状态。
- 拼音列的宽度、滚动、截断、点击绑定和 frame 更新后失效。
- 真实 `KeyboardRootView` 触摸流程：数字 → 拼音列 → 候选 → 上屏；数字 → 退格；候选更新后旧触摸拒绝。
- 方案切换、语言层、输入 traits、生命周期重建和 AI 关闭/失败。

原生对齐：

- 在至少一台 iPhone 竖屏真机上与原生中文九宫格采集同一组操作录像/截图。
- 对比键盘高度、横向 inset、行列间距、按键圆角、主次字形、候选栏、反馈和触摸时序。
- 统计关键输入路径 P50/P95/P99；不得只报平均值。目标沿用项目现有 L1 性能预算，若真机测量揭示新瓶颈再单独记录。

## 实施顺序

1. 将本设计转成实施计划，先锁定 Rust/FFI/Swift 的最小垂直契约。
2. 在 Rust 侧完成九宫格输入方案和行为测试，使用现有词库/候选管线。
3. 扩展 shared frame、input event、scheme 和 FFI 编解码，并运行桥接测试。
4. 在 Swift layout/router/session 中接入九宫格事件和拼音列，先完成逻辑行为再校准视觉。
5. 采集原生 iOS 参数，形成九宫格 geometry profile、snapshot 和可重复的真机验收记录。
6. 删除被新路径取代的临时映射/重复状态，并用 `rg`、编译器警告和测试确认没有死逻辑。
7. 分批合并并验证；最终进行独立 review、完整检查、提交变更。

## 待 builder 落地的实现决定

- 选择与当前 Rust `InputScheme`、pinyin composition 和 FFI ABI 最小冲突的具体类型名。
- 选择 `IOSFrame` 中 pinyin choice 的具体结构，是复用 `displayPinyin`/preedit 还是新增轻量字段。
- 根据现有 FFI 版本和生成流程确定事件编码位置。
- 根据真机探针确定 iPhone 九宫格底部动作键的具体布局、尺寸和长按/重复行为。
- 将共享行为测试放入现有 crate/target，而不是新增平行测试框架。

这些决定不能改变“Rust 是唯一输入状态源、Swift 只负责原生宿主与视觉、先完成 iPhone 竖屏垂直闭环”的范围。
