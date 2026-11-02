# 灵犀语音底部紧凑胶囊设计

## 意图

把语音输入浮层改成接近 Typeless 参考图的低干扰胶囊：体积小、固定在当前目标屏幕的底部中央、只呈现当前语音状态和必要的关闭入口。用户通过既有按住快捷键控制开始和结束，浮层不再承担录音控制面板的职责。

当前浮层约为 `300×104`，使用光标附近定位，并显示 Start、Done、Cancel、Open Settings、阶段、时长和错误详情。它占据了过多视觉空间，也把已经由 `VoicePipeline` 管理的录音控制重复暴露在 UI 中。本次改动只重做显示层和完成态生命周期，不改变 VoiceHost 的识别、精修、上屏和快捷键状态机。

## 目标

- 将浮层固定在本次 take 目标屏幕的 `visibleFrame` 底部中央，位于 Dock 上方并保留稳定边距。
- 将胶囊缩小到适合状态提示的尺寸，默认目标约为 `220×56`；最终尺寸由 AppKit intrinsic content size 和最长支持文案共同确定，不能因文案溢出而截断关键状态。
- 录音中只显示一个 X 关闭按钮和真实音量波形；准备、停止、精修和终态显示简短状态文字。
- 移除 Start、Stop/Done、Settings 按钮，以及实时转写、最终文本和录音时长展示。
- X 与 Esc 使用同一语义：活动 take 中取消录音；终态中关闭胶囊并停止自动隐藏计时。
- 识别完成或失败后胶囊继续显示一段可配置时间，默认 15 秒；用户可在偏好设置选择 10、15、20 或 30 秒，计时结束自动隐藏。
- 保留当前非激活浮动窗口、真实音频波形、`VoiceOverlayPresentation` 的 offscreen/headless 测试语义和多屏屏幕快照选择。
- 旧版 `voice-settings.json` 能继续读取；旧的光标定位值不再影响运行时。

## 非目标

- 不重写 VoiceHost、SpeechProvider、精修路由、IMK 上屏或全局快捷键监听。
- 不跟踪光标移动，也不在 take 过程中重新选择屏幕。
- 不新增 SwiftUI 窗口、第二套状态机或第二路音频采集。
- 不在胶囊中加入开始、结束、确认、设置或文本编辑功能。
- 不改变录音取消、停止、精修失败回退和一次上屏的既有产品语义。

## 反目标

- 胶囊不能成为持续占据屏幕注意力的大面板。
- 不能通过展示实时 transcript、final transcript 或伪造的 Thinking/Searching 状态来增加信息密度。
- 不能为了兼容旧的 cursorPreferred 设置继续保留光标定位分支。
- 不能让自动隐藏计时器取消活动录音、截断精修或影响上屏；计时只适用于终态显示。
- 不能让 X 在终态触发第二次取消或重新进入 VoiceHost。

## 现状与边界

`/Volumes/TBU/Workspace/Lingxi/apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift` 已负责非激活 `NSPanel`、状态映射、实际音量波形和录音计时；`/Volumes/TBU/Workspace/Lingxi/apple/macos/Sources/InputController/VoicePipeline.swift` 已负责快捷键按下/释放、Esc、目标锚点快照和 pipeline 生命周期。`VoicePipeline.start()` 仍会传入目标锚点，但新布局只使用其中的 `screen.visibleFrame`，忽略 `cursorRect`。没有锚点时继续回退到 `NSScreen.main` 的可见区域。

`/Volumes/TBU/Workspace/Lingxi/apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift` 是语音设置的持久化入口。新增字段必须是可选解码并带默认值，保证旧 JSON 仍可用。旧 `overlayPlacement` 字段可以继续保留在 Codable 结构和公共 `VoiceSettings` 中以维持现有调用方和文件兼容，但加载、保存和运行时布局统一归一为 `.bottomCenter`；偏好页删除位置选择项，不再向用户展示失效设置。

## 方案比较

### 方案一：只删按钮并缩小现有垂直布局

