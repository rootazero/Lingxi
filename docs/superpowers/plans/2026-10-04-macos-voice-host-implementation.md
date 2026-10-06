# macOS Voice Host Implementation Plan

> 2026-10-06 修订（单仓库迁移）：当前路径与 crate 名统一为 `core/` workspace 和短名；平台命令从单仓库根执行，Rust 命令先 `cd core`。算法 / API、原始提交与测量身份不变，历史文档文件名保留。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 macOS 私有宿主中接通受控的语音采集、VAD、ASR partial/final、Rust FFI、Provider、Generation 校验和目标应用上屏，并在 AI 失败时保留 L1 输入。

**Architecture:** Swift 宿主持有 IMK 生命周期、权限、音频、VAD、ASR、timer、模型/网络 Provider 和上屏；Rust 只经 `ffi` 接收识别文本并返回 frame/request。Session/Take 以身份和 generation 双重隔离，所有队列有界，原始 final 是最终降级路径。

**Tech Stack:** Swift 6 strict concurrency、macOS 16+/项目既定最低系统、IMK/AppKit/Core Audio；无第三方 UI 或 Rust 音频/网络依赖。具体模型通过 Swift `SpeechProvider` 抽象接入。

**Spec:** `docs/superpowers/specs/2026-10-04-macos-voice-host-design.md`

## Global Constraints

- Swift 掌握平台；Rust 不认识 `IMKInputController`、`NSSecureTextField` 或任何 Apple 类型。
- macOS Host 不绕过 FFI 直接调用 Rust Engine/AI，不把 PCM 传给 Rust。
- 所有事件带宿主注入单调 `now_ms`；timer 由 Swift 持有。
- 取消顺序必须先让 Rust session 失效，再停止回调、abort Provider、清理 take。
- partial 只做可替换预览；finalizer 是 batch/streaming 的共同路径；final 失败时提交原始识别文本。
- 密码框/安全输入阻断云端；上云前本地脱敏；所有音频和 Provider 队列有界。
- 目标指标：首 partial ≤ 300ms；正常 partial 间隔 50–200ms；final 到原始文本提交 ≤ 200ms；Track A 单键 p99 ≤ 5ms，单独测量。
- 交流、文档、注释用中文；标识符、命令、提交类型用英文。

## Review Focus

- 权限拒绝、Full Access、断网和模型缺失：必须有阶段错误并保留原始/L1 路径；测试归 Task 2/6。
- VAD unknown：不能当作静音吞掉；测试归 Task 3。
- 快速取消重录和迟到回调：旧 take 绝不能写入新 take；测试归 Task 4。
- 目标应用切换/失焦：必须先失效 session 再清理；测试归 Task 5。
- partial/final 上屏失败：partial 不得永久写入，final 必须有一次性 fallback；测试归 Task 5。

---

### Task 1: 建立 macOS Host 模块与 FFI adapter

**Files:**
- Create: `Sources/LingxiVoiceHost/VoiceHost.swift`
- Create: `Sources/LingxiVoiceHost/LingxiFFIAdapter.swift`
- Create: `Sources/LingxiVoiceHost/VoiceTypes.swift`
- Create: `Tests/LingxiVoiceHostTests/FFIAdapterTests.swift`
- Modify: `Package.swift` 或现有 macOS target 配置

**Interfaces:**
- Produces `VoiceHost`、`LingxiFFIAdapter`、`VoiceSessionID`、`VoiceTakeID`、`VoicePhase`、`HostStageError`。
- `LingxiFFIAdapter.process(_ event: HostEvent, nowMS: UInt64) -> HostFrame`、`deliver(_ result: ProviderResult) -> HostFrame`、`cancel(session:)`、`persist()`、`maintain(nowMS:)`。
- Adapter 独占 C handle 和 frame copy；上层不接触 raw pointers。

- [ ] **Step 1: 写 adapter 测试**：event/frame UTF-8 转换、frame 复制跨下一次 FFI call 仍稳定、status 映射和旧 generation 拒绝。
- [ ] **Step 2: 运行现有 Swift test 命令并确认失败**。
- [ ] **Step 3: 实现 C header import/adapter**：每次调用后立即复制 frame bytes；错误只产生结构化 `HostStageError`，不把 C pointer 泄露给业务层。
- [ ] **Step 4: 运行 `swift test` 或项目等价测试命令**。
- [ ] **Step 5: Commit**：`feat: add macos voice ffi adapter`

### Task 2: 实现权限、准备和 Session/Take 生命周期

