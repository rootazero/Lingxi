# Independent Voice Host Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付与键盘高度解耦、完全离线、全语言、可复用于未来独立 App 的 Lingxi 原生语音输入链路。

**Architecture:** Swift `LingxiVoiceHost` 独立拥有采音、Apple Speech、权限、UI 和输出编排；独立 voice-only Rust `AiRuntime` 只处理文本会话与 Track C 精炼。当前 Lingxi 仅作为 composition root 注入 IMK 环境和输出适配器，语音模块不经过 L1 或键盘 AI 管线。

**Tech Stack:** Rust、Swift 6.4、Swift Testing、AVAudioEngine、AVAudioConverter、SpeechAnalyzer、SpeechTranscriber、FoundationModels、AppKit、InputControllerKit；不新增第三方依赖。

**Spec:** `docs/superpowers/specs/2026-10-31-independent-voice-host-design.md`

## Global Constraints

- 最低平台为 macOS 26.0；首版只实现 Apple Speech Provider，完全离线，不实现 Whisper 或云端 ASR。
- `LingxiVoiceHost` 不依赖 InputController、L1、拼音/双拼、候选、键盘设置、AIHostBridge、RustHostBridge、RustHostBridgeFFI 或 HostSupport。
- 使用独立 `LxVoiceHost`、`VoiceHostBridge` 和 `RustVoiceBridgeFFI`；不得共享键盘 Engine、handle 或 `HostExecutionContext.shared.queue`。
- Rust 不接触 PCM、VAD、ASR、模型下载、网络或系统时钟；所有时间在 Swift 注入。
- 协议与 UI 不写死中文；持久化 canonical BCP-47 Locale。首版不自动检测或切换语言。
- Preview 只在可关闭语音面板显示；最终输出只允许一次，raw/refined 不得重复插入。
- 实时音频 callback 不分配、不锁、不同步跨线程、不做格式转换或识别；所有队列有界，溢出必须显式失败或按约定 fallback。
- 所有 Cargo 命令从 `core/` 串行经过 `bash /tmp/lingxi-cargo-guard.sh ...`。线 2 每轮启动 Cargo 前检查 `MemAvailable >= 4 GiB`，不足则等待；不得删除构建产物绕过门禁。
- 所有实现位于独立 worktree/分支；线 2 只修改分配给自己的文件，完成后合并回 `voice-native-host` 集成分支，不直接改仓库 main。
- 未实测不得声称达到首字、识别、上屏或内存指标；性能报告必须给 P50/P95/P99 和样本数。

## Execution Topology

1. Task 1 在 `voice-native-host` 冻结跨线契约并提交。
2. 线 1 顺序执行 Tasks 2–4；线 2 从 Task 1 提交建 `voice-audio-provider` worktree，顺序执行 Tasks 5–6。两线文件不重叠。
3. Task 6 验证后，将线 2 以 `--ff-only` 合并回 `voice-native-host`。
4. 线 1 执行 Task 7；线 2 可并行执行 Task 8。Task 8 合并后，主线顺序执行 Tasks 9–10。
5. 每个 Task 必须独立 TDD、独立提交、独立验收；不得由实现者自行宣布跳过失败测试。

## Review Focus

- 空音频、纯静音和极长 take：不得输出空白或无限占用队列；Task 5 的 `testOverflowFailsInsteadOfDropping`、Task 6 的 `testSilentInputDoesNotInventFinalText`、Task 7 的 `testEmptyFinalDoesNotPublish` 覆盖。
- 不受支持 Locale、未安装模型和离线资产错误：不得改语言或走云端；Task 6 的 `testUnsupportedLocaleRequiresExplicitSelection`、`testMissingModelDownloadsWithoutCloudASR` 覆盖。
- 采音、识别、精炼和发布各阶段 Cancel：旧 take 不得晚到上屏；Task 7 的 `testCancelAtEveryStageInvalidatesLateCallbacks`、Task 8 的 `testTargetChangeCancelsWithoutRebinding` 覆盖。
- secure input、权限撤销、目标切换或输入设备中断：不得继续采音或插入；Task 8 的 `testSecureInputRejectsStart`、Task 9 的 `testPermissionDeniedIsRecoverableFailure` 覆盖。
- 无返回值的 IMK 输出：只能报告 accepted，不得伪称可见或自动重试；Task 8 的 `testVoidInsertionReturnsAcceptedWithoutReadbackClaim`、`testAmbiguousInsertionIsNotRetried` 覆盖。

