# Lingxi 独立语音输入架构与 macOS 原生宿主设计

- 日期：2026-10-31
- 状态：待用户批准（builder check 已完成并回填）
- 实施分支：`voice-native-host`
- 关联文档：
  - `docs/decisions/2026-10-04-voice-rust-kernel.md`
  - `docs/superpowers/specs/2026-10-04-macos-voice-host-design.md`
  - `docs/superpowers/plans/2026-10-04-ai-voice-kernel.md`

## 1. 背景与意图

Lingxi 已有一套较完整的 Rust 语音识别后文本内核，但 macOS 端尚无实际采音、Speech Provider、语音 FFI、语音 UI 和文本输出链路。本次工作的核心不是复制某个参考项目，也不是从零重写已有内核，而是：

1. 把现有 Rust 语音能力通过明确、可测试的契约连接到 macOS；
2. 建立可靠、完全离线的 Apple Speech 识别宿主；
3. 修复会话身份、取消、迟到结果、背压和最终文本输出等跨层问题；
4. 清理语音路径中不符合产品目标的自动续写与确定死代码；
5. 让语音成为与键盘高度解耦、语言无关、未来可抽离为独立 App 的产品模块。

语音输入不是拼音/双拼的另一种输入模式。它不经过 L1 组合、候选、键盘学习或中文专用排序，也不受当前键盘输入语言限制。

## 2. 目标