**Files:**
- Create: `Sources/LingxiVoiceHost/PermissionCoordinator.swift`
- Create: `Sources/LingxiVoiceHost/SessionCoordinator.swift`
- Test: `Tests/LingxiVoiceHostTests/SessionCoordinatorTests.swift`

**Interfaces:**
- `SessionCoordinator.start() -> Result<VoiceTakeID, HostStageError>`、`cancel()`、`invalidate(reason:)`、`finish()`；状态为 idle/preparing/recording/recognizing/finalizing/completed/cancelled/failed。
- `PermissionCoordinator.requestMicrophone() async throws`；权限拒绝必须携带 stage/code。
- 每个异步回调检查 `sessionID + takeID + generation`。

- [ ] **Step 1: 写测试**：permission denied、prepare cancelled、快速 cancel/restart、cancel 顺序、旧 take callback 被丢弃、重复 finish 无副作用。
- [ ] **Step 2: 运行测试确认失败**。
- [ ] **Step 3: 实现状态机和唯一 take slot**；取消先调用 FFI `cancel`，再停止回调/abort Provider/释放临时资源。
- [ ] **Step 4: 运行 session tests 与 Swift strict concurrency 检查**。
- [ ] **Step 5: Commit**：`feat: isolate voice session lifecycle`

### Task 3: 实现有界音频、VAD 与 SpeechProvider stream

**Files:**
- Create: `Sources/LingxiVoiceHost/AudioCapture.swift`
- Create: `Sources/LingxiVoiceHost/VADCoordinator.swift`
- Create: `Sources/LingxiVoiceHost/SpeechProvider.swift`
- Test: `Tests/LingxiVoiceHostTests/VADCoordinatorTests.swift`
- Test: `Tests/LingxiVoiceHostTests/SpeechProviderTests.swift`

**Interfaces:**
- `AudioCapture.start(configuration: AudioConfiguration, onChunk: @escaping (PCMChunk) -> Void) throws`、`stop()`；内部 buffer/queue 有明确最大容量。
- `VADCoordinator.consume(_ chunk: PCMChunk) -> VADResult`，结果为 speech/nonSpeech/unknown(reason)。
- `SpeechProvider` 输出 `partial`、`committed`、`final`、`failed`，并区分 batch/streaming finalizer 输入。

- [ ] **Step 1: 写测试**：chunk 按样本拼接；buffer 超载返回 backpressure；VAD invalid/warmup/model failure/over budget/cancelled/disabled 均为 unknown；partial 可替换，final flush/reset 一次。
- [ ] **Step 2: 运行测试确认失败**。
- [ ] **Step 3: 实现有界 capture/VAD/provider**：不使用 timer 漂移切 chunk；unknown 不伪装静音；取消可中断；不得把 PCM 传入 FFI。
- [ ] **Step 4: 运行 Swift tests、长会话内存测试和并发检查**。
- [ ] **Step 5: Commit**：`feat: add bounded macos speech pipeline`

### Task 4: 接通 partial/committed/final 与 Rust Scheduler

**Files:**
- Modify: `Sources/LingxiVoiceHost/VoiceHost.swift`
- Modify: `Sources/LingxiVoiceHost/SessionCoordinator.swift`
- Create: `Sources/LingxiVoiceHost/HostTimer.swift`
- Test: `Tests/LingxiVoiceHostTests/VoiceHostPipelineTests.swift`

**Interfaces:**
- `VoiceHost.handleSpeechEvent(_ event: SpeechEvent, session: VoiceSessionID, take: VoiceTakeID, nowMS: UInt64)`。
- `HostTimer.schedule(deadlineMS:generation:)`、`fire(nowMS:)`、`cancel()`；timer 只调用 FFI `timer_fired`，不在 Swift 复制 Scheduler 逻辑。
- Pipeline 消费 `HostFrame` 中的 preview/final/request/error，并对 request 做 session/generation 绑定。

- [ ] **Step 1: 写测试**：partial preview 不提交永久文本；committed 进入 Rust debounce；final 进入共同 finalizer；late frame/request 被丢弃；timer 早到/重复安全。
- [ ] **Step 2: 运行测试确认失败**。
- [ ] **Step 3: 实现唯一 speech event path**：batch/streaming 都经同一 finalizer；timer 只由 Swift 持有；每个回调校验 take/session/generation。
- [ ] **Step 4: 运行 pipeline tests 并记录首 partial/partial interval/final latency。**
- [ ] **Step 5: Commit**：`feat: connect speech events to rust scheduler`

### Task 5: 实现目标应用上屏与 fallback

