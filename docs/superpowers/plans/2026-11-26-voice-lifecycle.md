# Lingxi Voice Lifecycle Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 松键后可靠结案；取消或重录后，旧录音不得再控制设备、预览或写入。

**Architecture:** Rust 保持文本事件、终态和时钟的唯一裁决权。Apple 宿主区分发布身份和资源归属；复用既有 Provider、音频图和 iOS 共享 owner，只有当旧采音和 ASR 都确认释放才允许新录音。先接通现有路径，再加不含内容的诊断。

**Tech Stack:** Rust `ai` / `ffi`、现有 C ABI、Swift 6、Apple Speech / AVFoundation、Swift Testing、Xcode。

**Spec:** [`docs/superpowers/specs/2026-11-26-voice-lifecycle-refactor-design.md`](../specs/2026-11-26-voice-lifecycle-refactor-design.md)；用户已批准。

## Global Constraints

- 此计划的集成树是 `.worktrees/voice-architecture`，分支 `refactor/voice-architecture`，基线设计提交 `93d45ce9`。从实施计划提交分别派生两个隔离 worktree 并并行启动；同树同一时刻只有一位写者。线 1 只改 `apple/{macos,ios}`；确需共享纯契约时由线 1 独占 `apple/shared`。线 2 只改 `core/crates/{ai,ffi}`。父会话只写集成树，先审并接入 Rust 再接入 Apple，不切换、合入或推送 `main`。
- 不变更 C ABI 版本、wire 字段或平台隐私/输出授权，不增加依赖、云 ASR、Tokio/Rayon、回退历史、原始数据记录或 VAD。Rust 不碰音频；语音旁路 L1/L2 和中文学习。macOS 与 iOS 按各自现有部署下限、权限、原生输出和生命周期接入。
- 每个 macOS Cargo 命令（含 fmt、Clippy、iOS archive 构建子命令）走 `apple/Scripts/cargo-guarded.sh cargo …`，获取两把锁后由 `vm_stat` 检查 `(free + inactive + speculative) × page_size ≥ 4 GiB`；Linux 备选逐条在串行锁内查 `MemAvailable ≥ 4 GiB`。不足等待下一轮，不清理系统、不直接运行 Cargo。线 1 将 `VOICE_BASELINE_ARCHIVE` 指向已验证的 `/Volumes/TBU/Workspace/Lingxi/.worktrees/voice-architecture/core/target/debug/libffi.a` 做回放，不与线 2 争用 Cargo；父会话集成后批量重建及验证，禁用并行重型构建。
- 同一轮第一次 `Finish` 锁定 Rust 期限，后续高序号 `Finish` 返回 `Applied` 无 effects；旧序号按原语义丢弃。宿主释放预算固定 2,000 ms，只停止等待不假装释放；迟到完成不自动开麦。已完成的真实写入不撤回。
- 每个任务提交前复用现有回放和测试夹具，竞态以 barrier / `VoiceClock` 驱动，不能通过增加 sleep 校准。先证实故障再修；已有覆盖记录原断言，不重复造测试。验证前后不改变在线配置、不调用真实云服务。

## Review Focus

1. native ASR 的 `start` 忽略 task cancellation，完成后才返回原生对象：新轮等该对象取消确认，而不是等旧 Task 被打标（任务 2、3）。
2. 旧结果消费任务尚未退出但 stop/cancel 已交错：旧停止不碰新设备，正常 stop 仍能排空、cancel 丢弃（任务 2、3）。
3. 同步状态观察者在 `.preparing` / `.finalizing` / 发布时重入：旧命令不得覆盖新轮的 pipeline、录音状态或终态（任务 2、3）。
4. iOS 停用失败后宿主更换：资源证明不能随 view/controller 消失；下一次显式 Start 才重试，失败不激活第二次（任务 3）。
5. 零长度、背压拒绝或旧图迟到数据：不记新 take 首个 PCM，不误报有首帧（任务 4）。

---

### Task 1: 线 2 · 固定 Rust 收尾期限及 FFI 行为

**Files:** `core/crates/ai/src/runtime/voice.rs`（阶段），`core/crates/ai/tests/voice_timeout.rs`（确定性时钟），`core/crates/ffi/tests/voice_abi.rs`（线上帧回放）。保留 `core/crates/ai/src/voice/session.rs` 的 `SessionBusy` 防线及 `core/crates/ai/tests/voice_session.rs` 的 `second_start_while_active_is_session_busy`；新录音优先由宿主显式取消并释放旧 Rust 会话实现，不靠接受并发 `Start`。

