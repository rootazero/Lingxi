# Lingxi AI 设计规格：语音文本编排与表达

- 状态：设计稿，待用户审阅（2026-10-04）
- 日期：2026-10-04
- 范围：`lingxi-core` 公开 Rust 纯状态机
- 修订：2026-10-04 修订（语音 Rust 内核）：按已确认的聊天设计第 1–4 节重排全文；新增 §2–§6、§12、§14、§17，重写语音事件、Generation、Track 路由、降级、隐私、错误、Provider、测试与实施顺序各节；依据 `docs/decisions/2026-10-04-voice-rust-kernel.md`。标「2026-10-04 修订 / 新增」的节为本轮内容

## 1. 目标与边界

`lingxi-ai` 接收键盘、语音文本和剪贴板 Intent，负责 Generation、Scheduler、隐私策略、Provider request/result、Continuation、Edit Transaction，以及语音识别结果的会话编排。它不采集音频、不实现 VAD/ASR、不联网、不持有 Apple 类型、不启动线程或 timer；所有时间由宿主通过 `now_ms` 注入。

`lingxi-engine` 仍是 L1 确定性引擎，不认识语音、Provider 或 AI，不在按键同步路径调用本 crate。AI 失败、断网或关闭时，L1 仍须完整工作。

## 2. 本轮范围：语音 Rust 内核（2026-10-04 修订）

本轮只做**公开 Rust 语音文本编排内核**：宿主完成采音与识别后，把识别文本与生命周期事件交给 `lingxi-ai`，由它维护会话状态、Generation、取消与过期隔离、文本规范化、错误分类、容量上限和统计，并按值返回 `VoiceFrame`。

本轮包含：

- 单入口 `AiRuntime::apply_voice(VoiceInput) -> VoiceFrame`；
- 单活动会话状态机（§4）；
- `Hypothesis` / `Committed` / `Final` 文本语义（§5）；
- 结构化结果 `Applied` / `Dropped` / `Rejected`、`VoiceFailure`、`FinalText.origin`（§6、§13）；
- Finalizing 超时降级、Track C 回退原始 final（§10）；
- 隐私切换产生结构化帧（§11）；
- 文本、请求、会话、effects 有界（§12）；
- 不含用户文本的 `VoiceStats` 与 `SessionSummary`（§14）；
- 删除 Rust 侧 `SpeechProvider`（§16）；
- 清理现有实现中与上述契约冲突的旧代码（§17）。

本轮明确不做：

- PCM、音频帧、VAD、重采样、编解码、ASR 模型；
- Swift / macOS / iOS 宿主、采音、权限、文本注入；
- `lingxi-ffi` 的 C ABI 冻结与 Swift 调用；
- Engine 外部文本提交 API，以及任何「把语音文本伪装成 `KeyEvent`」的 Engine 旁路；
- 语音结果接入 `lingxi-learning`；
- 语音回放 CLI；
- `tokio`、`rayon`、音频 / ASR / 网络框架或任何新增第三方依赖（`lingxi-ai` 正常依赖仍只有 `thiserror`）。

## 3. 模块边界与依赖（2026-10-04 修订）

语音核心放在现有 `crates/lingxi-ai`，不新建 crate。内部布局：

```text
lingxi-ai/src/
├── voice/
│   ├── mod.rs          语音模块边界与受控导出
│   ├── types.rs        VoiceInput、VoicePayload、VoiceState、VoiceFailure、VoiceStage、DropReason、VoiceRejection
│   ├── session.rs      单会话状态机（取代现有 src/session.rs）
│   ├── transcript.rs   committed / hypothesis / final 合并与前缀校验
│   ├── normalize.rs    纯文本规范化
│   └── frame.rs        VoiceFrame、VoiceEffect、FinalText、FinalOrigin、VoiceStats、SessionSummary
├── constants.rs        文本、请求、会话、effects 容量上限与默认超时（语音与 Scheduler 共用）
├── scheduler.rs        既有 Track B/C、防抖、AiRuntime
├── privacy.rs          既有隐私策略
├── transaction.rs      既有 Edit Transaction
├── continuation.rs     既有 Continuation
├── provider.rs         LanguageModelProvider 与 MockProvider
└── lib.rs              受控的根路径导出
```