---

### Task 1: 独立语音模块与跨线契约

**Files:**
- Modify: `apple/macos/Package.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceTypes.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/SpeechProvider.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceEnvironment.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceTextOutput.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceHostBridge.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceContractTests.swift`

**Interfaces:**
- Produces: `VoiceTake`、`SpeechEvent`、`AudioSegment`、`SpeechProvider`、`VoiceEnvironment`、`VoiceTextOutput`、`VoiceHostBridge`、`VoiceRefining`、`VoiceClock`。
- `LingxiVoiceHost` target 无其他 Lingxi target 依赖；测试 target 只依赖 `LingxiVoiceHost`。

- [ ] **Step 1: 写失败的契约测试**

在 `VoiceContractTests.swift` 添加：
- `testTakeIdentityIncludesSessionTakeAndGeneration`：两个仅 generation 不同的 `VoiceTake` 不相等。
- `testLocaleIdentifierIsNotRestrictedToChinese`：`en-US`、`fr-FR`、`ja-JP` 原样保存在 `VoiceSettings`。
- `testOutputAcceptedDoesNotMeanVisible`：`VoiceOutputResult.accepted` 不含 readback/visible 标志。
- `testVoiceSettingsAreIndependentFromKeyboard`：独立 store 默认值只包含 `selectedLocaleIdentifier` 与 `refinementEnabled`，无键盘语言/AI 字段。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter VoiceContractTests`

Expected: FAIL，因为 `LingxiVoiceHost` target 和类型尚不存在。

- [ ] **Step 3: 创建最小 target 和精确契约**

在 `VoiceTypes.swift` 定义：

```swift
struct VoiceTake: Hashable, Sendable {
    let sessionID: UUID
    let takeID: UUID
    let generation: UInt64
}

struct VoiceSettings: Equatable, Sendable {
    var selectedLocaleIdentifier: String
    var refinementEnabled: Bool
}

