# 灵犀 iOS L1 键盘设计

> **状态：用户已批准；按配套实施计划执行（2026-11-06）**
>
> **日期：2026-11-06**
>
> 本文定义灵犀 iOS 首批宿主的范围与边界：iPhone/iPad 的本地 L1 输入、原生风格候选条和基础编辑行为。本文不批准实现计划，也不替代 Rust 引擎、FFI 或键盘输入 v2.0 规范；实现前仍需根据本文形成独立计划并完成评审。

## 1. 意图与背景

灵犀的 iOS 版本首先应成为一个可靠的本地中文输入法，而不是把 macOS 输入法界面缩小后塞进键盘扩展。用户在 iPhone 或 iPad 上输入拼音时，应获得接近系统键盘的候选条、按键布局、编辑反馈和系统环境适配；在 Full Access 关闭、断网、AI 未实现或宿主能力受限时，L1 仍必须完整工作。

当前仓库已经有 Rust L1 引擎和 C ABI，也有 macOS Swift 宿主，但没有 iOS 键盘扩展。iOS 的 `UIInputViewController`、`UITextDocumentProxy`、UIKit 触摸/布局/辅助功能和扩展生命周期与 macOS IMK/AppKit 不同，因此本项目采用“共享语言引擎与明确的纯值边界，平台宿主和 UI 独立实现”的方案。

## 2. 首批范围

### 2.1 目标

首批实现应覆盖：

1. iPhone 键盘扩展的竖屏基础输入体验。
2. iPad 键盘扩展的竖屏基础输入体验，并在首批同时交付已批准的紧凑布局和完整布局；两种原生形态的证据与范围须按 §6.5 采集核实，不把旧勘察推断当作截图事实。
3. 拼音输入、全拼与小鹤双拼、候选显示、候选选择、删除、空格、回车/搜索、大小写和数字/符号切换等 L1 基础行为。
4. 与系统输入上下文相关的候选条和 action key：例如搜索场景显示 Search，而非固定显示 Return。
5. 复用 Rust L1 引擎，保证输入语义不依赖网络和 AI。
6. 浅色、深色和系统键盘材质/背景环境下的可读性与稳定渲染。
7. 设备/方向变化后的可测量、可回归布局，而不是只针对一张截图写死像素。
8. 键盘扩展无法安全完成某个编辑动作时的确定性降级，不破坏已存在的 L1 状态。
9. 主 App 与键盘扩展同批建立：主 App 负责输入方案设置和启用引导，键盘扩展负责实时输入。

### 2.2 非目标

首批明确不实现：

- 云端 AI、云端候选、云端纠错或任何网络请求。
- L2 候选补充/首选词置换的产品语义和网络 Provider。
- L3 自动纠错、改写、整句生成或跨文档原子读回。
- 语音采集、麦克风权限、语音识别和 Voice Provider。
- L4 剪贴板一键回复、剪贴板内容读取和聊天记忆。
- iOS 键盘扩展内的第三方模型运行时。
- 将 macOS `NSPanel`、AppKit 候选窗、IMK 会话或 `NSEvent` 直接移植到 UIKit。
- 依赖 KeyboardKit、TastyImitationKeyboard 或其他第三方 UI/键盘框架。
- 通过截图像素直接推导一套永远固定的键宽、键高或安全区常量。
- 在未完成真实设备验证前声称“像素级等同”于原生键盘。

### 2.3 第一阶段验收对象

本阶段以以下场景为最小可交付集合：

- iPhone 竖屏：普通文本字段中输入、选词、删除、空格、回车。
- iPhone 竖屏：Spotlight/搜索字段中输入，Search action 的显示和可用状态随上下文变化。
- iPad 竖屏：文档类文本字段中输入和选词。
- iPad 竖屏：搜索字段中输入和 Search action。
- 深色和浅色系统环境各一组。
- Full Access 关闭时仍能完成本地 L1 输入；本阶段不以网络功能为前提。
- 进程/扩展重建、输入法切换和宿主重置后，不残留旧候选或旧 preedit。

首批发布验收只覆盖 iPhone/iPad 竖屏。动态字体和基础 VoiceOver 语义纳入首批验收；硬件键盘、硬件键盘快捷键、iPad 浮动键盘、分屏/多窗口和横屏暂不纳入首批验收，但必须安全降级且不能破坏竖屏 L1 状态。