依赖方向：

```text
lingxi-ai  ─X→ lingxi-engine        lingxi-ai 不依赖 Engine
lingxi-engine ─X→ lingxi-ai         Engine 不认识 AI
lingxi-ffi / host façade → lingxi-ai + lingxi-engine + lingxi-learning   （后续子项目）
```

`lingxi-ai` 是编排层，不持有输入引擎生命周期；同时拥有 `AiRuntime + Engine + Learner` 的位置是后续的 `lingxi-ffi` 或宿主组合层。本轮「连线」的含义是冻结 `FinalText` 领域契约，而不是在 `lingxi-ai` 内改造 Engine。

## 4. 语音会话状态机（2026-10-04 修订）

### 4.1 输入契约

```text
VoiceInput {
    session_id: SessionId,
    sequence:   Sequence,
    now_ms:     u64,          // 宿主注入的单调时间
    payload:    VoicePayload,
}

VoicePayload:
    Start
    Ready
    AudioProgress { frames: u32, dropped_frames: u32 }   // 仅元数据，不含 PCM
    Hypothesis(String)        // 从会话开始的完整当前假设
    Committed(String)         // 单调增长的稳定前缀
    Finish
    Final(String)             // 权威识别文本
    Cancel
    Fail(VoiceFailure)
    TimerFired { generation: Generation }
    Dispose
```

需要文本的阶段由 payload 类型保证文本存在；`VoiceEventMissingText` / `VoiceEventMissingCode` 一类运行时校验随之删除。

### 4.2 状态

```text
Idle → Preparing → Capturing → Finalizing → Completed
                                          ↘ Cancelled
                                          ↘ Failed
```

- `Idle`：无活动会话，也无墓碑。
- `Preparing`：宿主已 `Start`，正在准备权限、采音或 ASR。
- `Capturing`：已 `Ready`，或已收到识别文本 / 音频进度。
- `Finalizing`：宿主已 `Finish`，等待 `Final`。
- `Completed` / `Cancelled` / `Failed`：终态。终态会话只保留一个墓碑（session_id、终态、`SessionSummary`），用于识别迟到事件；文本副本在终态帧产出后释放，Track C 回退所需的原始 final 由 request 记录持有（§10.2）。

活动状态指 `Preparing`、`Capturing`、`Finalizing`。

### 4.3 会话身份

- 同一时刻最多一个活动会话。
- `session_id` 由宿主分配，必须严格递增；Rust 记录已见过的最大 `session_id`。
- 活动会话期间收到另一个 `session_id` 的 `Start`：`Rejected(SessionBusy)`，不自动取消、不隐式替换旧会话。宿主须先 `Cancel(A)` 再 `Start(B)`。
- 终态或 `Idle` 时，`session_id` 大于已见最大值的 `Start` 开启新会话，并替换墓碑。
- `session_id` 不大于已见最大值的 `Start`：等于墓碑时 `Dropped(AfterTerminal)`，其他为 `Dropped(StaleSession)`。
- 非 `Start` 事件：属于活动会话则按 §4.4 处理；等于墓碑则 `Dropped(AfterTerminal)`；小于已见最大值的其他 id 则 `Dropped(StaleSession)`；大于已见最大值（未 `Start` 的会话）则 `Rejected(InvalidState)`。

### 4.4 转移表