enum VoiceOutputResult: Equatable, Sendable {
    case accepted
    case failed(reason: String)
}
```

在 `SpeechProvider.swift` 定义：
- `final class AudioSegment: @unchecked Sendable`，私有持有 `AVAudioPCMBuffer`，带 `sequence: UInt64`、`hostTime: UInt64`；只在单一 audio worker 调用 `consumeBuffer()`，首次返回 buffer 后置空，后续返回 nil，禁止跨 owner 共享或重复消费。
- `SpeechEvent: Sendable`：`preview(VoiceTake, String)`、`stable(VoiceTake, String)`、`final(VoiceTake, String)`、`failed(VoiceTake, SpeechFailure)`。
- `protocol SpeechProvider: Actor`，暴露 `prepare(locale:) async throws -> SpeechModelStatus`、`start(take:locale:audio:) async throws -> AsyncStream<SpeechEvent>`、`stop() async`、`cancel() async`；每次 start 返回该 take 专属、单消费者的新 stream，不使用可重放的共享 events stream。
- `protocol VoiceRefining: Sendable`，`refine(text:locale:requestID:) async throws -> String`。
- `protocol VoiceClock: Sendable`，`var nowMilliseconds: UInt64 { get }` 与 `sleep(milliseconds:) async`。

在环境/输出/bridge 协议中定义：
- `@MainActor protocol VoiceEnvironment`：`requestPermissions() async -> VoicePermissionStatus`、`isSecureInputEnabled() -> Bool`、`currentTarget() -> VoiceTargetToken?`。
- `@MainActor protocol VoiceTextOutput`：`publish(_:context:) async -> VoiceOutputResult`。
- `@MainActor protocol VoiceHostBridge`：`process(_ request: VoiceProcessRequest) throws -> VoiceFrame` 与 `deliver(_ result: VoiceProviderResult) throws -> VoiceFrame`；wire 类型只包含语音会话，不包含键盘事件。

- [ ] **Step 4: 运行契约与依赖测试**

Run: `cd apple/macos && swift test --filter VoiceContractTests`

Expected: PASS；`Package.swift` 中 `LingxiVoiceHost` dependencies 为 `[]`。

- [ ] **Step 5: 提交契约基线**

```bash
git add apple/macos/Package.swift apple/macos/Sources/LingxiVoiceHost apple/macos/Tests/LingxiVoiceHostTests
git commit -m "feat(voice): define independent host contracts"
```

---

### Task 2: Rust 语音语义清理与显式精炼入口

**Files:**
- Modify: `core/crates/ai/src/runtime/voice.rs`
- Modify: `core/crates/ai/src/runtime/mod.rs`
- Modify: `core/crates/ai/src/runtime/deliver.rs`
- Modify: `core/crates/ai/src/route.rs`
- Modify: `core/crates/ai/src/scheduler.rs`
- Modify: `core/crates/ai/src/constants.rs`
- Modify: `core/crates/ai/src/voice/types.rs`
- Modify: `core/crates/ai/tests/voice_runtime.rs`
- Modify: `core/crates/ai/tests/voice_refinement.rs`
- Modify: `core/crates/ai/tests/voice_cancellation.rs`

**Interfaces:**
- Consumes: Task 1 冻结的语音语义。
- Produces: `VoicePayload::Refine { text: String, locale: String }`、`AiRuntime::deliver_voice(result: ProviderResult) -> Result<VoiceFrame, AiError>`；preview 不再产生 Track B。

- [ ] **Step 1: 写失败测试**

新增/调整：
- `voice_preview_does_not_schedule_continuation`：有效 Hypothesis 只更新 preview，无 ProviderRequest。
- `voice_refine_payload_is_only_valid_for_completed_session_with_raw_final`：Completed 且保留 raw final 时合法；Idle、Capturing、Failed、Cancelled 和 session 不符均 fail-closed。
- `voice_refine_payload_preserves_bcp47_locale`：`fr-FR` 原样进入 Track C request。
- `voice_delivery_uses_request_generation_and_session_identity`：错位 request/generation/session 返回 stale，不产生 final。
- `voice_cancel_all_cancels_every_outstanding_voice_request`：不再有绕过 cancel_all 的 voice 专用 Track B slot。

- [ ] **Step 2: 运行 Rust 测试确认失败**

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo test -p lingxi-ai voice_`

Expected: 新测试 FAIL；旧 preview Track B 断言显示语义需迁移。

- [ ] **Step 3: 实现最小语义修改**

- 删除 preview 的 Voice Track B 调度、专用 slot、debounce 和 `Source::Voice -> TrackB` 路由；键盘 Track B 不动。
- `apply_voice` 增加 `Refine { text, locale }`，只在同一 Completed session 且仍存在 raw final 时调 `request_voice_refinement(text, session_id, locale)`。
- `deliver_voice` 复用 `deliver` 的身份校验和 VoiceOutcome，不复制 delivery 算法。
- 清除确认无引用的 `Delivery::with_outcome`、`FailureCode` 工厂、旧常量/注释；保留仍有消费者的类型。

- [ ] **Step 4: 运行 ai 验证**

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo test -p lingxi-ai`

Expected: PASS，包括 voice prefix、finalization、generation、provider 和 keyboard Track B 回归。

- [ ] **Step 5: 提交**

```bash
git add core/crates/ai
git commit -m "refactor(ai): remove voice continuation scheduling"
```

---

### Task 3: 独立 voice-only C ABI

**Files:**
- Create: `core/crates/ffi/src/voice_abi.rs`
- Modify: `core/crates/ffi/src/lib.rs`
- Create: `core/crates/ffi/include/lingxi_voice_ffi.h`
- Modify: `core/crates/ffi/tests/host.rs`
- Create: `core/crates/ffi/tests/voice_abi.rs`

**Interfaces:**
- Consumes: `AiRuntime::apply_voice`、`AiRuntime::deliver_voice`。
- Produces: `lx_voice_create`、`lx_voice_destroy`、`lx_voice_process`、`lx_voice_deliver`；voice payload/frame 上限均为 `1_048_576` bytes，process/deliver API version 均为 `1`。

- [ ] **Step 1: 写失败 ABI 测试**

覆盖：
- `voice_handle_does_not_construct_keyboard_engine`：独立 handle 仅接受 VoiceInput，键盘事件返回 invalid_request。
- `voice_process_round_trip`：Start/Ready/Hypothesis/Final 返回可解码 VoiceFrame。
- `voice_refinement_delivery_round_trip`：Refine → request → deliver → refined/fallback。
- `voice_abi_rejects_bad_version_flags_json_and_oversize_payload`：全部结构化失败且不 panic。
- `voice_response_borrow_is_invalidated_by_next_call`：第二次调用前 Swift 可 deep-copy，调用后旧指针不再承诺有效。

- [ ] **Step 2: 运行 ABI 测试确认失败**

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo test -p lingxi-ffi --test voice_abi`