## 3. 用户体验原则

以下原则继承项目宪法和键盘输入 v2.0 规范：

1. **L1 永远独立。** AI 关闭、断网、Full Access 关闭、超时或未来 AI 层失败时，L1 继续工作。
2. **实时路径不等待异步工作。** 按键、候选选择、删除和提交不能等待网络、模型或主 App。
3. **用户控制优先。** 用户的候选选择、删除和明确编辑不能被异步结果覆盖。
4. **单一语义源。** Swift/UIKit 负责平台事件、几何和渲染；Rust 负责 L1 输入语义、候选身份、状态转移和结果帧。
5. **候选与按键分层。** 候选条是键盘 UI 的独立区域，不能把候选文本混入按键布局或绕过 Rust 直接提交。
6. **绘制、命中测试和辅助功能共用几何。** 一个按键/候选项的视觉矩形、触摸命中区和可访问性 frame 必须由同一个布局模型派生。
7. **可退化而不静默破坏。** `UITextDocumentProxy` 能力不足时，采用明确的本地降级路径；不得悄悄改写用户文本或丢弃引擎状态。
8. **先以真实系统基线为准。** `screenshot/` 只作为结构和视觉方向参考；真实尺寸、材质、字体和 action 语义必须在目标 SDK/设备上采集并记录。

## 4. 总体架构

### 4.1 分层

```text
UIKit / UIInputViewController
  ├─ Extension lifecycle and proxy capability
  ├─ platform touch / text context adapters
  ├─ iPhone/iPad layout and rendering
  └─ accessibility and system environment adaptation
             ↓ value events / frame application
Shared iOS host boundary (new)
  ├─ platform-neutral input events
  ├─ host snapshot/state ownership
  ├─ lifecycle and persistence orchestration
  └─ Rust bridge facade
             ↓ C ABI
Rust core / ffi
  ├─ pinyin / scheme / segmentation
  ├─ dictionary / language model
  ├─ candidate identity and navigation semantics
  ├─ learning state where already supported by L1
  └─ create / process / persist / maintain / destroy
```

### 4.2 Rust 全平台通用约束

Rust core 是灵犀的全平台通用层。iOS、macOS 以及未来其他宿主默认复用同一套 Rust 输入语义、词库、候选状态机、学习语义和通用 ABI；平台差异优先由 Swift 宿主、FFI 适配和平台资源/生命周期承载。

Rust 中允许在确实无法由宿主承担的平台边界处使用显式隔离的 `platform-only` 模块或 target，但它不是第二套 Rust core，也不是把平台语义分叉出去。任何此类代码都必须：

- 与通用 Rust core 通过窄、稳定、可测试的接口隔离；
- 不引入 UIKit/AppKit 类型，不把设备尺寸、safe area、触摸、键盘材质或扩展生命周期泄漏进通用层；
- 不复制一套平台专用的拼音、候选、提交或学习语义；
- 写明为什么不能放在 Swift 宿主、适用 target、失效/降级行为和测试覆盖；
- 同时验证不会改变 macOS 与其他宿主的通用语义。

因此，当前 iOS 适配不得在 Rust 中引入 UIKit、Apple 系统 API、网络或线程，也不得为 `UITextDocumentProxy` 复制输入语义或通过平台分支绕过现有事件/frame 契约。当前 L1 设计暂不预设需要 Rust `platform-only` 代码；只有实现验证发现 Swift/FFI 无法合理承担时，才按上述隔离方式提出变更。

如果 iOS 暴露出当前通用 ABI 无法表达的需求，优先修改通用协议并同时验证 macOS/其他宿主，而不是增加未隔离的 iOS 专用入口。

### 4.3 Rust 复用

iOS 应复用当前 Rust 核心 crate 和已有 Track A C ABI，但首批只使用 L1 所需的最小 ABI 表面：

- `create` 或带配置的创建入口；
- `process`；
- `persist`；
- `maintain`；
- `destroy`；
- 当前已批准且 L1 必需的方案、目录或视图配置入口。

不要为了“未来可能需要”把 macOS `HostBackend` 的全部 AI、统计、L2、语音或设置能力复制到键盘扩展。若现有 ABI 允许创建但无法安全表达 iOS 需求，应先形成小范围 ABI 变更，并更新对应 spec；不得在 Swift UI 层拼接一套旁路语义。