**Interfaces:** 保持 `fn apply_finish(&mut self, sequence: Sequence, now_ms: u64) -> VoiceFrame` 和现有 `lingxi_voice_event`。Swift 仍只用既有 `VoiceFrame`、`wake_at` 和终态。

- [ ] `repeated_finish_keeps_the_first_deadline`：第一次 Finish 取出 `(generation, deadline)`，高序号重复返回 Applied、effects 为空且不重发 preview，终态回退使用重复 Finish 前的同一 preview；重放重复序号仍按原 duplicate/乱序丢弃。推动至原 deadline，断言一次终态及从第一次 Finish 起算的最终等待统计；在首个截止前补 preview 的变体允许换 generation，但 deadline 相同。沿用原有 late Final 与 Cancel 优先用例。
- [ ] `voice_repeated_finish_preserves_first_wake`：用现有 ABI helper 收集 JSON，断言第一帧唯一 `wake_at`、重复帧 Applied 且无 effects、原期限恰好终结且迟到 final 不产生第二次输出。
- [ ] 在 `core/` 中通过 guard 分别跑 `cargo test --locked -p ai --test voice_timeout` 和 `cargo test --locked -p ffi --test voice_abi`，留下两条新增用例失败的证据。
- [ ] 保留 route 接收的 sequence；已在 Finalizing 时从 `apply_finish` 返回原状态的空 effects 帧，不重新排 timer 或更改统计。第一次 Finish 路径不变。
- [ ] 经 guard 跑 `cargo fmt --all -- --check`、`cargo test --locked -p ai --tests`、`cargo test --locked -p ffi --test voice_abi`。旧用例及新增回放全绿；`git diff --check`；仅提交本线文件：`fix(voice): preserve the first finalization deadline`。把帧实测及 SHA 报父会话，无需等待线 1。

### Task 2: 线 1 · macOS 绑定资源归属与最新启动意图

**Files:** `apple/macos/Sources/LingxiVoiceHost/{VoiceHost,SpeechProvider,AppleSpeechProvider,AudioCapture}.swift`，`apple/macos/Tests/LingxiVoiceHostTests/{VoiceHostTests,SpeechTestSupport,AppleSpeechProviderTests,AudioCaptureTests}.swift`。若协议参数变化，仅迁移现有 conformer 的签名（如 `apple/macos/Tests/VoiceHostWiringTests/{VoiceHostWiringTests,ExpressionLearningBypassTests}.swift`）；不得用默认全局 stop/cancel 绕过身份。

**Interfaces:** 保留 `VoiceHost.start()/stop()/cancel()`。资源协议改为 `SpeechProvider.stop(take: VoiceTake) async` / `cancel(take: VoiceTake) async`，`AudioCapturing.stop(take: VoiceTake) async` / `cancel(take: VoiceTake)`；后一方法同步返回意味着图已释放（或该资源不属该 take）。Speech 的 cancel 返回意味着该 take 不再能打开/持有 ASR，包括已排队但未完成的启动；必须在宿主准备登记者与 Provider 的异步边界共同确保这一点，不可把「当前没有 active」当成 in-flight Start 已归还。使用 `VoiceClock.nowMilliseconds` / `sleep(milliseconds:)`，不改 wire。

- [ ] 在 `VoiceHostTests` 用 `TestGate` / `ManualVoiceClock` 写回放：旧 stop 恢复时新轮计数/状态不变；同一 take 重复 stop 只排空一次；分别卡住音频释放和 ASR 释放，B、C 连续请求只准 C，至 2,000 ms 报 `audio_cleanup_pending`，晚释放仍零次新开麦，再显式 Start 成功。另覆盖挂起的原生 start 回来后先取消、旧 refinement 挂住也能新录、同步观察者重入、录制时无终态关流只失败一次。
- [ ] 使用线 1 的基线归档执行 `LINGXI_FFI_ARCHIVE="$VOICE_BASELINE_ARCHIVE" swift test --package-path apple/macos --filter 'VoiceHostTests|AppleSpeechProviderTests|AudioCaptureTests'` 证实旧实现失败。接口未改时优先写宿主回放；Provider 部分随后用假 native session / backend 卡住启动和取消。
- [ ] 发布即时撤销：先清除原 `currentTake` 的发布能力 / 任务标记，再发 Rust `.cancel` / `.dispose`；新启动捕获其身份，在 UI 回调、权限/状态回调和 `await` 后再核对。保留物理 owner 及单一清理完成信号；后续取消/重录共享同一清理，不启动重复清理。正常 `Finish` 只派发一次 take-scoped stop；cancel 不排队等无界正常 finalize。对可等待清理用 `VoiceClock` 的独立 2 秒等待，不用必须等未合作 child 退出的结构化竞速；清理继续持有资源，超时丢掉本次启动，不将超时结果当释放。
- [ ] Provider 在 actor 内按 take 检查资源；处理中途失去归属的 native start 时，等它返回并在确认取消之后信号清理完成。保留 capture `stopGraphLocked` 的正常排空和取消丢弃语义。收尾 preview 不回退阶段；录制期无 `.final` / `.failed` 关流报告 `speech_stream_ended`，已经收尾则让 Rust deadline 决定。输出前保持目标证明与敏感输入门；无范围外 UI 变化。
- [ ] 重跑同一过滤，加 `LingxiVoiceIMKTests|RustVoiceBridgeFFITests|VoiceHostWiringTests`；记录 live skip；确认无归属 `Task { [provider] in await provider.stop() }` 与取消后无条件 `stop()` 已移除，且原文回退和学习旁路保留。提交 `fix(voice): bind macOS capture and publication to a take`。