Expected: FAIL，因为 voice symbols 尚不存在。

- [ ] **Step 3: 实现独立 handle 与有界 envelope**

定义 opaque `LxVoiceHost` 和 `#[repr(C)]` request/response envelope：`api_version: u32`、`flags: u32`、payload pointer/length；flags 首版只接受 `0`。payload 为 UTF-8 JSON，response 借用至下一次同 handle 调用。

实现：

```rust
lx_voice_create() -> *mut LxVoiceHost
lx_voice_destroy(host: *mut LxVoiceHost)
lx_voice_process(host: *mut LxVoiceHost, request: LxVoiceEnvelope) -> LxVoiceEnvelope
lx_voice_deliver(host: *mut LxVoiceHost, request: LxVoiceEnvelope) -> LxVoiceEnvelope
```

复用现有 panic guard 和 buffer 清理模式，不构造 `Engine`，不调用通用 `LxHost`。所有失败先清空输出，再返回结构化错误。

- [ ] **Step 4: 运行 FFI 与 lint 验证**

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo test -p lingxi-ffi`

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo clippy -p lingxi-ffi --all-targets -- -D warnings`

Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add core/crates/ffi
git commit -m "feat(ffi): add independent voice host ABI"
```

---

### Task 4: Swift 独立 RustVoiceBridgeFFI

**Files:**
- Modify: `apple/macos/Package.swift`
- Create: `apple/macos/Sources/RustVoiceBridgeFFI/RustVoiceBridge.swift`
- Create: `apple/macos/Sources/RustVoiceBridgeFFI/VoiceWireCodec.swift`
- Create: `apple/macos/Tests/RustVoiceBridgeFFITests/VoiceWireCodecTests.swift`
- Create: `apple/macos/Tests/RustVoiceBridgeFFITests/RustVoiceBridgeTests.swift`

**Interfaces:**
- Consumes: Task 1 `VoiceHostBridge`、Task 3 C ABI。
- Produces: `@MainActor final class RustVoiceBridge: VoiceHostBridge`，供 VoiceHost 注入；`RustVoiceBridgeFFI` 只依赖 `LingxiVoiceHost` 与 voice C target。

- [ ] **Step 1: 写失败 codec/FFI 测试**

- `testProcessAndDeliverWireRoundTrip`：覆盖所有 VoicePayload/VoiceEffect。
- `testCanonicalLocaleSurvivesWire`：`zh-CN`、`en-US`、`fr-FR` 不丢失 region。
- `testMalformedResponseIsClosedAndDoesNotLeak`：旧 frame 被清空，error 可解码。
- `testBorrowedPayloadIsDeepCopiedBeforeNextCall`：连续 process 后第一帧不变。
- `testBridgeDoesNotShareKeyboardQueue`：Voice bridge 不调用 HostExecutionContext.shared。
- `testRealVoiceABIIsLinkedAndResponds`：实例化真实 RustVoiceBridge 并处理 Start，直接调用 C symbols 验证链接与最小闭环，而非静态猜测。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter RustVoiceBridgeFFITests`

Expected: FAIL，因为 target/类型尚不存在。

- [ ] **Step 3: 实现 codec 和 handle 生命周期**

`VoiceWireCodec` 只负责严格 Codable、版本和大小检查；`RustVoiceBridge` 负责 create/destroy、process/deliver 和立即 `Data` deep-copy。C 调用不得扩散到 LingxiVoiceHost 或音频 worker。