Rust 层继续遵守：不联网、不调 Apple API、不读时钟、不起线程。宿主注入事件和逻辑时间；实际定时器、扩展生命周期、线程/队列和系统 API 由 Swift 持有。

### 4.4 Swift 共享边界

当前 `apple/macos/Sources/HostSupport` 不能整体直接作为 iOS target，因为其中包含 AppKit/Carbon 和 macOS 事件/文本类型。实施时应从现有值类型中提取或复制经验证的平台无关部分，优先考虑以下概念：

- 语义输入事件；
- 按键标识与修饰键的纯值表示；
- `FrameSnapshot` 中的平台无关 preedit、candidate、commit 和错误数据；
- Rust bridge 的窄协议和可测试 backend 边界。

共享包不应包含：

- `NSEvent`、`IMKInputController`、`IMKTextInput`、`NSPanel`、AppKit 字体/窗口定位；
- `UITextDocumentProxy`、UIKit view 或 iOS 扩展生命周期；
- 任何平台 UI 或“由 View 直接提交文本”的逻辑。

最终目录可以是 `apple/ios` 加一个真正平台无关的 `apple/shared`/Swift package target；具体 target 名称由实施计划确定，但必须保证 macOS 和 iOS 不共享 UI 与平台事件层。

## 5. iOS 宿主边界

### 5.1 生命周期

iOS 宿主以 `UIInputViewController` 为平台入口，负责：

- 创建和销毁 Rust handle；
- 读取当前输入上下文能力；
- 响应扩展激活、停用、重建和内存压力下的清理；
- 将 UIKit 触摸/按钮事件转换为平台无关事件；
- 接收 Rust frame 并按 generation/状态规则应用到 UI 和代理；
- 在收到持久化提示、停用或退出时调用唯一的持久化入口。

主 App 与键盘扩展同批建立，但主 App 保持最小职责：提供输入方案选择、键盘启用/使用引导和必要的本地诊断入口，不承载实时输入。两者通过 App Group 共享 `config.json`/L1 设置；静态词库随键盘扩展资源提供，学习数据由键盘扩展单独持有和写入，首批不让主 App 并发修改学习状态。

Swift 的异步任务不得阻塞按键处理。首批即使没有 AI，也应预留 generation 与 stale-frame 检查的位置，使未来 L2/L3 不需要重写输入主循环。

### 5.2 `UITextDocumentProxy` 能力

所有与目标文本相关的行为必须通过 `UITextDocumentProxy` 的明确能力完成：

- 提交 committed text；
- 设置/更新 marked text（若当前 iOS 代理能力允许）；
- 删除前文/后文；
- 读取前后文用于 action/key context 判断时，仅读取 L1 必需的最小范围；
- 读取 `documentContextBeforeInput`、`documentContextAfterInput` 失败或为空时按能力缺失处理。

不能把 macOS 的精确 marked range、全文文档读取、原子 UTF-16 替换或 undo 模型假设搬到 iOS。首批只承诺代理支持范围内的 L1 编辑；若某宿主对 marked text 或上下文支持不完整，应保留本地 preedit 状态并使用经过验证的降级策略，而不是读取整篇文档做 diff。

### 5.3 安全输入和隐私

- 首批所有输入语义留在设备内，不发送网络请求。
- 不读取剪贴板内容；剪贴板功能不在本阶段。
- 安全输入场景不能触发未来 AI 链路；本阶段没有 AI，因此只保证不新增外发路径。
- 日志不得写入输入文本、候选全文或凭据；调试日志只记录结构化状态、事件类型、generation 和错误类别。
- Full Access 不应被当作 L1 可用性的前提。若某个资源或系统能力确实要求 Full Access，必须提供明确降级并在 UI/文档中区分。

## 6. 布局和视觉模型

### 6.1 设备维度

布局由运行时环境驱动，而不是由截图文件名驱动。至少纳入：

- `userInterfaceIdiom`：iPhone / iPad；
- 当前 orientation；
- 可用 bounds 与 safe area；
- keyboard height 和系统输入视图约束；
- trait collection：light/dark、contrast、content size category；
- target input context：普通文本、搜索、数字/邮件等可用类型；
- iPad 是否处于紧凑/完整键盘形态或其他系统约束。