| 事件 \ 状态 | Preparing | Capturing | Finalizing |
|---|---|---|---|
| `Ready` | → Capturing | `Rejected(InvalidState)` | `Rejected(InvalidState)` |
| `AudioProgress` | → Capturing，计入统计 | 计入统计 | 计入统计 |
| `Hypothesis` / `Committed` | → Capturing，按 §5 处理 | 按 §5 处理 | 按 §5 更新 preview，不发 Track B |
| `Finish` | → Finalizing，发 `WakeAt` | → Finalizing，发 `WakeAt` | `Rejected(InvalidState)` |
| `Final` | → Completed | → Completed | → Completed |
| `Cancel` | → Cancelled | → Cancelled | → Cancelled |
| `Fail` | → Failed | → Failed | → Failed |
| `TimerFired` | `Dropped(TimerEarlyOrStale)` | 驱动 Track B 防抖（§9） | 驱动超时降级（§10.1） |
| `Dispose` | `Rejected(InvalidState)` | `Rejected(InvalidState)` | `Rejected(InvalidState)` |

- 活动会话期间对同一会话再发 `Start`：sequence 重复时 `Dropped(DuplicateSequence)`，否则 `Rejected(InvalidState)`。
- 终态墓碑上的 `Cancel` 幂等：`Dropped(AfterTerminal)`，零副作用。
- `Dispose` 只作用于终态墓碑：释放墓碑并回到 `Idle`；活动会话必须先 `Cancel`，不隐式取消。墓碑释放后，该会话的迟到事件按 §4.3 为 `Dropped(StaleSession)`。
- `Rejected` 与 `Dropped` 的事件除计入统计外，不改变状态、generation、preview、committed、请求与最后应用 sequence。

### 4.5 sequence

- 每个会话独立；`Start` 的 sequence 成为该会话的「最后应用 sequence」。
- 后续事件 sequence 必须严格大于最后应用 sequence；重复或倒退为 `Dropped(DuplicateSequence)`，零副作用。
- 只有 `Applied` 的事件推进最后应用 sequence；被 `Rejected` 或 `Dropped` 的事件不推进，宿主可用新的 sequence 重发修正后的事件。

处理顺序固定：会话身份（§4.3）→ sequence → 容量（§12）→ 状态转移（§4.4）→ 文本语义（§5）→ 路由与调度（§9、§11）。

## 5. Hypothesis / Committed / Final 语义（2026-10-04 修订）

### 5.1 Committed

- 新 `Committed` 必须以旧 committed 为前缀（相等视为无变化，`Applied` 且不推进 generation）。
- 回退或分叉：`Rejected(CommittedRegression)`；committed、preview、generation、请求、会话状态均不变。

### 5.2 Hypothesis

- 每条 `Hypothesis` 是**从本次会话开始的完整当前假设**，不是 committed 之后的尾部。
- 必须以当前 committed 为前缀；否则 `Dropped(HypothesisDiverged)`，不自动回退已确认文本，不改变 preview。
- 合法假设直接成为 preview。

### 5.3 Preview

- preview = 最近一次合法 `Hypothesis`；若无，或 committed 增长后该假设不再以新 committed 为前缀，则 preview = committed。
- preview 只用于预览与 Track B：不学习、不提交、不创建不可逆事务。
- preview 实际变化时推进 generation；未变化不推进。

### 5.4 Final

- `Final` 是本次识别的权威结果，可以修订 committed（ASR 结束时允许改写早先的稳定前缀），不做前缀校验。
- 每个会话最多接受一次；接受后进入 `Completed`，之后同一会话的事件均为 `Dropped(AfterTerminal)`。
- 经 §5.5 规范化后产出 `FinalText { text, origin: Recognized }`。
- 规范化后为空：进入 `Failed`，`VoiceFailure { stage: Recognition, code: "empty_final", recoverable: true }`；无输出不得等同成功。
- 本层不执行 LM 纠错或语义改写，不触发学习。

### 5.5 规范化

纯函数、确定性、只做以下处理：

1. 去除首尾 Unicode 空白；
2. `\r\n` 与 `\r` 统一为 `\n`；
3. 删除除 `\n`、`\t` 以外的控制字符。