- [ ] **Step 4: 运行 bridge 与契约测试**

Run: `cd apple/macos && swift test --filter RustVoiceBridgeFFITests`

Run: `cd apple/macos && swift test --filter VoiceContractTests`

Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Package.swift apple/macos/Sources/RustVoiceBridgeFFI apple/macos/Tests/RustVoiceBridgeFFITests
git commit -m "feat(voice): connect independent Rust bridge"
```

---

### Task 5: 有界实时采音与转换管线（线 2）

**Files:**
- Create: `apple/macos/Sources/LingxiVoiceHost/AudioCapture.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/BoundedAudioChannel.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/AudioFormatConverter.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/BoundedAudioChannelTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/AudioCaptureTests.swift`

**Interfaces:**
- Consumes: Task 1 `AudioSegment`。
- Produces: `AudioCapturing`：`start(take:) throws -> AsyncStream<AudioSegment>`、`stop() async`、`cancel()`；16 kHz/mono/Float32 converter；初始 ring capacity `8`、converted queue capacity `4`。

- [ ] **Step 1: 写失败的有界与实时边界测试**

- `testOverflowFailsInsteadOfDropping`：第 5 个未消费 converted chunk 产生 `AudioBackpressure`，不静默丢包。
- `testRealtimeCallbackOnlyWritesRing`：fake converter/ASR 计数在 callback 中均为 0。
- `testConversionProduces16kMonoFloat32`：48 kHz stereo fixture 转成规定格式。
- `testAudioSegmentCanOnlyBeConsumedOnce`：首次 consume 取得 buffer，第二次返回 nil。
- `testStopDrainsAcceptedAudioBeforeClosing`：已入队尾包在 stop 后交付。
- `testCancelDiscardsOldTakeAndReleasesGraph`：新 take 收不到旧 chunk。
- `testInputRouteChangeStopsTake`：默认输入设备断开/切换时当前 take 明确停止，不静默继续。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter BoundedAudioChannelTests`

Run: `cd apple/macos && swift test --filter AudioCaptureTests`

Expected: FAIL，因为实现不存在。

- [ ] **Step 3: 实现预分配 ring、worker 和有界 channel**

`AVAudioEngine.installTap` callback 只写预分配 ring；普通 worker 读 ring 并用 `AVAudioConverter` 转 16 kHz/mono/Float32。channel 满时发错误并停止当前 take；stop 与 cancel 的 drain/discard 语义分开。SpeechAnalyzer 只存在于 Task 6。

- [ ] **Step 4: 运行线 2 测试**

Run: `cd apple/macos && swift test --filter BoundedAudioChannelTests`

Run: `cd apple/macos && swift test --filter AudioCaptureTests`

Expected: PASS。

- [ ] **Step 5: 提交线 2 采音任务**

```bash
git add apple/macos/Sources/LingxiVoiceHost/Audio* apple/macos/Sources/LingxiVoiceHost/BoundedAudioChannel.swift apple/macos/Tests/LingxiVoiceHostTests
git commit -m "feat(voice): add bounded audio capture pipeline"
```

---

### Task 6: 完全离线 Apple Speech Provider（线 2）

**Files:**
- Create: `apple/macos/Sources/LingxiVoiceHost/AppleSpeechProvider.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/SpeechRecognitionBackend.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/SpeechModelController.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/AppleSpeechProviderTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/SpeechModelControllerTests.swift`

**Interfaces:**
- Consumes: Task 1 `SpeechProvider`、Task 5 `AudioCapturing` 输出。
- Produces: `AppleSpeechProvider`、可 fake 的 `SpeechRecognitionBackend`；take-level final 只在 finalize + drain 后发出。

- [ ] **Step 1: 写失败 Provider 测试**