改动最小，可快速移除控制按钮并接入自动隐藏。但当前布局以工具面板为中心，阶段、时长和错误行仍会造成较高高度，与参考图的紧凑胶囊不一致，因此不采用。

### 方案二：保留控制器，重做为紧凑状态胶囊（采用）

保留 `VoiceOverlayController`、`NSPanel`、Host 状态链和波形 view，只重建内容视图、固定底部布局、X/Esc 处理和终态计时。这条路线能改变用户看到的全部关键行为，同时不触碰已验证的录音和快捷键管线，风险和测试范围可控。

### 方案三：新建 SwiftUI 浮层

视觉自由度最高，但会增加 AppKit/SwiftUI 窗口生命周期、严格并发边界和测试成本；本次需求不需要新的 UI 技术栈，因此不采用。

## 目标行为

### 定位与尺寸

- `VoiceOverlayLayout.frame` 提供明确的 bottom-center 计算：`visible.midX - size.width / 2`，垂直位置使用 `visible.minY + bottomInset`，并在 visible frame 内夹紧。
- `bottomInset` 采用小而稳定的常量，保持胶囊位于 Dock 上缘之上；布局测试使用固定 `VoiceScreenFrame` 验证中心点、底部边距和多屏坐标。
- `cursorRect` 不参与布局决策；`anchor.screen` 只决定使用哪一个屏幕的 `visibleFrame`。本次 take 期间窗口不随光标、焦点或屏幕变化移动。
- 胶囊由短文案和波形的 intrinsic size 决定，不能依赖固定大面板容纳旧的按钮行。测试验证内容 view、背景 effect、关闭按钮和波形均在窗口边界内。

### 状态显示

| `VoiceOverlayPhase` | 胶囊显示 | X 行为 |
| --- | --- | --- |
| `idle` | 不显示或保持隐藏 | 无 |
| `preparing` | “准备中”或等价短文案 | 取消当前 take |
| `listening` | X + 波形 | 取消当前 take |
| `stopping` | “正在处理”或等价短文案 | 取消当前 take |
| `refining` | “正在精修”或等价短文案 | 取消当前 take |
| `completed` | “完成” | 隐藏胶囊并取消自动隐藏 |
| `failed` | 短错误文案 | 隐藏胶囊并取消自动隐藏 |
| `cancelled` | 立即隐藏 | 无 |

不显示 `previewText`、`rawText`、`finalText` 或 `durationMilliseconds`；这些字段继续保留在状态模型中供兼容调用方和诊断使用。失败态不再提供 Open Settings 按钮，用户只需关闭胶囊，详细恢复入口仍由偏好页和既有系统设置入口负责。

### 录音和关闭语义

- 快捷键按下、释放和 Esc 仍由 `VoicePipeline` 调用 `start()`, `stop()`, `cancel()`；浮层删除 `startButton` 和 `stopButton` 不改变这些调用。
- X 按钮调用一个统一的关闭入口：活动阶段调用 `cancel()`；`completed`/`failed` 阶段调用 `hide()`。
- `windowShouldClose` 复用同一关闭入口，避免窗口系统关闭和 X 产生不同语义。
- 进入 `completed` 或 `failed` 时启动一次终态自动隐藏计时；开始新 take、手动关闭、取消或析构时必须使该计时失效。自动隐藏只调用 `hide()`，不调用 Host 的 stop/cancel。
- 终态延时由 `VoiceSettings.overlayDismissDelaySeconds` 提供，值只在主线程快照读取；设置变更对下一次终态生效，不重置当前已运行的计时器。

## 数据与设置契约

给 `VoiceSettings` 增加 `overlayDismissDelaySeconds`，默认 `15`。`StoredSettings` 对该键使用可选解码，缺失、非支持值或越界值归一为默认值。提供有限的设置选项 `[10, 15, 20, 30]`，偏好页新增稳定标识 `voiceOverlayDismissDelay`，显示为“完成后显示时长”。保存时只写整数秒，不写新的配置文件，也不写任何敏感数据。