不做标点替换、全半角转换、简繁转换、数字格式化或任何基于 LM 的纠错。前缀校验（§5.1、§5.2）作用于宿主传入的原文；规范化只作用于 `FinalText`。

## 6. VoiceFrame（2026-10-04 修订）

```text
VoiceFrame {
    session_id: Option<SessionId>,     // 活动会话或墓碑；Idle 时为 None
    generation: Generation,
    state:      VoiceState,
    preview:    Option<String>,        // 仅在本帧 preview 变化时携带
    final_text: Option<FinalText>,     // 仅在产出 final 的那一帧携带
    effects:    Vec<VoiceEffect>,      // 不超过 MAX_VOICE_EFFECTS
    outcome:    VoiceOutcome,
    summary:    Option<SessionSummary>,// 仅在进入终态的那一帧携带
}

VoiceOutcome:  Applied | Dropped(DropReason) | Rejected(VoiceRejection)

VoiceEffect:
    WakeAt { generation, deadline_ms }
    ProviderRequest(ProviderRequest)
    CancelRequest { request_id, generation }

FinalText   { text: String, origin: FinalOrigin }
FinalOrigin: Recognized | PreviewFallback | Refined | RefineFallback
```

- 帧按值返回；`session_id`、`state` 描述处理后的运行时语音状态，`outcome` 描述本次输入的处理结果。
- 每帧最多一次必要的 preview 文本分配；preview 未变化时为 `None`，宿主保持当前显示。
- 进入 `Cancelled` / `Failed` 的帧意味着宿主应清除语音预览；这些帧永不携带 `final_text`。
- `PreviewFallback` 与 `RefineFallback` 必须如实标注来源；后续组合层默认不把 `PreviewFallback` 视为用户确认文本，也不学习它。

## 7. Generation（2026-10-04 修订）

Generation 由 `AiRuntime` 统一持有、单调递增。语音路径固定的推进点：`Start`、preview 实际变化、`Final` 被接受、`Cancel`、`Fail`、超时降级、隐私收紧导致的取消。`Ready`、`AudioProgress`、`Finish`、所有 `Dropped` / `Rejected` 事件不推进。

所有异步 request/result、Continuation、Edit Transaction 和返回的帧带 generation。Provider 结果只有同时满足以下条件才可产生副作用，否则 stale、零副作用：

- `request_id` 在 request 记录中且处于活动状态；
- `generation` 与记录一致；
- 所属 `session_id`（语音来源时）与当前活动会话或其墓碑一致；
- `track` 与记录一致。

不能只依赖 generation：旧会话与新会话的结果可能在时间上交错。

不变量：旧结果不能更新 UI、宿主文档、学习数据或创建新 request；取消后的结果不能产生永久副作用。

## 8. Intent 与输入源

统一输入源：`Keyboard`、`Voice`、`Clipboard`。键盘与剪贴板 Intent 继续走 `AiRuntime::dispatch_at`；语音识别事件只走 `apply_voice`（§4）。语音 final 之后的显式改写 / 精炼以 `Intent::Rewrite { source: Voice, .. }` 经 `dispatch_at` 进入 Track C（§10.2）。

## 9. Scheduler 与 Track 路由

Scheduler 是唯一 AI 调度点，职责为合并 partial、debounce、取消/失效、优先级、Track 路由、隐私判断和生成 Provider request。它是事件驱动的纯状态机：不等待、不读系统时钟、不创建 timer。

需要延迟时输出 `WakeAt { generation, deadline_ms }`；Swift 持有 timer，之后发送 `TimerFired { generation }`（语音路径随 `VoiceInput.now_ms`）。Scheduler 重新验证 generation 和 deadline，早到、重复或过期的 timer 为 `Dropped(TimerEarlyOrStale)`，不产生 request。

初始预算：语音轻量处理 50–100ms，committed 合并 100–150ms，普通 Track B 50–150ms，显式 Track C 200–500ms 的防抖/排队预算。真实设备测量后可调整，但不得破坏 Track A 隔离。

### Track A