- `testUnsupportedLocaleRequiresExplicitSelection`：不自动降级到 en-US/zh-CN。
- `testSupportedLocaleUsesCanonicalIdentifier`：等价 Locale 归一化后创建 transcriber。
- `testMissingModelDownloadsWithoutCloudASR`：只调用 AssetInventory，不创建云 provider。
- `testPreviewStableAndMultipleFinalSegmentsAggregate`：两个 `isFinal` segment 不提前结束 take，文本顺序正确。
- `testSilentInputDoesNotInventFinalText`：无识别文本时 final 为空且不产生伪文本。
- `testStopFinalizesAndDrainsTailResults`：最后一个结果先于 take-level final。
- `testCancelAndPrepareRaceIsWonByCancel`：cancel 后 readiness/result 均不发布。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter AppleSpeechProviderTests`

Expected: FAIL，因为 provider/backend 不存在。

- [ ] **Step 3: 实现 Apple backend 与聚合状态**

使用 `SpeechTranscriber(locale:preset: .progressiveTranscription)`、`SpeechAnalyzer`、`AssetInventory`。segment-level `isFinal` 只更新聚合状态；`finalizeAndFinishThroughEndOfInput()` + results drain 后才发 `.final`。取消走 `cancelAndFinishNow()`。不以固定字符串次数伪造 stable；无法证明稳定时只发 preview。

- [ ] **Step 4: 运行 Provider 和音频测试**

Run: `cd apple/macos && swift test --filter AppleSpeechProviderTests`

Run: `cd apple/macos && swift test --filter SpeechModelControllerTests`

Run: `cd apple/macos && swift test --filter AudioCaptureTests`

Expected: PASS。

- [ ] **Step 5: 提交并合并线 2**

```bash
git add apple/macos/Sources/LingxiVoiceHost apple/macos/Tests/LingxiVoiceHostTests
git commit -m "feat(voice): add offline Apple Speech provider"
# 在 /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-native-host 中执行：
git merge --ff-only voice-audio-provider
```

Expected: 两线无文件冲突；`voice-native-host` 同时包含 Tasks 1–6。

---

### Task 7: VoiceHost 会话、效果与单次发布编排

**Files:**
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceHost.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceSessionState.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceEffectExecutor.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/FoundationVoiceRefinementProvider.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceHostTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceEffectExecutorTests.swift`

**Interfaces:**
- Consumes: Tasks 1–6 的 bridge、capture、provider、environment/output、clock。
- Produces: `@MainActor final class VoiceHost`：`start()`、`stop()`、`cancel()`、`state: VoiceHostState`。

- [ ] **Step 1: 写失败会话测试**

- `testNormalRawFinalPublishesOnce`：refinement 关闭时 raw final 一次 accepted。
- `testAutomaticRefinementPublishesOnlyRefined`：Final 后自动请求 Track C，raw 未提前插入。
- `testRefinementFailureAndTimeoutPublishRawFinal`：两条路径均只输出一次。
- `testFinalizingTimeoutUsesLatestFullHypothesisThenCommitted`：覆盖两级 fallback 和空文本。
- `testEmptyFinalDoesNotPublish`。
- `testCancelAtEveryStageInvalidatesLateCallbacks`：Preparing、Capturing、Finalizing、AwaitingRefinement、Publishing 逐阶段参数化。
- `testOldTakeCannotPublishAfterRapidRestart`：old preview/final/refine 全部丢弃。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter VoiceHostTests`

Expected: FAIL，因为 VoiceHost 不存在。

- [ ] **Step 3: 实现唯一状态机与效果执行器**

VoiceHost 是 UI 和输出唯一发布者；内部状态类型命名为 `VoiceSessionState`，避免与 InputController 已有 `VoiceSession` 冲突。所有输入先校验 session/take/generation；计时器使用 VoiceClock，ProviderRequest 由 VoiceEffectExecutor 执行并回传 request identity。Final 后按设置自动精炼或 raw 发布；所有失败走同一 fallback/terminal 路径。

`FoundationVoiceRefinementProvider` 直接使用 FoundationModels 实现 Task 1 `VoiceRefining`，不依赖 AIProvider 或 CloudAI，不传云端，不发送原始音频。

- [ ] **Step 4: 运行会话和效果测试**

Run: `cd apple/macos && swift test --filter VoiceHostTests`

Run: `cd apple/macos && swift test --filter VoiceEffectExecutorTests`

Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add apple/macos/Sources/LingxiVoiceHost apple/macos/Tests/LingxiVoiceHostTests
git commit -m "feat(voice): orchestrate isolated voice sessions"
```

---