- 在 Lingxi 内提供可实际使用的独立语音输入功能。
- 首版使用 macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber`，模型安装后完全离线识别。
- 打通：权限 → 模型准备 → 采音 → 转码 → ASR → Voice FFI → Rust 文本状态 → 预览/终稿 → 输出。
- 支持 Apple 离线 Speech Provider 支持的语言；架构、协议、UI 和文本处理不得写死中文。
- 预览只显示在独立语音 UI；终稿只向目标应用发布一次。
- 快速开始/停止/取消重录、迟到 ASR 回调、迟到 AI 结果和模型回调均不能污染新会话。
- 音频队列必须有界；不得静默无限堆积或在普通路径丢失文本。
- 可选终稿精炼失败、超时或不可用时，必须提交未精炼的原始识别文本。
- 语音故障不得阻塞或破坏键盘 L1。
- 首版代码可在未来独立 App 中复用，只需替换应用壳、入口和输出适配器。

## 3. 非目标与反目标

### 非目标

- 本次不同时交付独立语音 App、独立安装器或全局辅助功能 App。
- 不实现 Whisper/whisper.cpp Provider；只保留未来可实现该协议的边界。
- 不实现云端 ASR，不在后台静默上传音频。
- 不承诺自动检测一段话中的多种语言或自动切换 Locale。
- 不把实时 partial 持续输入目标应用；首版只在独立面板中预览。
- 不修改拼音、双拼、候选、混合输入、L2/L3 或键盘学习语义。
- 不实现翻译、整句续写、聊天或语音命令系统。
- 不持久化原始音频，不建立语音历史数据库。

### 反目标

以下情况即使“能识别文字”也视为失败：

- Voice Host 依赖 `InputController`、拼音引擎或键盘组合状态才能运行。
- Rust `ai` 引入 PCM、VAD、ASR、网络、模型下载、tokio/rayon 或系统时钟。
- UI、Rust 协议或精炼提示词写死 `zh-CN`。
- 旧会话的 final/refinement 在新会话上屏。
- 为等待 AI 精炼而无限延迟原始终稿。
- 音频或识别队列无界增长，或溢出后静默继续并伪装成功。
- 语音文本隐式进入中文 n-gram、用户词典或键盘 L3。
- 未安装离线模型时静默退回云端识别。

## 4. 已确认的现状

### 4.1 可复用资产

- `core/crates/ai/src/runtime/voice.rs:53-63` 已提供 `AiRuntime::apply_voice(VoiceInput) -> VoiceFrame`。
- 已有 payload 覆盖 Start/Ready/AudioProgress/Hypothesis/Committed/Finish/Final/Cancel/Fail/TimerFired/Dispose。
- 已有单活动会话、单墓碑、generation、session/take 语义、8192 字节文本上限和有界 effects。
- 已有 preview、committed 单调前缀、final 权威修订、结构化错误和统计。
- `core/crates/ai/src/runtime/mod.rs:433-440` 已有显式 `request_voice_refinement`。
- `core/crates/ai/src/runtime/deliver.rs` 已有 request identity 与 ProviderResult 投递机制。
- `core/crates/ffi/src/ai_abi.rs` 已有 panic 边界、序列化、borrowed buffer 和 frame 上限基础设施；只复用实现模式，不共享键盘宿主 handle。
- `apple/macos/Sources/AIHostBridge` 与 `RustHostBridgeFFI` 已有 Swift/Rust 传输模式；只作为实现参考，不成为 Voice Host 的依赖。
- `InputController` 菜单和 IMK client 可作为当前 App 的薄适配层，但不进入语音核心。

### 4.2 缺失与问题

- `apple/macos/Package.swift` 当前没有音频、Speech Provider 或 Voice Host target。
- 没有麦克风/语音识别权限、采音、转码、模型安装、语音面板和语音输出实现。
- 没有 `VoicePayload` / `VoiceFrame` 的 C ABI 与 Swift 编解码。
- 没有宿主 TimerFired、ProviderRequest 执行和 VoiceOutcome 输出适配。
- `core/crates/ai/src/runtime/voice.rs:447-487` 会在 preview 更新时自动调度 Voice Track B continuation；这不符合独立语音听写目标。
- `core/crates/ai/src/runtime/deliver.rs:52-66` 存在 dead-code 允许属性覆盖的未使用 helper。
- `core/crates/ai/src/voice/types.rs:154-156` 存在未使用 FailureCode 构造器。
- `core/crates/ai/src/constants.rs:24-29` 的注释与 Voice Track B 实际运行方式不一致。
- `Scheduler::cancel_all()` 未覆盖独立 Voice Track B slot；移除该 slot 后应重新核对所有取消路径。

## 5. 参考项目映射

| 参考模式 | 采用内容 | 不采用内容 |
|---|---|---|
| FluidVoice | 实时音频 callback 极薄、预分配有界缓冲、worker 转码、会话身份、输出前目标重验 | 把整套 ASRService/AX 状态机搬进 Lingxi |
| WhisperLiveKit | stable prefix / replaceable suffix、文本稳定与 endpoint 分离、EOF drain、有界队列、warmup 观测 | token-timestamp/LocalAgreement 进入 Rust；照搬未实测参数 |
| typeflux | live preview 与稳定文本分离、停止时 drain、迟到结果隔离 | 频繁向目标应用 live typing |
| opentypeless | Provider-neutral STT、显式 PipelineState、结构化输出结果 | callback 重转换、静默 drop、剪贴板状态风险 |
| pi-voice | 资源 reservation、取消时 flush/discard 语义、模型完整性意识 | 首版自建 whisper.cpp 模型系统 |
| vocotype-cli | raw/final 诊断、启动准备与降级 | 整段识别、过期结果直接上屏 |

参数如 chunk 大小、队列容量、超时和裁剪边界在 Lingxi 中是独立实现选择，必须通过固定音频和真机测试验证，不宣称继承参考项目性能。

## 6. 方案比较与已选路线

### 方案 A：Apple 原生 Speech Provider（已选）

- 优点：与 macOS 26 最低版本一致；系统级离线模型、流式结果和语言资产管理；无第三方依赖；最快打通完整可靠链路。
- 代价：不同 macOS 版本的结果归属和并发语义仍需隔离测试；稳定前缀必须由 Swift 适配层计算。
- 决策：用户已选择此路线。

### 方案 B：Whisper + 自建分段

- 优点：Provider 自主可控，可实现 LocalAgreement、模型校验和精确延迟控制。
- 代价：模型、FFI、VAD、音频重采样和性能工作量大，会延后真正连线。
- 决策：不在首版实施；新增 Provider 不得改变 Voice Host 与 Rust 协议。

### 方案 C：首版双 Provider

- 优点：尽早比较引擎。
- 代价：同时调试两套模型和生命周期，集成风险过高。
- 决策：拒绝；先用 A 建立契约和测试基线。

## 7. 总体架构与依赖方向

```text
Lingxi App / 未来独立 App
        │
        ▼
VoiceApplicationAdapter（薄应用壳）
        │ 只依赖 Voice Host 公共接口
        ▼