`KeyEvent → lingxi-engine → Frame`。不进入 Scheduler，不调用 Provider，不等待 AI。语音处理不得锁住或延迟 Track A。

### Track B

本地、异步、可替换。语音会话在 `Capturing` 中 preview 变化时，经防抖发出 Track B 请求；同一时刻最多一个 Track B pending request，新请求先对旧请求发 `CancelRequest`。`Finish` 时取消未完成的 Track B 请求，`Finalizing` 中不再发 Track B。

Track B 成功结果沿用 Continuation 语义：独立对象，不进入普通候选列表，不改写识别 preview，不进入 final；空格永不接受 Continuation。Track B 失败保留当前 preview，不使会话失败，计入 `provider_failures`，Rust 不自动重试。

### Track C

仅由用户显式意图触发：改写、纠错、翻译、回复、语音精炼和 Agent 操作。普通键盘输入和语音 partial 不能隐式触发 Track C。同一时刻最多一个 Track C pending request，采用「最新请求替换旧请求」：新请求先对旧请求发 `CancelRequest`。不宣称支持 Track C 并发。

## 10. 超时与降级（2026-10-04 修订）

### 10.1 Finalizing 超时

`Finish` 进入 `Finalizing` 时记录绝对截止时间 `now_ms + VOICE_FINAL_TIMEOUT_MS`，并发出 `WakeAt`。`Finalizing` 中 preview 变化推进 generation 时，重新发出 `WakeAt { 新 generation, 原截止时间 }`，截止时间不顺延。

| 到期时情况 | 结果 |
|---|---|
| 有 preview | → Completed，`FinalText { 规范化 preview, PreviewFallback }`，计入 `finals_preview_fallback` |
| preview 规范化后为空或无 preview | → Failed，`VoiceFailure { Recognition, "final_timeout", recoverable: true }` |
| 已收到 `Final` | 旧 timer 为 `Dropped(TimerEarlyOrStale)` 或 `Dropped(AfterTerminal)`，无副作用 |
| 已取消 | 无 final |

`VOICE_FINAL_TIMEOUT_MS` 初始值 2000，定义在 `constants.rs`；真机测量后调整须同步修订本节。

### 10.2 Track C 精炼回退

- 发出语音来源（`Intent::Rewrite { source: Voice, .. }`）的 Track C 请求时，request 记录在脱敏之前保存 Intent 携带的原始规范化 final；请求完成、取消或失败后立即释放。
- 成功：产出 `FinalText { 输出, Refined }`。
- 失败（含宿主经 `ProviderResult.status` 报告的 Provider 超时，计入 `provider_timeouts`）：产出 `FinalText { 原始 final, RefineFallback }`。**不得**使用脱敏后的 request input（否则可能把 `[REDACTED]` 当作最终文本）。
- 被更新的 Track C 请求替换、或因隐私收紧被取消：旧请求无输出，迟到结果 stale。
- Track C 结果不改变已完成语音会话的状态；它是独立的显式意图结果。

### 10.3 原则

原始 final 优先于精炼结果，L1 优先于所有增强能力。Provider、Refinement、网络或 AI 失败不得让 Engine 或宿主基本输入失效。

## 11. 隐私（2026-10-04 修订）

安全输入/密码框禁止云端请求；断网或 Full Access 不可用时保留 L1，并只使用明确可用的本地能力；显式云端操作必须先经过本地脱敏，网络传输由 Swift 完成。Rust 不保存完整云端响应或完整宿主文档。

- 所有会触发 Provider 的语音路径都经过 `PrivacyPolicy`；被拦截时计 `privacy_blocked`，不产生请求。
- 在安全输入中开始的会话允许本地 preview 与 final，不产生云端请求。
- `set_privacy_context(PrivacyContext) -> VoiceFrame`：隐私上下文变严格时，取消受影响的云端请求（`CancelRequest`），推进 generation；**会话进行中进入安全输入，直接取消整个语音会话**（→ Cancelled，取消其全部请求）。宿主需要继续听写时，须在安全状态解除后重新 `Start`。
- 上下文未变严格时返回 `Applied` 且无 effects 的帧。