### Task 8: 可插拔 IMK 环境与输出适配器（线 2）

**Files:**
- Modify: `apple/macos/Package.swift`
- Create: `apple/macos/Sources/LingxiVoiceIMK/IMKVoiceEnvironment.swift`
- Create: `apple/macos/Sources/LingxiVoiceIMK/IMKVoiceTextOutput.swift`
- Create: `apple/macos/Tests/LingxiVoiceIMKTests/IMKVoiceEnvironmentTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceIMKTests/IMKVoiceTextOutputTests.swift`

**Interfaces:**
- Consumes: Task 1 `VoiceEnvironment`、`VoiceTextOutput`、`VoiceTargetToken`。
- Produces: 独立 `LingxiVoiceIMK` target，只依赖 `LingxiVoiceHost` 和系统框架；供 Task 9 composition root 注入。

- [ ] **Step 1: 写失败适配器测试**

- `testSecureInputRejectsStart`。
- `testSecureInputDuringTakeCancels`：录制或发布前变为 secure input 时取消。
- `testTargetChangeCancelsWithoutRebinding`：A→B→A 也不恢复旧 take。
- `testVoidInsertionReturnsAcceptedWithoutReadbackClaim`。
- `testAmbiguousInsertionIsNotRetried`：调用一次后即使无法确认也不重复 insertText。
- `testAdapterDoesNotCallL1CommitCandidateOrLearning`：fake L1 计数恒为 0。
- `testPermissionRevocationBecomesFailed`：denied/restricted/revoked 均不启动采音。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter LingxiVoiceIMKTests`

Expected: FAIL，因为 target 不存在。

- [ ] **Step 3: 实现薄适配器**

`IMKVoiceEnvironment` 负责权限查询/请求、secure-input、start 时绑定 VoiceTargetToken；`IMKVoiceTextOutput` 只调用当前 client 的文本插入能力并映射 accepted/failed。不得 import 或调用 L1 commit、候选、中文学习、L3 或键盘 AI。

- [ ] **Step 4: 运行适配器测试**

Run: `cd apple/macos && swift test --filter LingxiVoiceIMKTests`

Expected: PASS。

- [ ] **Step 5: 提交并合并线 2**

```bash
git add apple/macos/Package.swift apple/macos/Sources/LingxiVoiceIMK apple/macos/Tests/LingxiVoiceIMKTests
git commit -m "feat(voice): add pluggable IMK output adapter"
# 在 /Volumes/TBU/Workspace/Lingxi/.worktrees/voice-native-host 中执行：
git merge --ff-only voice-audio-provider
```

---

### Task 9: 独立面板、设置与 Lingxi 应用壳连线

**Files:**
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceOverlayController.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsStore.swift`
- Create: `apple/macos/Sources/LingxiVoiceHost/VoiceSettingsView.swift`
- Modify: `apple/macos/Sources/InputController/InputController.swift`
- Modify: `apple/macos/Sources/InputController/InputMethodServer.swift`
- Modify: `apple/macos/Sources/MacInputMethodApp/Info.plist`
- Modify: `apple/macos/Package.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceOverlayTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift`
- Create: `apple/macos/Tests/VoiceHostWiringTests/VoiceHostWiringTests.swift`

**Interfaces:**
- Consumes: Task 7 VoiceHost、Task 8 IMK adapters。
- Produces: 用户可启动/停止/取消语音、选择 supported Locale、开关本地精炼的完整 Lingxi 功能。

- [ ] **Step 1: 写失败 UI/权限/连线测试**