iPhone 和 iPad 可以有不同的几何模型；不得把 iPhone 固定尺寸按比例缩放成 iPad。

### 6.2 布局数据先于绘制

实现应先生成一个不可变的布局值模型，再由以下三者共同消费：

1. 绘制/SwiftUI 或 UIKit view 层；
2. 触摸命中测试层；
3. accessibility 元素层。

布局模型至少应表达：

- 候选条 frame、内容区域、滚动/展开控件区域；
- 每个按键的 action、视觉 frame、命中 frame、accessibility label/value；
- 行、列、间距、底部系统 action 区；
- Shift、数字/符号、Emoji/Globe、空格、删除和 Return/Search 等 action key 的角色；
- 当前输入上下文导致的 action key label、enabled 状态和提交语义。

视觉 frame 与命中 frame 可以不同，但差异必须由布局模型显式产生并可测试；不能在 view 或 gesture handler 内临时扩大热区。

### 6.3 候选条

候选条位于字母/主按键区域上方，是独立的 L1 呈现区域：

- 单行横向候选为首批默认形态；
- 候选项按 Rust frame 的顺序和绝对身份显示；
- 当前选中项显示克制的系统风格高亮胶囊；
- 候选区域可显示展开/收起 affordance，但不能在 UI 层自行生成、重排或去重候选；
- 点击候选必须回到统一宿主事件入口；不能由候选 view 直接调用 `textDocumentProxy.insertText` 绕过 Rust；
- 没有候选或只有 preedit 时，候选条应有确定的高度/空状态策略，避免按键区域跳动；
- 首批不定义 L2 AI 星标或 AI 专属行。

截图中的 Emoji 候选只作为系统视觉参考；首批仅在 Rust L1 frame 实际提供对应数据时展示，否则不保留空的 Emoji 候选区域，也不在 UI 层伪造候选。

### 6.4 iPhone

首批以竖屏紧凑 QWERTY 形态为基线：

- 三个字母行和底部 action 行；
- 按键、空格、删除、Shift、数字/符号、Emoji/Globe 和系统 action 的显示由布局输入决定；首批隐藏未实现的语音/麦克风按钮；
- 不硬编码截图像素；使用系统坐标与可用高度计算；
- Portrait 是首批唯一验收方向，横屏不得伪装成已支持，也不得隐式复用竖屏行高。

对于系统键盘中由系统提供但 Lingxi 当前不支持的按钮，首批采用隐藏策略；不能放置一个看起来可用但没有语义的假按钮。

### 6.5 iPad

**2026-11-06 修订（证据纠正，不缩减已批准范围）：** 逐张直接查看 `ipad1.PNG`、`ipad2.PNG`、`ipad3.PNG` 后，三张均可见全宽 iPad 按键、左右 Shift 与数字/符号副标；主要区别是文档/搜索上下文、候选有无、Return/Search 与材质背景。早先“ipad1 已证明另一种紧凑布局”的勘察结论没有足够证据，不可作为布局参数来源。已批准的紧凑与完整两种变体交付目标仍保留，但布局任务必须先采集并区分真实 iOS 27 系统形态；如紧凑形态实际依赖已延期的浮动/分屏能力，须明确解决该范围冲突后再实现，不伪造一种“原生”布局。

**2026-11-06 修订（原生采集补证）：** 独立的合成 UIKit 文本宿主在 iOS 27.2 Simulator 中使用实际 `zh-Hans` 输入模式，采得 iPad mini (A20 Pro) 的四行停靠键盘（756 pt 宽、340 pt 总高）和 iPad Pro 13-inch (M5) 的五行停靠键盘（1032 pt 宽、403 pt 总高，含独立数字行）。两者 screen scale 均为 2，普通文本 Return 上下文、浅色、默认 Large 字体类别。首批“紧凑/完整”分别指这两种停靠结构，不指浮动/分屏；无需扩大已批准范围。这些是特定模拟器/上下文的观测值，不是 Apple 常量或真机等同声明。参数、裁图和完整采集条件由 Task 5 基线记录承载；模式选择仍使用运行时 bounds/可用高度，不能以设备型号分支。

iPad 不使用单一常量布局：