## 12. 容量与背压（2026-10-04 修订）

上限集中在 `crates/lingxi-ai/src/constants.rs`：

| 资源 | 上限 |
|---|---:|
| 活动会话 | 1 |
| 单条语音文本（`Hypothesis` / `Committed` / `Final`，UTF-8 字节） | 8192 |
| `VoiceFailure.code` | 64 字节 |
| Track B pending request | 1 |
| Track C pending request | 1，最新替换 |
| 终态会话墓碑 | 1 |
| request 记录 | 只保留活动 request；完成、失败、取消立即回收 |
| 单帧 effects（`MAX_VOICE_EFFECTS`） | 4（一个 `WakeAt`、一个 `ProviderRequest`、两个 `CancelRequest`） |

- 文本超限：`Rejected(Backpressure { resource: VoiceText, limit: 8192 })`；不截断，状态不变。`Finalizing` 中 final 超限时，超时降级流程照常继续。
- `Start`、`Finish`、`Final`、`Cancel`、`Fail` 等生命周期事件不得被静默丢弃；只有可替换的 Track B / Track C pending request 允许被更新请求替换。
- Rust 不接收音频，因此没有音频队列；容量约束针对文本、请求和会话状态。

## 13. 错误模型（2026-10-04 修订）

```text
VoiceOutcome:
    Applied
    Dropped(DropReason)            // 可预期的竞态或过期，不是系统异常
    Rejected(VoiceRejection)       // 调用违反契约，状态不变

DropReason:
    DuplicateSequence | StaleSession | StaleGeneration | StaleResult
    | AfterTerminal | HypothesisDiverged | TimerEarlyOrStale

VoiceRejection:
    InvalidState | SessionBusy | CommittedRegression
    | Backpressure { resource: VoiceResource, limit: usize }
    | InvalidFailure                // 宿主上报的 VoiceFailure 不合法

VoiceFailure { stage: VoiceStage, code: FailureCode, recoverable: bool }   // 会话进入 Failed

VoiceStage:
    Session | Capture | Vad | ModelPreparation | Recognition
    | Backpressure | Provider | Refinement | Privacy | Host
```

- `FailureCode`：1–64 字节，字符集 `[a-z0-9_]`；Rust 定义的稳定码（如 `empty_final`、`final_timeout`）与宿主上报的码同一规则校验；不合法为 `Rejected(InvalidFailure)`，状态不变。
- `recoverable = true` 表示宿主可以不经用户操作开启新会话重试（超时、瞬时 Provider 失败）；`false` 表示需要用户操作或系统状态变化（权限拒绝、模型不可用）。宿主上报的失败由宿主给出该值。
- 错误、统计和诊断信息不得包含用户文本。
- `ProviderFailed { code: String }` 这类自由字符串承载全部语义的错误替换为结构化类型。
- 单个 Provider 失败可由宿主决定重试，Rust 不创建重试线程；任何「无输出」状态不能静默等同成功。

## 14. VoiceStats 与 SessionSummary（2026-10-04 新增）

`AiRuntime::voice_stats() -> VoiceStats`，固定大小、`Copy`、不含用户文本：

```text
VoiceStats:
    sessions_started  sessions_completed  sessions_cancelled  sessions_failed
    hypotheses_applied  hypotheses_diverged  duplicates_dropped  stale_dropped
    backpressure_rejections
    provider_requests  provider_cancels  provider_failures  provider_timeouts  privacy_blocked
    finals_recognized  finals_preview_fallback  finals_refined  refine_fallbacks
    audio_frames  audio_frames_dropped
    peak_active_requests
```

会话进入终态的帧携带：

```text
SessionSummary {
    first_preview_ms:   Option<u64>,   // Start → 首次 preview
    finish_to_final_ms: Option<u64>,   // Finish → 终态
    duration_ms:        u64,           // Start → 终态
    final_origin:       Option<FinalOrigin>,
}
```