- `testOverlayShowsOnlyReplaceablePreview`：preview 不触发最终输出。
- `testStopCancelAndFailureUseDisplayMetadata`：Fail 不直接覆盖最后 raw 文本。
- `testPermissionDeniedIsRecoverableFailure`：提供系统设置行动，可重新授权后新 take。
- `testSettingsPersistCanonicalLocaleAndRefinementOnly`：不读写键盘配置。
- `testLanguageListDistinguishesInstalledAndDownloadable`：只展示 supported Locales，并明确模型状态。
- `testDeactivateCancelsVoiceWithoutTouchingL1`。
- `testVoiceMenuDoesNotDependOnKeyboardInputMode`：英文/中文/双拼模式行为相同。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd apple/macos && swift test --filter VoiceOverlayTests`

Run: `cd apple/macos && swift test --filter VoiceHostWiringTests`

Expected: FAIL，因为面板/设置/连线尚未实现。

- [ ] **Step 3: 实现 UI 和 composition root**

面板提供 Start/Stop/Cancel、Preparing/Recording/Finalizing/Error、preview 和模型下载状态。设置只保存语音 Locale/refinement。Info.plist 增加麦克风与实际要求的 Speech recognition 用途说明。InputController/InputMethodServer 仅创建、注入、菜单和 deactivate cancel，不增加 L1 状态。

- [ ] **Step 4: 运行语音与键盘回归测试**

Run: `cd apple/macos && swift test --filter LingxiVoiceHostTests`

Run: `cd apple/macos && swift test --filter LingxiVoiceIMKTests`

Run: `cd apple/macos && swift test --filter VoiceHostWiringTests`

Run: `cd apple/macos && swift test --filter FrameGateTests`

Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add apple/macos
git commit -m "feat(voice): wire standalone dictation experience"
```

---

### Task 10: 集成、replay、性能与全量验收

**Files:**
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoiceReplayTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/VoicePerformanceTests.swift`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/Fixtures/README.md`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/Fixtures/zh-CN.wav`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/Fixtures/en-US.wav`
- Create: `apple/macos/Tests/LingxiVoiceHostTests/Fixtures/fr-FR.wav`
- Create: `docs/voice-input.md`
- Modify: `docs/superpowers/specs/2026-10-31-independent-voice-host-design.md`（只更新实现状态/实测记录，不改已批准语义）

**Interfaces:**
- Consumes: Tasks 1–9 完整链路。
- Produces: 可重复的离线 replay、实测性能记录、用户文档和最终验证证据。

- [ ] **Step 1: 添加失败的端到端 replay 测试**

固定音频至少覆盖中文、英文和一种非中英 Locale。测试完整 start→preview/stable→final→accepted、cancel→不输出、stop→drain、old take 隔离。真实 Apple 模型测试用 `LINGXI_VOICE_LIVE_TEST=1` opt-in；默认 CI 使用 fake backend，不因本机模型/权限缺失而假报通过。

- [ ] **Step 2: 运行 replay 并修通集成问题**

Run: `cd apple/macos && swift test --filter VoiceReplayTests`

Expected: 默认 fake replay PASS；opt-in 真机测试单独记录实际环境，不混入单元结果。

- [ ] **Step 3: 添加性能与资源测试**

`VoicePerformanceTests` 测量 preview→UI、Final→raw、refine fallback、start cold/hot、重复 20 次后音频/识别对象是否释放。输出 P50/P95/P99、样本数、机型和 macOS 版本；指标不足时只报告，不改写成已达标。

- [ ] **Step 4: 运行完整 Rust 验证**

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo fmt --all --check`

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo clippy --workspace --all-targets --all-features -- -D warnings`

Run: `cd core && bash /tmp/lingxi-cargo-guard.sh cargo test --workspace`

Expected: 全部 PASS。

- [ ] **Step 5: 运行完整 Swift 与打包验证**

Run: `cd apple/macos && swift test`

Run: `cd apple/macos && bash Scripts/build-input-method.sh`

Expected: 全部 PASS，bundle 含语音权限说明且既有键盘功能不回归。

- [ ] **Step 6: 独立 review 与熵减检查**

安排未参与实现的 reviewer 检查完整 diff：会话身份、迟到回调、音频实时边界、背压、输出一次、权限、语言无关和键盘隔离。运行 `rg` 确认无 Voice Track B、无云端 ASR、无 LingxiVoiceHost→InputController/AIHostBridge/RustHostBridge 依赖、无已删除死代码残留；修复所有阻断发现后重跑受影响测试。

- [ ] **Step 7: 文档与最终提交**

`docs/voice-input.md` 写明离线模型、权限、Locale、精炼、隐私、当前 IMK 输出 accepted 语义和未来独立 App 边界。提交：

```bash
git add core apple/macos docs
git commit -m "test(voice): verify offline dictation pipeline"
```