### Task 3: 线 1 · 将已验证的规则接到 iOS 主 App

**Files:** `apple/ios/Sources/LingxiIOSVoice/{IOSVoiceRuntime,IOSVoiceAdapters,SpeechProvider,AppleSpeechProvider,AudioCapture}.swift`，`apple/ios/Tests/LingxiIOSVoiceTests/{IOSVoiceHostTests,IOSVoiceFailureTests,IOSVoiceIntegrationTests,IOSVoiceNativeSafetyTests}.swift`。若协议参数变化，迁移 `apple/ios/LingxiApp/MainAppVoiceCoordinator.swift` 及 `apple/ios/Tests/LingxiIOSAppTests/MainAppVoiceIntegrationTests.swift` 的现有 conformance/调用。

**Interfaces:** 保留 `IOSMainAppVoiceHost.start()/finish()/cancel()`；使用任务 2 同签名的 `SpeechProvider` 和音频图，在 `IOSVoiceCaptureDriving` 使用 `stop(take: VoiceTake) async` / `@discardableResult func cancel(take: VoiceTake) -> Bool`。`false` 明确表示旧资源尚未证实释放；复用 `cleanupErrorCode` 和共享 `owner` 保留旧 take / driver 以便显式重试。图先撤，`AVAudioSession` 停用后才返回释放成功，只有相关 take 可以重试其停用。宿主更换不能绕过这个 gate。

- [ ] 写等价的 newest intent、ASR 启动未归还、正常排空、取消中重入、非法目标及关流回放；用 iOS 的测试时钟验证 1,999 ms 尚在等待、2,000 ms 报 `audio_cleanup_pending` 且释放晚到不开麦。扩充 `audioSessionCleanupErrorIsVisibleAndRetryable`：旧图已停，deactivate 失败后 `activations == 1`；起替换宿主，显式 Start 先重试同旧资源；持续失败仍无第二次激活；重试成功后才激活一次，且旧 stop/cancel 晚到不能停新会话。在 native suite 断言 `Cancel(A) → Dispose(A) → Start(B)` 的调用顺序、B 被接受，且 A 的迟到结果不会再次写入。
- [ ] 用基线归档执行 `swift test --package-path apple/ios --filter 'IOSVoice|IOSMainAppVoice' -Xswiftc -DLINGXI_IOS_NATIVE_FFI_TESTS -Xlinker "$VOICE_BASELINE_ARCHIVE"`，验证新增用例能区分坏路径；过滤结果须包含 native suites，不能只用 mock 报通过。
- [ ] 迁移任务 2 的 take 归属、发布撤销、计时、关流规则。iOS 共享 owner 保留跨宿主清理记录；失败重试只执行旧 `deactivate`，不重开旧图；不变更目标、麦克风、配置、`updatePrivacy(.closed)`、host retirement 及云发送门的顺序边界。不得使用新的无归属 `owner.cleanup` 覆盖仍在进行的资源证明。
- [ ] 重跑任务 3 的 native 过滤，确认停用重试、退后台、safe output、原文回退、provider 拒绝和软键盘不调用录音仍通过。记录被替换的旧路径，`git diff --check`；提交 `fix(voice): gate iOS restarts on native release`。

### Task 4: 线 1 · 在稳定链路补首帧诊断