所有时间由 `VoiceInput.now_ms` 计算，Rust 不读时钟。本轮不做直方图或长期 telemetry。计数器用饱和加法。

## 15. Edit Transaction

第一版只允许修改本输入法最近产生、且事务记录明确边界的文本段。事务验证：generation、目标 session、光标和目标范围均匹配；否则原子丢弃。禁止读取整篇宿主文档做 diff，禁止部分 Provider 输出直接写入永久文档，禁止旧事务覆盖新输入。

事务状态至少包括 `Pending`、`Applied`、`Cancelled`、`Rejected`、`Stale`；每个事务最多一次最终应用。普通语音 final 不经 Edit Transaction；它保留给显式的语音改写 / 纠错。

## 16. Provider 抽象（2026-10-04 修订）

业务层只依赖抽象请求和结果：

```text
ProviderRequest  { request_id, generation, track, intent, text, context, privacy }
ProviderResult   { request_id, generation, status, output, usage }
```

- `LanguageModelProvider` 只定义文本处理能力，不写死模型版本；`MockProvider` 用于纯 Rust 测试。
- **删除 Rust 侧 `SpeechProvider` trait 与 `ProviderKind::Speech`**：识别在宿主完成，结果经 `VoiceInput` 进入 Rust；Rust 侧不存在需要实现的语音 Provider 接缝。删除后不得残留公开接口。宿主侧的语音识别提供方抽象属于私有宿主 spec。
- Provider 默认为单线程宿主驱动对象，不引入 tokio。

## 17. 现有实现的清理清单（2026-10-04 新增）

实施时同步清理，不保留兼容层或死代码：

| 位置 | 处理 |
|---|---|
| `src/session.rs`、`SessionOutput`、`SessionState.sessions: HashMap` | 迁入 `voice/session.rs`；`HashMap` 改为单个活动会话 + 一个墓碑；`SessionOutput` 由 `VoiceFrame` 取代 |
| `types.rs` 的 `VoiceEvent`、`VoicePhase`（含 `Failed { code: String }`） | 由 `VoiceInput` / `VoicePayload` / `VoiceFailure` 取代 |
| `AiError::VoiceEventMissingText`、`AiError::VoiceEventMissingCode` | 删除（类型系统保证） |
| `AiError::ProviderFailed { code: String }` | 改为结构化失败类型 |
| `AiRuntime::dispatch_session_at`、`Scheduler::dispatch_session_at` | 删除，统一为 `apply_voice` |
| `SchedulerEffect::Preview`、`SchedulerEffect::FinalReady` 的语音用法 | 由 `VoiceFrame.preview` / `final_text` 取代；实施时确认键盘路径无引用的变体删除，仍被键盘路径使用的保留 |
| `AiRuntime.requests` | 完成、失败、取消立即移除记录 |
| `apply_provider_output` 中 Track C 失败回退 `request.input()` | 改为回退记录中的原始 final（§10.2） |
| `apply_provider_output` 中 Track B 失败返回 `Err` | 改为保留 preview、计入统计 |
| `DEFAULT_TRACK_C_MAX_IN_FLIGHT = 2` | 改为 1，与「最新替换」语义一致，迁入 `constants.rs` |
| `scheduler.rs` 中分散的默认常量 | 迁入 `constants.rs` |
| `set_privacy_context(&mut self, ..)` 无返回 | 改为返回 `VoiceFrame`（§11） |
| `provider.rs` 的 `SpeechProvider`、`types.rs` 的 `ProviderKind::Speech`、`lib.rs` 的相关导出与文档 | 删除（§16） |

## 18. 测试与门禁（2026-10-04 修订）

### 18.1 测试层次