LingxiVoiceHost（Swift，语言无关）
  ├─ VoiceSessionCoordinator
  ├─ AudioCapture / PCM converter
  ├─ SpeechProvider
  │    └─ AppleSpeechProvider（首版）
  ├─ VoiceModelPreparation
  ├─ VoiceOverlay / VoiceSettings
  ├─ VoiceHostBridge
  │    └─ RustVoiceBridgeFFI → 独立 LxVoiceHost → Rust ai
  ├─ VoiceEnvironment（权限/目标/secure-input 端口）
  └─ VoiceTextOutput（端口）
       ├─ 当前：IMKVoiceTextOutput
       └─ 未来：Accessibility / Pasteboard / 独立 App 输出
```

依赖规则：

- `LingxiVoiceHost` 不得依赖 `InputController`、L1、拼音/双拼、候选或键盘设置，也不依赖现有 `AIHostBridge`、`RustHostBridge`、`HostSupport` 等 IME 模块。
- `InputController` 只能作为当前应用 composition root：创建 Voice Host、提供菜单入口、注入 IMK 环境和输出适配器。
- `LingxiVoiceHost` 不直接调用 C ABI；通过独立 `VoiceHostBridge` 和 `RustVoiceBridgeFFI`。
- 语音使用独立 `LxVoiceHost`，内部只拥有 `AiRuntime`，不拥有或共享键盘 Engine/L1 handle，也不进入 `HostExecutionContext.shared.queue`。
- 音频 callback、转换 worker 和 ASR worker 不直接调用 Rust；事件统一送到 `@MainActor` Voice Host，再进入语音专属单线程 AI runtime。Rust 文本处理有界且短小，不在该边界执行音频转换或网络等待。
- Rust 继续只接收文本与宿主时间；Swift 保留 PCM、VAD/endpoint、ASR、模型、网络、UI 和系统 API。
- 未来独立 App 可以复用 `LingxiVoiceHost`、Provider、VoiceHostBridge、RustVoiceBridgeFFI 和 Rust 内核，不链接 InputController 或键盘 bridge。

## 8. Swift 模块设计

### 8.1 Package 与文件边界

新增独立 target `LingxiVoiceHost`，建议文件：

- `VoiceTypes.swift`：会话身份、状态、事件、错误、语言与输出结果。
- `VoiceSessionCoordinator.swift`：宿主状态机、take 隔离、终稿发布门禁。
- `AudioCapture.swift`：权限、AVAudioEngine、音频回调和有界缓冲。
- `AppleSpeechProvider.swift`：SpeechAnalyzer/Transcriber、Locale、识别事件。
- `SpeechProvider.swift`：可替换 Provider 协议。
- `VoiceModelPreparation.swift`：AssetInventory、离线资产状态与下载进度。
- `VoiceHost.swift`：组合生命周期、Rust frame effects、timer 与 refinement。
- `VoiceOverlay.swift`：独立语音面板，不依赖候选窗。
- `VoiceSettingsStore.swift`：语音专属设置。
- `VoiceMetrics.swift`：有界、低开销诊断。
- `VoiceTextOutput.swift`：输出端口与值类型。
- `VoiceEnvironment.swift`：权限、secure-input 和当前目标快照端口。
- `VoiceHostBridge.swift`：语音专属 Rust 高层接口与 Codable 类型。

新增独立 `RustVoiceBridgeFFI` target，只依赖 voice C API 与值类型，不依赖键盘 bridge。当前 IMK 环境和输出适配器放在 InputController 侧，例如 `IMKVoiceEnvironment.swift`、`IMKVoiceTextOutput.swift`。它们只能实现端口，不拥有语音状态。

### 8.2 会话身份与单所有者

```swift
struct VoiceSessionIdentity: Equatable, Sendable {
    let sessionID: UUID
    let take: UInt64
}
```

- 每次开始创建新的 `sessionID + take`；同一 session 重试使用新 take。
- Audio、ASR、模型准备、timer 和 refinement 回调均携带可验证身份。
- Rust `session_id` 使用同一 UUID 的字符串形式；Swift 不另建第二套会话状态机。
- Voice Host 是唯一发布所有者；Provider 不得直接更新 UI 或输出文本。
- Voice Host 在 `@MainActor` 拥有独立 `LxVoiceHost`；同一 handle 不跨队列共享，不与键盘 runtime 争用 `HostExecutionContext.shared.queue`。
- 新 take 生效后，旧 take 结果无论多晚都必须丢弃。
- 同时最多一个采音/识别 take。重新开始前必须使旧 take 失效；旧任务的异步清理不得阻塞新会话身份推进。

### 8.3 宿主状态机

```text
Idle
  → Preparing
  → Capturing
  → Stopping / Finalizing
  → AwaitingRefinement（可选）
  → Completed