- 通过布局策略选择紧凑四行或含独立数字行的完整五行变体；
- 完整变体支持左右 Shift、底部 Globe/`123`/空格/Return 等系统式分布；
- 紧凑变体与完整变体共享 action 语义和候选条协议，不共享所有几何常量；
- 首批必须同时提供两种变体；由可用 bounds、键盘高度和系统输入视图约束选择，不能通过固定设备型号判断；
- iPad 横屏、浮动键盘、分屏和外接键盘的布局应通过不支持/降级策略安全处理，首批不作为发布验收项。

### 6.6 材质、颜色和字体

- 浅色/深色首先使用系统语义颜色和 trait collection，避免复制截图中的静态 RGB。
- 半透明背景和模糊应由 UIKit 系统材质或经过实机验证的等价实现提供；不把截图中的壁纸颜色当作键盘颜色。
- 字体、字重、圆角、阴影、间距和 alpha 需要在目标 iOS SDK 上以 logical points 采集，记录来源、设备、系统版本和 scale。
- 任何“像原生”的数值都必须附带测量来源；截图中无法测出的参数标为待测，不得伪装成 Apple 官方常量。
- 动态字体纳入首批验收：候选文字、按键文字和可访问文字必须适配 content size category，不得裁切或导致按键不可用；增大对比度和减少透明度至少不能导致文字不可读或命中区域失效。

## 7. 输入事件与 L1 行为

### 7.1 统一事件入口

所有触摸和系统 action 先转换为平台无关的输入事件，再交给宿主/Rust：

- 字母/拼音键；
- Shift/Caps Lock；
- 删除前文；
- 空格/候选确认；
- Return/Search；
- 数字/符号/字母层切换；
- Globe/键盘切换交还系统；
- 候选点击、候选展开/收起和候选导航。

View 不直接拥有文本提交权。事件处理应保持实时、串行、可测试，并能区分当前 session/generation 的 stale 事件。

### 7.2 候选选择

- L1 候选顺序由 Rust 决定；
- 候选 UI 保存候选的绝对 identity，而不是只保存当前数组位置；
- frame 更新后旧候选点击必须通过 generation/identity 校验；失效时丢弃，不提交错误候选；
- 候选点击、键盘数字选择和翻页/展开动作都走同一个语义入口；
- 用户已经确认候选后，晚到的同一旧 frame 不能重新渲染或覆盖状态。

### 7.3 Preedit 与 committed 文本

- preedit/marked text、raw input 和 committed text 按 Rust frame 的字段语义分别处理；
- 全拼和小鹤双拼均必须保留 raw input 与 display/decoded 表示的分离；回车上屏遵守键盘输入 v2.0 规范；
- `UITextDocumentProxy` 的提交失败或能力不足必须产生结构化宿主错误并进入确定性恢复，而不是重复插入；
- UI 回显不能成为第二份输入法状态源。

### 7.4 Action key

Return/Search 等底部 action key 的 label、颜色和 enabled 状态来自输入上下文能力与宿主策略：

- 普通文本字段通常显示 Return/换行语义；
- 搜索字段显示 Search 语义；
- 无可提交查询时 Search 可以禁用或按系统基线显示不可用；
- 不能固定绘制蓝色 Search 再由点击 handler 猜测实际行为；
- 代理不能执行某 action 时，使用明确降级并记录测试结果。

## 8. 数据、资源和持久化

### 8.1 词库

首批采用以下词库装载边界：

- 静态词库资源随键盘扩展 bundle 提供，不通过 App Group 让主 App 参与词库写入；
- iPhone/iPad 使用同一套 Rust 词库语义，具体资源体积按扩展内存预算决定是否使用 seed/裁剪版本；
- 实施计划必须验证资源路径满足当前 FFI 的绝对 UTF-8、非 NUL 路径要求；
- 如果内存预算要求裁剪，只替换资源构建产物，不改变 Rust core 的输入语义和 ABI。

词库选择不能在 UI 层临时决定，也不能因为 iOS 资源路径不同而改动 Rust 引擎语义。

### 8.2 学习数据

若当前 L1 学习已进入可用路径，iOS 宿主应只通过既有 `persist`/维护入口保存；不在首批重新设计学习算法。首批学习数据由键盘扩展独有并写入 App Group 中的扩展专用路径；主 App 不直接修改学习数据，避免两个进程并发改变 Rust 学习状态。实施计划仍需明确写入防抖和停用/重建时机，以及数据损坏或不可写时如何保持 L1 可用。