旧 `overlayPlacement` 字段继续读写以维持 JSON 结构兼容，但所有加载的 `VoiceSettings` 和 pipeline 更新都使用 `.bottomCenter`。偏好页移除 `voicePlacementPopup` 和 `voicePlacement` 项；`VoiceSettingsView` 在复制设置时保留新字段，并不增加位置控件。需要更新现有 VoiceSettings contract、store、preferences 和 view 测试，确保旧 JSON 缺少新键时仍能成功加载。

## 实现范围

主要修改：

- `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`：紧凑内容层、X 入口、底部中心布局、终态 one-shot timer、状态文案。
- `apple/macos/Sources/LingxiVoiceHost/VoiceTypes.swift`：增加完成态显示秒数并提供默认值；保留兼容的旧位置字段。
- `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift`：新字段迁移、有效值归一、位置统一为 bottom center。
- `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsView.swift`：复制和更新新设置字段。
- `apple/macos/Sources/InputController/VoicePipeline.swift`：不再把用户位置选择用于 overlay；更新设置时传入显示延时和固定 bottom center。
- `apple/macos/Sources/InputController/PreferencesWindowController.swift`：删除位置选择，增加完成态显示时长选择和保存/回填。
- `apple/macos/Sources/InputController/PreferencesCategories.swift`：替换语音页项目标识。

测试覆盖：

- `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayLayoutTests.swift`：固定底部居中、多屏、边距、紧凑内容边界和波形范围；删除 cursor placement 作为生产行为的断言。
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`：只验证 X/窗口关闭语义、状态显示不泄漏文本、完成/失败自动隐藏、手动关闭取消计时、新 take 清理旧终态计时、headless/offscreen 不显示真实窗口。
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift`：旧 JSON 迁移、新字段 round-trip、非法值回退和位置归一。
- `apple/macos/Tests/LingxiVoiceHostTests/VoiceContractTests.swift`、`apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`、`apple/macos/Tests/TrackBTests/PreferencesSidebarTests.swift`：更新设置字段与偏好项契约。

## 验收标准

1. 生产 normal presentation 的胶囊在当前目标屏幕底部水平居中，光标移动不会改变其位置；多屏使用当前目标屏幕的 visible frame。
2. 胶囊只显示必要状态、真实波形和一个 X 关闭入口，不显示 Start/Stop/Done/Settings、实时转写、终稿或时长。
3. 按住快捷键仍能开始录音，释放仍能结束，Esc 和 X 在活动阶段都能取消；终态 X/Esc 只隐藏 UI，不二次取消。
4. completed/failed 状态按设置值停留后自动隐藏；默认 15 秒；10/15/20/30 秒可在偏好页读写；旧设置文件无该字段时正常加载。
5. 开始新 take、取消、手动关闭和析构都不会留下有效计时器；自动隐藏不会触发 stop、cancel 或额外上屏。
6. `cd /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-capsule/apple/macos && swift test --filter VoiceOverlay && swift test --filter VoiceSettingsStoreTests && swift test --filter VoiceHostWiringTests && swift test --filter PreferencesSidebarTests` 通过；随后按项目要求运行完整 `swift test`，如安全输入环境影响既有测试，必须如实记录。
7. 不修改 Rust 核心、FFI、云端凭据、Keychain、输入法 L1–L3 或语音识别/精修协议。

## 留给实现者的决定

- 在目标尺寸附近根据实际字体和 accessibility layout 选择最终胶囊宽高与底部边距，只要满足布局与视觉验收即可。
- 选择 AppKit 控件的具体 SF Symbol、颜色和圆角参数，但必须沿用语义清晰、低干扰的系统样式，并确保 X 有可访问性标签。
- 对失败原因选择短的用户可读映射；不能把 transcript 或内部错误堆栈放进胶囊。
- one-shot timer 可以使用主线程 `Timer` 或现有可注入时钟，只要测试能确定性证明启动、取消和自动隐藏。