任意非 Idle → Cancelled
Preparing/Capturing/Stopping → Failed（可带 raw fallback）
```

- `start`：检查 secure input、权限、Locale 和模型；准备音频与 Provider。
- `stop`：幂等；停止新音频，drain SpeechAnalyzer，等待 final。
- `cancel`：幂等；立即使发布身份失效，丢弃所有未发布文本。
- `finish`：请求正常停止并提交一次终稿。
- Final 到达后，若语音精炼开启则立即自动进入 AwaitingRefinement；否则立即发布 raw Final。精炼不需要第二次用户确认。
- `fail`：区分权限、模型、音频、识别、背压、内部错误。
- 完成、取消或失败后释放本 take 的音频与 Provider 资源。
- 所有状态转换和发布判断在 `@MainActor` 串行执行。

### 8.4 采音、转换与背压

- 实时音频 callback 只做样本拷贝/写入预分配缓冲，不做 `AVAudioConverter`、格式转换、文件 I/O、日志格式化或锁等待。
- 独立转换 actor/worker 将设备格式转换为 SpeechAnalyzer 所需 PCM。
- 初始资源上限：最多 8 个待处理 native buffer，以及最多 2 秒已转换 PCM；实现时以样本数和 buffer 数共同限制，而非仅限制任务数。
- 队列满时不得无限扩容，也不得静默丢弃后继续伪装正常识别。当前 take 应停止并产生明确 `AudioBackpressure` 错误；若已有可发布 raw 文本，走既定 fallback。
- 停止采音后先 flush 已接受音频，再结束 analyzer 输入。
- 不保存原始音频；诊断默认只记录时长、样本数、队列高水位和错误码。

### 8.5 AppleSpeechProvider

协议只暴露语言无关的文本事件：

```swift
enum SpeechEvent: Sendable {
    case prepared
    case partial(PartialTranscript)
    case stable(StableTranscript)
    case final(FinalTranscript)
    case failed(VoiceProviderError)
}
```

- 每个事件附带 session/take 和宿主样本时间；Provider 不决定上屏。
- `SpeechTranscriber` 使用调用者选择的 `Locale`，不得硬编码中文。
- 通过 `SpeechTranscriber.supportedLocales` / `installedLocales` 和 `AssetInventory` 确定能力。
- `SpeechTranscriber.preset(for:)` 配置渐进转写；未下载的资产必须进入显式准备流程。
- SpeechAnalyzer 的 volatile/final result 只定义 ASR 结果归属。Swift 适配层根据结果 id、文本 revision 和 revision 已证明稳定的前缀计算：
  - `stable`：不可被当前 ASR 后续结果改写的文本前缀；
  - `preview`：仍可变化的完整假设；
  - `final`：本次 utterance/take 的权威终稿。
- 不用固定字符串出现次数伪造稳定；若 Provider 无法证明稳定，就只发送 preview，最终由 final 收敛。
- 文本稳定与说话结束分离。没有 final 不得仅因 preview 暂停就自动提交。
- `stop` 先 drain；`cancel` 可立即丢弃。
- 单个 `SpeechTranscriber.Result.isFinal` 只视为一个识别 segment 的结果，不等同于整个 take 结束。Provider 必须按音频顺序聚合多个 final segment，并持续形成 take 级 committed/preview。
- 只有停止输入、`finalizeAndFinishThroughEndOfInput` 完成且结果序列 drain 后，Provider 才发出 take 级 `.final`；不能遇到第一个 final segment 就提前提交。
- Apple 具体结果版本的发布差异必须用小规模 spike/单元测试确认，不能仅凭文档假设“final 永不变”。

### 8.6 语言与离线模型

- 语音拥有独立 `VoiceSettings.selectedLocaleIdentifier`，默认取 `Locale.current.identifier`，用户可改为 Provider 支持的任意 Locale。
- 通过 `supportedLocale(equivalentTo:)` 规范化并持久化 canonical BCP-47 identifier；UI 同时区分已安装和需下载的 supported Locales。
- 若系统默认 Locale 不受支持，显示语言选择并要求用户明确选择，不静默退回英语或中文。
- 语言切换只在 Idle 或新 take 准备阶段生效；进行中的 take 不隐式切换。
- 首版不承诺自动语言检测；UI 必须清楚显示当前识别语言。
- 模型未安装时显示明确状态和下载动作；只有用户确认后才下载。
- 下载、安装和准备回调带会话/操作身份；取消或切换 Locale 后旧回调不得启动识别。
- 模型未就绪、下载失败或离线资产被移除时，不自动使用云端 ASR。
- 记录首段音频到首个 partial 的冷/热启动耗时；不得把模型准备完成等同于“零首字延迟”。

权限与输入设备：

- 当前 Lingxi 进程负责请求权限；Voice Host 通过 `VoiceEnvironment` 查询和请求，不直接依赖 InputController。
- 必须提供麦克风用途说明；Speech recognition 授权和用途说明按实际 Apple Speech API 在 macOS 26 的要求接入，不能假设离线识别必然绕过系统授权。
- notDetermined 显示系统授权流程；denied/restricted/revoked 进入可重试 Failed，并提供打开系统设置的行动，不进入采音。
- 首版使用系统默认输入设备，不新增设备选择器。设备断开、路由变化或音频中断时停止当前 take；有 raw 文本则按 fallback 规则处理，否则明确失败。

## 9. Rust 与 FFI 设计

### 9.1 移除语音自动续写

语音 preview 不应触发 `Intent::TextEntry { source: Source::Voice }` 的 Track B continuation。首版将：

- 删除 Voice Track B 调度、专用 pending slot 与对应冗余状态；
- VoiceInput 不经过 `Intent::TextEntry` 或 `route.rs` 的通用文本路由；删除已无调用方的 `Source::Voice → TrackB` 路由和 voice debounce 配置；
- 保留键盘 Track B，不改变键盘行为；
- 保留 Voice Track C 作为显式终稿精炼通道；
- 更新 voice tests、stats 和 constants 注释；
- 核对 `Scheduler::cancel_all()`、新会话、Final、Cancel、Fail、Dispose 的取消覆盖。

这同时解决当前 preview 产生无意义 ProviderRequest 的问题，以及独立 Voice Track B slot 的取消遗漏。不是把键盘 AI 规则搬到语音。

### 9.2 Voice C ABI

复用现有 AI FFI 的序列化、panic 边界、borrowed buffer 和 frame 上限模式，但新增独立 voice-only opaque handle 与薄入口：

- `lx_voice_create()` / `lx_voice_destroy(handle)`；
- `lx_voice_process(handle, request) -> response`；
- `lx_voice_deliver(handle, request) -> response`。

`LxVoiceHost` 只拥有 `AiRuntime`，不构造键盘 Engine。传输采用带版本、flags、payload pointer/length 的有界 C envelope，payload 为 UTF-8 JSON；响应内存由 Rust 借用保存，Swift 必须立即 deep-copy，下一次调用前失效。

- process 输入包含 `VoiceInput`，输出包含 `VoiceFrame`；
- deliver 输入包含 Provider request identity、result 和宿主时间，输出为 VoiceFrame/投递结果；
- 增加 voice process/deliver API 版本号；
- schema 不符返回结构化 `invalid_request`，不得 panic；
- 使用明确的 voice payload/frame 上限，拒绝超大 JSON，不返回半截 batch。

Swift 编解码放在 Voice Host 的 `VoiceHostBridge`，C 调用只存在于 `RustVoiceBridgeFFI`，不放进 Audio/ASR worker。Rust runtime 只在 Voice Host 的 `@MainActor` 边界调用，不与键盘 handle/queue 共享。

### 9.3 显式终稿精炼

新增 Voice payload（名称可在计划阶段按现有风格确定）：

```text
Refine { text, locale }
```

约束：

- 只允许当前有效、已正常 Final 且尚未由宿主发布终稿的 session 使用；
- 直接复用 `request_voice_refinement` 返回的既有 Track C operation 和 Track C delivery，不构造 `Intent::TextEntry`，不经过 `route.rs`，不新建第二套 refinement 状态；
- 该 Track C slot 拥有取消和超时；Final/Cancel/Fail/新 take 按现有 identity 规则使其失效；
- ProviderRequest 带 request id、generation、session id 和 BCP-47 Locale；
- 精炼必须保持原语言，不翻译、不续写、不增加原文没有的信息；
- 键盘 `ai_master_enabled` 不隐式控制语音。语音有独立 `voice_refinement_enabled`；
- 首版只连接已有的本地 AI Provider，不因为语音文本而新增云端发送路径；
- 本地 AI 不可用、关闭、失败、超时或身份不匹配时，发布原始 Final；
- 精炼在 Final 后自动开始；raw Final 最多等待既有 Track C timeout。成功则发布 refined，任何失败/超时则立即发布 raw Final。
- refined 与 raw final 只能有一个被输出，迟到的另一个必须丢弃。
- 停止 drain 超过既有 2000ms finalizing 上限仍无 Final 时，fallback 文本优先取最新完整 raw Hypothesis（其必须包含 committed 前缀）；没有 Hypothesis 时取 committed；两者皆空则无文本输出。Fallback 之后到达的 Final 必须丢弃。

Rust Final 的通用规范化继续保持语言无关：统一换行、去控制字符、trim；不做中文分词、拼音纠错或键盘学习。

### 9.4 Effects 与 Timer

Voice Host 是 effects 唯一执行者：

- `ProviderRequest`：异步执行，返回时带完整身份；
- `Timeout`：使用宿主 monotonic uptime 调度 TimerFired；
- `Publish` / VoiceOutcome：通过发布门禁后更新 UI 或终稿输出；
- 新 preview、新 Final、Cancel、Fail 和新 session 必须取消或使旧 timer/request 失效。

Provider 执行不得阻塞音频线程或 MainActor；只有结果交付和 Rust 调用回到 MainActor。

## 10. 终稿发布与输出端口

### 10.1 单次发布门禁

Voice Host 在 Rust 状态之外只保留最小的宿主发布状态：

```text
unpublished → publishing → accepted
                    └────→ failed