### 8.3 配置

首批只暴露 L1 必需配置，并支持全拼与小鹤双拼切换；选择写入 App Group 中的 `config.json`，键盘扩展读取配置并初始化通用 Rust core。AI、云端、Provider 和 L3 consent 不进入 iOS 首批 UI 或配置迁移。未知配置按项目既有 fail-closed 规则处理。

## 9. 测试和验收

### 9.1 Rust/FFI

- 复用现有 Rust 单元、集成和回归测试；
- 增加 iOS target 的 `engine` 与 `ffi` 构建检查；
- 对 iOS 宿主实际调用的 ABI 做最小 smoke test：create → process → frame decode → persist/maintain → destroy；
- 验证 frame 指针生命周期、字符串深拷贝和串行调用契约；
- 验证 stale generation/identity 事件不会改变当前状态。

### 9.2 Swift 单元/集成

至少覆盖：

- iPhone/iPad 不同尺寸和 safe area 下布局模型；
- 紧凑/完整 iPad 布局选择；
- 绘制 frame、命中 frame、accessibility frame 一致性；
- light/dark 和 action key 状态；
- 代理能力缺失时的降级；
- 输入事件转换；
- 候选 identity/generation 失效；
- 生命周期重建、清理和 persist hint；
- VoiceOver 元素、标签、操作和 focus 顺序；
- content size category 下的候选/按键文字布局；
- 不让 View 旁路提交文本的架构约束。

### 9.3 真实设备/系统验收

目标设备矩阵至少应明确记录：

- 一台 iPhone；
- 一台 iPad；
- iOS 26 作为最低兼容/部署范围；当前 iOS 27 SDK/系统作为首发唯一视觉和行为采集基线；
- portrait 基线；
- iPad 紧凑布局和完整布局各一组；
- light/dark；
- 普通文本字段和搜索字段；
- Full Access 开/关；
- 内存峰值和扩展被系统终止后的恢复。

视觉验收采用截图叠加/差异检查，但结果应区分：

- 结构差异；
- 几何差异；
- 字体/基线差异；
- 材质/颜色差异；
- 系统版本造成的差异。

不能只报告平均延迟。输入热路径至少记录 P50/P95/P99；本阶段在没有实际设备测量前，不声称达到项目宪法中的性能基线。

### 9.4 覆盖率

按项目通用测试要求，新增 Swift 逻辑和宿主边界应提供单元、集成和关键用户流测试，并以 80% 以上覆盖率为目标/验收门槛；若键盘扩展环境无法直接运行某类测试，必须记录替代测试及未覆盖原因。

## 10. 实施约束和设计取舍

### 10.1 采用的方案

- 新建 `apple/ios` 主 App + 键盘扩展，不把 iOS 文件塞进 macOS target；最低兼容/部署范围为 iOS 26，首发视觉和行为采集基线为当前 iOS 27 SDK/系统。
- 复用全平台通用 Rust core 与窄化的 L1 FFI；不在 Swift UI 里重写拼音、候选或学习语义。
- 共享值类型/协议可以抽出，但平台生命周期、事件、文本代理、布局和 UI 独立；必要的 Rust `platform-only` 代码必须显式隔离并记录理由。
- 首批建立 iPhone/iPad portrait 的可测量布局系统，同时交付 iPad 紧凑和完整布局。
- 首批支持全拼和小鹤双拼；候选条和 action key 都由输入上下文/帧语义驱动，不以截图硬编码。
- 首批纳入基础 VoiceOver 和动态字体验收；硬件键盘、横屏、浮动键盘和分屏不作为首批发布验收项。
- 未实现的语音/麦克风按钮隐藏；Emoji 只在 Rust L1 实际提供数据时显示。

### 10.2 让后续更难的地方

- 共享层边界会增加 target、测试和 ABI 适配成本；这是换取 macOS/iOS 不互相污染的代价。
- 窄化 FFI 需要明确哪些现有入口是 L1 必需的；未来 AI/L2/L3 接入时要再设计 iOS capability，而不是直接复用 macOS 宽接口。
- 用运行时布局模型而不是固定截图常量，会增加设备矩阵和视觉回归工作，但能避免 iPhone/iPad/系统版本变化时反复重写。
- `UITextDocumentProxy` 的能力差异要求更多降级测试；这是避免把 macOS 原子编辑假设带入 iOS 的必要成本。