**Files:**
- Create: `Sources/LingxiVoiceHost/TextCommitter.swift`
- Create: `Sources/LingxiVoiceHost/EditTransactionBridge.swift`
- Test: `Tests/LingxiVoiceHostTests/TextCommitterTests.swift`
- Test: `Tests/LingxiVoiceHostTests/FocusInvalidationTests.swift`

**Interfaces:**
- `TextCommitter.preview(_:)`、`commitFinal(_:)`、`fallbackOriginalFinal(_:)`、`clearPreview()`；支持可撤换 preview 和一次性提交两种目标能力。
- `EditTransactionBridge` 只提交本输入法最近产生的边界，向 FFI 传 session/generation/target range，不读整篇文档。

- [ ] **Step 1: 写测试**：流式目标的 preview 可替换；非流式目标只在 final commit；精炼失败提交原始 final；焦点切换先 invalidate 后清理；上屏失败不重复提交。
- [ ] **Step 2: 运行测试确认失败**。
- [ ] **Step 3: 实现上屏能力探测、原子 final/fallback 和 focus invalidation**；不得以 partial 作为永久文档事实。
- [ ] **Step 4: 运行测试并用 mock target application 验证 commit 次数。**
- [ ] **Step 5: Commit**：`feat: add voice text commit fallback`

### Task 6: Provider/网络/隐私路由与可观测性

**Files:**
- Create: `Sources/LingxiVoiceHost/LanguageModelProvider.swift`
- Create: `Sources/LingxiVoiceHost/PrivacyGate.swift`
- Create: `Sources/LingxiVoiceHost/VoiceMetrics.swift`
- Modify: `Sources/LingxiVoiceHost/VoiceHost.swift`
- Test: `Tests/LingxiVoiceHostTests/PrivacyGateTests.swift`
- Test: `Tests/LingxiVoiceHostTests/VoiceMetricsTests.swift`

**Interfaces:**
- `LanguageModelProvider` 只接受已验证 request/generation 和已脱敏文本；本地/云端实现均不泄露 Rust/宿主文档边界。
- `PrivacyGate.route(context: InputContext, intent: VoiceIntent) -> ProviderRoute`；密码框、安全输入阻断 cloud。
- `VoiceMetrics` 记录 prepare requested/ready、capture started、first audio/partial/committed、final received、refinement requested/received、frame returned、host commit，以及队列峰值/取消清理耗时。

- [ ] **Step 1: 写测试**：secure input/cloud denied、network failure fallback、model missing、provider silent watchdog、指标顺序和缺失阶段可诊断。
- [ ] **Step 2: 运行测试确认失败**。
- [ ] **Step 3: 实现隐私 gate、脱敏调用、错误阶段映射、有限并发和 silent watchdog；原始 final 优先于精炼结果。
- [ ] **Step 4: 运行 Swift tests、固定 replay 场景和资源测试，输出首 partial ≤ 300ms、partial 50–200ms、final ≤ 200ms 结果；Track A p99 单独记录。**
- [ ] **Step 5: Commit**：`test: verify macos voice host reliability`

### Task 7: IMK 集成、端到端门和清理旧旁路

**Files:**
- Modify: existing IMK controller target files discovered in Task 1
- Create: `Tests/LingxiVoiceHostTests/EndToEndVoiceTests.swift`
- Modify: CI/project scheme files
- Delete/Modify: any old voice bypass discovered by repository scan, only with tests proving replacement

- [ ] **Step 1: 写 E2E replay**：短句/长句/中英混合/噪声/停顿/连续口述/取消重录/断网/密码框/Full Access/精炼失败/目标应用切换/上屏失败。
- [ ] **Step 2: 运行 replay，记录失败基线**。
- [ ] **Step 3: 接通 IMK 生命周期和麦克风权限；清理被新 pipeline 替代的旧旁路、重复 finalizer、无限队列和 dead code。**
- [ ] **Step 4: 运行 `swift test`、项目构建、端到端 replay、内存/CPU/长会话测试；验收旧 generation 污染为 0、取消后永久提交为 0、队列有界、L1 回归通过。**
- [ ] **Step 5: Commit**：`refactor: finish macos voice input pipeline`

## Execution Notes

本计划必须在已实现并冻结 `ai` 和 `ffi` 的独立 worktree 后执行；Swift 计划不定义 Rust Scheduler 的第二份实现。若现有宿主目录尚无 Swift package/target，Task 1 先按单仓库平台边界落位到 `apple/`，但不得把宿主代码放入 Rust workspace `core/`；本次迁移不创建空目录。