```

- raw final 和 refined final 共用同一门禁。
- 进入 publishing 前再次验证 session/take、operation、开始时的目标 token 与 secure-input 状态。
- 用户 Cancel、目标失效或新 take 开始时，旧发布不得继续。
- `accepted` 只表示文本已交付输出 API，不声称已证明目标应用可见。IMK `insertText` 返回 Void，因此调用完成只能记为 accepted，不能记为 readback-verified。
- 适配器在调用前可返回明确 failure；一旦调用无返回值的输出 API，结果视为 accepted/不可确认，不自动重试，避免重复插入。
- 发布完成后使后续 final/refinement 结果失效。

### 10.2 输出端口

```swift
@MainActor protocol VoiceTextOutput {
    func publish(
        _ text: String,
        context: VoiceOutputContext
    ) async -> VoiceOutputResult
}
```

- 当前 `IMKVoiceTextOutput` 是独立适配器，可直接使用当前 IMK client 的文本插入能力，但不得调用 L1 commit、候选选择、中文学习或 L3 管线。
- `VoiceEnvironment` 在 start 时捕获不可变 `VoiceTargetToken`；IMK 适配器用它识别当前 client/session。目标失效或变化即取消，不把 take 重新绑定到新目标，即使焦点稍后返回也不恢复原 take。
- Voice Host 不 import InputControllerKit；协议位于 Voice Host，IMK 实现位于应用适配层。
- 首版输出失败时显示错误并保留文本供用户复制，不静默替换剪贴板。
- 未来独立 App 可实现 Accessibility/Pasteboard 输出，而不修改 Provider、Voice Host、FFI 或 Rust。
- 语音文本不进入键盘 n-gram、用户词典、L2 反馈或 L3 自产句记录。

## 11. UI 与当前 Lingxi 集成

独立语音面板至少显示：

- 当前语言；
- Preparing / Listening / Stopping / Refining / Failed 状态；
- 当前 preview 与已稳定文本；
- 停止和取消操作；
- 权限、离线模型和背压等可行动错误。

当前 Lingxi 只在菜单增加语音入口，并负责创建 Voice Host 与 IMK 输出适配器。菜单入口是应用壳，不是 Voice Host 的依赖。

- secure input 或密码场景禁止开始；进行中进入 secure input 时立即取消且不发布。
- 当前目标应用失效时不得向另一个应用误发布。
- 键盘候选窗、组合状态和语音面板互不拥有对方状态。
- 语音功能不要求用户切换到某个键盘输入模式。

## 12. 设置、隐私与诊断

语音设置独立保存，建议 `voice-config.json`：

- selected Locale；
- refinement enabled；
- 必要的 UI 偏好。

不复制键盘配置，不新增凭据存储，不引入 Keychain。

隐私要求：

- 默认不记录音频和完整转写；
- 不记录密码/secure input 内容；
- 日志以 session/take、错误码、耗时和队列指标为主；
- 文本诊断仅在用户明确开启的调试模式中有界保留；
- 离线 ASR 未就绪时明确失败，不静默联网。

性能诊断至少分别记录 P50/P95/P99：

- start → first partial；
- stop → final；
- final → 原始文本输出；
- refinement 等待时间；
- 音频队列高水位与溢出次数；
- 键盘按键处理回归指标。

## 13. 测试与验收

### 13.1 Rust

- 保留并更新现有 voice 状态机、8192 字节边界、单调前缀、final 修订、tombstone 和 timeout 测试。
- 证明语音 preview 不再调度 Track B，键盘 Track B 不变。
- 覆盖 Refine 的合法/非法状态、raw fallback、重复/迟到 delivery、request identity。
- 覆盖独立 LxVoiceHost 不构造/共享键盘 Engine、Voice C ABI JSON round-trip、损坏输入、frame 上限、borrowed buffer 生命周期和 panic 边界。
- 删除对应 dead code 后无新的 dead-code allow。

### 13.2 Swift 单元与集成测试

使用 fake clock、fake SpeechProvider、fake output 和真实 Rust bridge：

- Idle → Preparing → Capturing → Stopping → Completed；
- stop/cancel 幂等，快速开始/停止/取消重录；
- 旧 session/take 的 partial/final/model/refinement/timer 回调全部隔离；
- preview 与 stable 的归属、乱序和 revision；多个 segment-level final 聚合为一个 take-level Final；
- stop drain、final 迟到、final 缺失时按 Hypothesis → committed 顺序 raw fallback；
- refinement 成功、失败、超时、关闭和语言保持；
- 队列达到 buffer 数/样本数上限时显式失败且无内存无限增长；
- secure input、start 后目标切换/切回、权限 denied/restricted/revoked、模型/音频/路由错误；
- raw/refined 只输出一次；IMK Void 输出只记 accepted，不明确失败时自动重试；
- 语音全程不调用 L1、键盘学习和候选状态。

### 13.3 真实音频与真机

- 固定音频至少覆盖一种中文 Locale、一种英文 Locale；再选一种非中英 Locale 验证无中文假设。每种语言使用 canonical supported Locale，而非仅测试显示名称。
- 覆盖静音、短句、长句、停顿、尾音、快速重录、长时间输入。
- 验证离线模型已安装/未安装、下载取消、断网识别。
- 在支持的 macOS 版本验证 SpeechAnalyzer volatile/final 的实际语义。
- 测试麦克风/语音识别权限拒绝与撤销。
- 安装后在多个目标应用验证终稿只插入一次且焦点正确。
- 同时运行键盘回归，证明语音故障不影响 L1。

### 13.4 性能门槛

沿用已有目标作为待实测验收项，而非预先声称达标：

- 首个 partial P95 ≤ 300ms（冷启动另列，不与热启动混合）；
- final → 未精炼原始文本输出 P95 ≤ 200ms；
- 键盘事件处理 P95 ≤ 5ms；
- 所有音频队列有界，压力测试无持续增长；
- 任何 AI refinement 超时必须自动 raw fallback。

## 14. 清理清单

实施完成后必须逐项核对并删除或更新：

- Voice Track B 自动 continuation、专用 slot 与无效测试；
- `runtime/deliver.rs` 未使用 helper；
- `voice/types.rs` 未使用 FailureCode 构造器；
- `constants.rs` 中过时 Voice Track B 注释；
- 被新 voice ABI 取代的重复编解码或临时 adapter；
- 任何一次性 spike、临时语音 UI、重复 session 状态机；
- 无调用方的 Provider/Output 扩展点；只保留有真实第二实现或明确测试替身价值的端口。

不得为了“清理”删除已有且仍有键盘调用方的通用 Track B、Delivery 或 FFI 基础设施。

## 15. 实施顺序

1. 先用小 spike 验证 Apple Speech volatile/final 与资产行为，结论写入测试，不把 spike 当产品代码。
2. 移除 Voice Track B 自动续写并补 Rust 测试。
3. 增加 Voice C ABI 与 Swift 编解码，复用现有 runtime/delivery。
4. 实现独立 Voice Host 状态机、fake Provider 测试和发布门禁。
5. 实现有界采音、转换和 AppleSpeechProvider。
6. 实现离线模型准备、语言选择和独立面板。
7. 连接当前 Lingxi 应用壳与 IMKVoiceTextOutput。
8. 连接可选本地 Track C 精炼及 raw fallback。
9. 清理死代码、执行固定音频/真机/性能/键盘回归。
10. 独立 review 后修复、验证并提交；不以 subagent 的完成声明替代主 agent 验收。

详细 TDD 步骤在用户批准本设计后由 writing-plans 生成。

## 16. 设计决策记录

以下是主 agent 为收敛范围作出的明确调用，用户批准本文即同时确认：

- 首版仍集成 Lingxi，不交付独立 App，但模块和输出端口必须可抽离。
- 首版只实现 Apple Speech Provider；Whisper 仅保留协议可能性。
- Voice Host 使用独立 voice-only Rust handle 和独立 Swift bridge，不共享键盘 handle/queue，也不依赖现有 IME bridge 模块。
- 首版不自动检测/切换语言，由用户选择 Provider 支持的 Locale；系统 Locale 不支持时要求明确选择。
- 首版使用系统默认麦克风；权限拒绝和输入路由变化均显式处理。
- 预览只在语音面板显示，终稿一次输出，不做目标应用 live typing。
- 移除语音自动 Track B continuation；保留可选的显式 Track C 终稿精炼。
- 精炼在 Final 后自动开始，复用键盘输入的统一 AI 路由：本地 Provider 或用户已配置且通过安全门禁的第三方云端 Provider；语音设置只控制是否精炼，不复制 endpoint/model/key。云端只接收完整 transcript 的文本精炼请求，不承担 ASR；Provider 不可用、超时或失败时 raw fallback。
- 当前 IMK 输出只承诺 accepted，不承诺 readback 可见；无返回值输出后不自动重试。
- 目标在 start 时绑定，目标变化即取消，不重新绑定。
- 音频溢出显式失败/降级，不静默丢弃。
- 当前使用 IMK 输出适配器，但 Voice Host 不依赖 IMK 或键盘提交管线。

## 17. Task 10 实现与验证状态

Task 10 已补齐确定性离线 replay、固定 WAV 夹具、可选 Apple live smoke、性能/资源观测和 bundle 语音元数据门禁。默认 replay 使用真实 Swift 音频转换、AppleSpeechProvider transcript assembly、VoiceHost、overlay state 和 RustVoiceBridgeFFI，覆盖 `zh-CN`、`en-US`、`fr-FR` 的 start → preview/stable → final → accepted、cancel 无输出、stop drain 和 old-take 隔离。夹具为合成音调，只验证音频传输与格式，不验证 Apple ASR 准确率。

`VoicePerformanceTests` 输出每项观测的样本数、P50/P95/P99、机型、macOS 版本和测试环境；20 次资源释放检查只记录 weak reference release observation，未把 process RSS 高水位当作泄漏证明，也未声称未实测的性能门槛达标。Apple live smoke 只有在 `LINGXI_VOICE_LIVE_TEST=1` 时运行，权限或模型不可用时明确跳过且不请求权限、不下载。

Task 10 在 `voice-refine` 分支完成了应用接线：生产快捷键监控、IMK 光标锚点、胶囊音频电平和旧 take 隔离已接通，提交为 `b10d5ed` 与 `cef7fec`。语音精炼路由随后由 `ee612da` 接入统一本地/第三方云端 AI composition；真实麦克风、Apple Speech live 识别、真实 CGEvent tap 和真实云端请求仍不在默认验收中。

构建验证现在检查源码 `Info.plist` 的麦克风/语音使用说明、`apple/macos/LingxiHost.entitlements` 的两个 voice entitlements，并在要求签名时检查 codesign 嵌入的 entitlement 内容。entitlement 文件位于 package 根目录，作为唯一构建来源；构建和测试不会安装应用或修改用户配置。

真实 Rust bridge refinement acknowledgement 现在区分 runtime generation 与 host take identity：携带 pending provider request 的 refinement frame 保持非 terminal，Swift executor 以 request ID 和当前 take ID 校验请求，delivery 完成后才发布 refined 文本一次。raw fallback 语义保持不变。

## 18. 留给实施计划的细节

以下不改变本设计范围，可由实施者按现有代码风格确定：

- Swift 类型和函数的最终命名；
- 既有 C ABI 头文件内的具体声明布局；
- SpeechAnalyzer 所需 PCM 格式的具体转换参数；
- 面板的具体视觉布局与菜单文案；
- 测试 fixture 的文件组织；
- 在不降低上限语义前提下的 ring buffer 具体实现。