**Files:** 两端的 `AudioCapture.swift`，`apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift`、`apple/ios/Sources/LingxiIOSVoice/{IOSVoiceRuntime,IOSVoiceAdapters}.swift` 和对应测试。复用已有的 `voiceDiagnosticsLog` 等接缝；只有确证相同语义才在 `apple/shared/Sources/LingxiVoiceContracts` 共用纯值类型。

**Interfaces:** 诊断分别标记 `captureRequested`、`firstAcceptedPCM`、`firstPreview`，每项包含 `VoiceTake` （只用于内部归属）、单调时钟毫秒；导出只记录相对耗时/未观察到，不记录身份、目标、文本或音频。用于测试的内部 sink 形状 `(VoiceTake, VoiceReadinessStage, UInt64) -> Void`，跨并发使用处标 `@Sendable`；生产以轻量既有诊断接缝接入。没有 PCM 不更改产品状态或延长任何时限。

- [ ] 用既有 audio source 和 fake clock 测：开始时间先记；零长度、yield 拒绝、旧图迟到不记；首个成功 `.enqueued` 段及首个有效同轮 ASR preview 只记一次，缺项可见为未观察到。对本地离线首尾字/短停顿，复用 replay；真机另验，不假造现场指标。
- [ ] 以任务 2、3 的过滤先验证新增断言失败；只在转换 worker/现有 yield 成功分支记录，实时 tap 不做额外日志、线程、复制、锁或 I/O；预览按仍有效的 take 计数。不泄露内容或将诊断送入 core。
- [ ] 合并重跑两端过滤；核对日志和未新增权限、依赖及调用路径。提交 `feat(voice): distinguish capture start, first audio, and preview`。

### Task 5: 父会话 · 独立审查、集成并核验真实桥

**Files:** 父会话独写集成树；验证日志放被忽略的 `.superpowers/sdd/2026-11-26-voice-lifecycle/`，跟踪版结果放 `docs/superpowers/plans/2026-11-26-voice-lifecycle-verification.md`。维护按任务的 red/green 输出、SHA 和已知阻塞。

- [ ] 两线真正同时执行；模型按任务选择，合同与审查用 GPT-sol / Kimi，机械连线可用 Flash / Luna，重复杂设计才用 Opus，结构判断用 Jev。遇 provider 限制报告失败，不静默替换执行通道，按原授权重新调度。父会话核对每线 diff、测试源和关键输出来做合同/质量双检查，安排未参与实现的 reviewer；RW 仍仅限各自 worktree。把修复退回原写者或在完成接收后由父会话独写。
- [ ] 先接收 Task 1，再接收 Task 2–4。`git diff --check 93d45ce9..HEAD`；与基线比对 `core/crates/ffi/src/voice_abi.rs`、Apple `CLingxiVoice` 头和 wire codec 不变；检查此次确实删去被接管代码、无学词/隐私边界回归。
- [ ] 在集成 `core/` 内经 guard 分别跑 `cargo fmt --all -- --check`、`cargo clippy --locked -p ai -p ffi --all-targets -- -D warnings`、`cargo test --locked -p ai --tests`、`cargo test --locked -p ffi --test voice_abi` 和一次 `cargo build --locked -p ffi`；记实际 archive `$PWD/core/target/debug/libffi.a`（从树根计），检查导出仍含既有 voice ABI。
- [ ] 在集成树根使用同一新归档：`LINGXI_FFI_ARCHIVE="$PWD/core/target/debug/libffi.a" swift test --package-path apple/macos --filter 'Voice|Speech|AudioCapture'`；`swift test --package-path apple/shared --filter 'VoicePrivacyContractTests|VoiceValidationBudgetTests'`；`swift test --package-path apple/ios --filter 'IOSVoice|IOSMainAppVoice' -Xswiftc -DLINGXI_IOS_NATIVE_FFI_TESTS -Xlinker "$PWD/core/target/debug/libffi.a"`。检查真实 FFI suites 与学习旁路实际执行；记录数量、失败和跳过。
- [ ] 使用 `apple/ios/Scripts/build-ios.sh --simulator`，必要时指定 `xcrun simctl list devices available` 返回的 `--destination` UDID；验证真正的 simulator 主 App 构建和链接，而非用 macOS package 代替。保留脚本自身的逐 Cargo 子命令门禁。若本机实际麦克风、Fn/Globe、外部应用插入/真机未跑，单列，不以此声称性能达标。
- [ ] 最终独立审核整支，解决实质缺陷后复跑相关门。提交验证结果 `docs: record voice lifecycle verification`，报告提交范围、删改、实测与未测；确认集成树干净，不碰 `main`。