- **L0 纯函数与类型**：完整 Hypothesis 与 committed 前缀校验；committed 单调；文本字节上限；`FailureCode` 校验；规范化规则；generation / sequence 边界。
- **L1 状态转移表**：§4.4 全部格子与 §4.3 身份规则，每格断言下一状态、generation 是否推进、`outcome`、effects、是否产出 final、session identity。
- **L2 runtime 集成**：第二个 `Start` 返回 `SessionBusy`；`Cancel` 后迟到 `Final` 与 Provider 结果无副作用；Track C 失败回退原始 final 而非 `[REDACTED]`；Finalizing 超时两种结果及 `origin`；截止时间不顺延；安全输入不产生云端请求；会话中进入安全输入取消整个会话；完成、失败、取消后 request 记录回收。
- **L3 属性测试**（现有 proptest）：随机 `VoiceInput`、timer、Provider 结果与隐私切换序列，验证不 panic、generation 单调、活动会话 ≤ 1、request 记录有界、每会话最多一个 final、cancel 后无 final、stale 零副作用、单帧 effects ≤ `MAX_VOICE_EFFECTS`、统计守恒（`sessions_started` = 完成 + 取消 + 失败 + 活动数）、10 万条事件回放后容器大小不增长。
- **L4 公开 API**：锁定根路径导出与 `VoiceInput` / `VoiceFrame` / `VoiceFailure` 边界；不导出 PCM、平台类型或 ASR 实现；无 `SpeechProvider` / `ProviderKind::Speech` 残留；`lingxi-ai` 正常依赖仍只有 `thiserror`。

既有键盘 / 剪贴板、Continuation、Edit Transaction、隐私测试继续通过；Track A 不产生 request。

### 18.2 门禁

```text
cargo fmt --all --check
cargo clippy -p lingxi-ai --all-targets --all-features -- -D warnings
cargo test -p lingxi-ai
cargo check -p lingxi-ai --target aarch64-apple-ios
cargo tree -p lingxi-ai -e normal
```

源码约束：不出现 `tokio`、`rayon`、`std::thread`、`std::time`、`Instant`、`SystemTime`；不新增依赖；非测试代码无 `unwrap` / `expect`；不新增 `unsafe`；文件与函数规模符合 `lingxi-core/CLAUDE.md`；行覆盖率 ≥ 80%。Cargo 执行遵守宿主资源门禁（每条 Cargo 前检查可用内存 ≥ 4 GiB，串行并持排他锁）。

## 19. 后续接线与实施顺序（2026-10-04 修订）

本轮实施顺序：本 spec 经用户审阅批准后，由 writing-plans 产出新计划 `docs/superpowers/plans/2026-10-04-voice-rust-kernel.md`（现有 `2026-10-04-lingxi-ai-implementation.md` 保留为历史）；计划经审阅后在新 worktree 中以 TDD 实施 §3–§17，最后跑 §18 门禁。

留给后续子项目，本轮不实现：

- **Engine 接线**：`lingxi-engine` 目前只有 `KeyEvent` 输入，没有「外部已确认文本提交」API。语音 `FinalText` 进入 Engine 需另行设计明确的外部文本提交接口，不得伪装成键盘事件。
- **学习接线**：partial 不学习；`Recognized` / `Refined` final 是否以及何时进入 `lingxi-learning`，由外部文本提交契约裁决；`PreviewFallback` 默认不学习。
- **FFI 接线**：`VoiceInput` / `VoiceFrame` 的 C ABI 布局在 `lingxi-ffi` spec 中冻结；组合 `AiRuntime + Engine + Learner` 的位置在 `lingxi-ffi` 或宿主组合层。
- **宿主**：采音、VAD、ASR、语音识别提供方、文本注入属于私有宿主 spec。
- **文档同步**：`lingxi-core/CLAUDE.md` 架构概览把 `lingxi-ai` 描述为「依赖 engine」，与 §3 不一致；父目录宪法 §1、§6、§6a 对 Rust 侧 `SpeechProvider` trait 的表述与 §16 不一致。两处在本 spec 批准后单独修订。