### 10.3 明确拒绝的捷径

- 直接把 macOS SwiftPM target 改成同时支持 UIKit；
- 复制 KeyboardKit/Tasty 的 UI 或闭源实现；
- 先用固定屏幕尺寸做 demo 再承诺后续可扩展；
- 让按钮 view 直接写 `textDocumentProxy`；
- 在首批把云端 AI、语音或剪贴板混入键盘扩展；
- 为模拟截图而伪造 Rust 候选、Emoji 或 Search 行为。

## 11. 待实施者决定但必须记录的事项

以下属于实现计划可决定的工程细节，不改变首批产品范围，但必须在计划或决策记录中写明：

1. `apple/ios` 使用 SwiftPM、Xcode project，还是二者组合；
2. 共享 Swift target 的确切拆分和命名；
3. UIKit 纯 `UIView`、SwiftUI、或混合渲染方式；项目原则是不引第三方 UI 库；
4. iPhone/iPad 首批使用的具体布局算法与 view hierarchy；
5. Rust staticlib 在 device/simulator 的构建和链接方式；
6. 最小 ABI 调用集合以及需要新增的 iOS-safe 配置入口；
7. 测试 double、snapshot 工具和设备截图采集流程；
8. App Group 中 `config.json`/L1 设置和扩展专用学习路径的具体文件布局与迁移处理；
9. 对系统不支持按钮和代理能力缺失的具体 UI 降级文案/视觉处理；
10. 当前 iOS 27 SDK 下 VoiceOver、动态字体和两种 iPad portrait 布局的具体测试工具与基线采集流程。

## 12. 已裁决事项

以下范围由项目负责人确认，或在其授权下由本设计作出决定；实施计划不得静默扩大或缩小：

1. **系统基线：** 最低兼容/部署范围为 iOS 26；首发只以当前 iOS 27 SDK/系统作为视觉和行为采集基线，iOS 26 需要通过兼容性验证但不作为首发视觉标尺。
2. **交付物：** 主 App 与键盘扩展同批建立。主 App 只承担输入方案设置、启用引导和必要的本地诊断；实时输入全部在扩展内完成。
3. **共享边界：** App Group 共享 `config.json`/L1 设置；静态词库随扩展资源提供；学习数据放在 App Group 的扩展专用路径，由扩展独占写入，主 App 不直接修改。
4. **设备与方向：** 首批只验收 iPhone/iPad 竖屏；iPad 紧凑布局和完整布局必须同时交付。横屏、硬件键盘、浮动键盘和分屏/多窗口不属于首批发布验收，但必须安全降级。
5. **无障碍：** 基础 VoiceOver 语义和动态字体/文字缩放纳入首批验收；实现不得因扩大文字导致裁切、不可操作或命中区域失效。
6. **输入方案：** 首批支持全拼和小鹤双拼；两者都使用同一套全平台 Rust core 语义，并保留 raw input 与 display/decoded 表示分离。
7. **语音入口：** 首批隐藏未实现的语音/麦克风按钮，不放置无语义的占位按钮，也不把录音能力引入键盘扩展。
8. **Emoji 候选：** 只有 Rust L1 frame 实际提供对应数据时才显示；没有数据时不保留空的 Emoji 区域、不在 UI 层伪造候选。

## 13. 当前结论

在本文获得批准后，下一步不是直接写代码，而是为本文编写实施计划。计划应先处理：

1. iOS target/扩展工程骨架与 Rust staticlib 构建；
2. 共享值类型与窄宿主边界；
3. `UIInputViewController`/`UITextDocumentProxy` 最小生命周期；
4. iPhone portrait 布局和候选条；
5. iPad 布局变体；
6. 真实设备视觉与输入行为验收；
7. 纳入基础 VoiceOver、动态字体和两种 iPad portrait 布局验收，并记录横屏、硬件键盘、浮动键盘和分屏的安全降级边界。

在用户批准本文前，不创建 iOS 工程、不新增 target、不安装第三方依赖、不修改 Rust ABI，也不执行实现计划。
