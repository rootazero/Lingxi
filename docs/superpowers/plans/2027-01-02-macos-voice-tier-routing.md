# macOS 三档语音输入 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 macOS 上让系统识别、本地小模型和云端识别从设置到上屏完整可用，保留键盘独立性。

**Architecture:** VoicePipeline 按次装配，VoiceHost 复用一条采音和发布链路，Rust 管理会话与期限。仅小模型在独立进程，云端识别在本机完成隐私检查后整段发送。

**Tech Stack:** Swift 6.4、AppKit、Speech、AVFoundation、Rust ai/ffi、sherpa-onnx C API、Swift Testing。

**Spec:** [已批准设计](../specs/2027-01-02-macos-voice-tier-routing-design.md) · 2027-01-02 修订。

## Global Constraints

- 在 `.worktrees/voice-tier-routing` 根目录执行。只提交每项列出的相关文件，逐项 `git diff --check`、检查暂存范围并按路径提交。每次新增判断或改变方案时在设计的取舍表记录替代方案与依据。
- 系统档默认，旧档 2 秒与预览回退保持。新两档仅完整终稿可发布，云端首次松键起总计 20 秒。采音释放保护 2 秒独立计时。取消、失焦、安全状态变化优先，重复结束不延长。
- 本地及系统分别记忆润色，失败保留原文。云端既不展示检查文字也不二次润色。全局 local 禁止任何 AI 外发。所有 AI 经 Scheduler，设备、文件、进程和网络留在平台层，Rust 不持有音频。
- 录音限于内存。固定 16 kHz、单声道 PCM16，云端 50 秒预警，60 秒共 960,000 采样、1,920,000 字节。只在配置完整、已授权且检查通过时外发。禁止转发真人评测库和在日志中输出音频、正文或密钥。
- 先写失败测试，再改产品。下列命令在同一 shell 执行，缓存留在 worktree。测试结束只清理本轮临时目录。Rust 命令始终通过项目锁与内存检查。

```bash
export VROOT="$PWD/.build/voice-tier" CARGO_TARGET_DIR="$PWD/core/target"
mkdir -p "$VROOT"
export TMPDIR="$(mktemp -d "$VROOT/tmp.XXXXXX")" CLANG_MODULE_CACHE_PATH="$VROOT/clang" SWIFTPM_MODULECACHE_OVERRIDE="$VROOT/modules"
export LINGXI_FFI_ARCHIVE="$CARGO_TARGET_DIR/debug/libffi.a"
voice_cargo() { apple/Scripts/cargo-guarded.sh cargo "$@"; }
voice_swift() { swift test --package-path apple/macos --cache-path "$VROOT/cache" --scratch-path "$VROOT/mac" --filter "$1"; }
voice_bridge() { voice_cargo build --locked -p ffi && test -s "$LINGXI_FFI_ARCHIVE"; }
```

## Review Focus

1. 原配置缺字段与新配置损坏要区别处理，后者不得恢复外发（任务 2）。
2. 松键恰好跨越时限或跨会话，旧结果不得触发上屏或释放新录音（任务 1、3）。
3. 助手已就绪后卡住、退出或输出半帧，键盘仍可用，下一次能恢复（任务 4）。
4. 口述分隔数字、尾帧缺口和刚好超过一帧的录音都可能绕过文字检查，拒发时网络字节数为零（任务 6）。
5. 第二个控制器在请求准备和提交之间改地址或撤权，旧授权不能复用，迟到结果不得提交（任务 5、7）。

---

## 文件分工

下文路径以 `R=core/crates`、`M=apple/macos`、`S=apple/shared/Sources/LingxiVoiceContracts`、`H=apple/macos/Sources/LingxiVoiceHost`、`I=apple/macos/Sources/InputController`、`T=apple/macos/Tests` 为前缀。每项列明生产和测试文件，新增文件标 +。沿用现有 SwiftPM 测试目录和各测试文件的夹具，断言中的局部变量在同一测试里由相应夹具产生。

### Task 1: 锁定基线和显式终稿策略

**Files:** R/ai/src/{voice/types.rs,voice/session.rs,runtime/voice.rs,constants.rs}、R/ffi/src/voice_abi.rs、S/{VoiceTypes,VoiceWireCodec}.swift。测试 R/ai/tests/voice_timeout.rs、R/ffi/tests/voice_abi.rs、T/RustVoiceBridgeFFITests/VoiceWireCodecTests.swift。新增 M/Scripts/test-voice-tiers.sh 统一运行基线、定向回归和最终复测。

**Interfaces:** 沿用 `AiRuntime::apply_voice(&mut self, input: VoiceInput) -> VoiceFrame` 和 `lx_voice_process`，新增 Rust `VoicePayload::FinishLocalModel`、`FinishCloud` 及 Swift `.finishLocalModel`、`.finishCloud`，对应 JSON `finish_local_model`、`finish_cloud`。旧 `finish` 不变。

- [ ] 用 `test-voice-tiers.sh baseline` 封装并在产品改动前执行 `voice_bridge && voice_swift 'VoicePerformanceTests|VoiceReplayTests|VoiceHostWiringTests'`，同条件预热一次、实测五次，记录基线到 $VROOT。保存原有终稿时延、峰值内存、CPU 和样本量。记录 9a1ee76e 的生产源代码行数，区分宿主、共享和助手。
- [ ] 写 `cloud_first_finish_owns_deadline`，从现有 repeated_finish 用例构造 rt 与预览，断言 `assert_eq!(wake_info(&rt.apply_voice(voice_input(1,3,100,VoicePayload::FinishCloud))).unwrap().1,20100)`。覆盖再次 finish、到点先到的 final、旧计时器、无终稿和已有预览。小模型到 2100 毫秒失败，系统同一输入保留 preview fallback。逐一验证三个 wire 值和未知类型拒绝。
- [ ] 运行 `voice_cargo test --locked -p ai --test voice_timeout`，确认新增枚举缺失。分别运行 `voice_cargo test --locked -p ffi --test voice_abi` 和 `voice_swift VoiceWireCodecTests` 检查 wire 缺口。
- [ ] 在 apply_finish 将时间和预览回退策略固定到首次结束，溢出使用 saturating_add。所有最终事件在采用前核对截止，旧路径不改。脚本复用上述命令，支持 `baseline`、`test`、`compare`，记录运行环境与实际失败码，不保存正文。
- [ ] 重跑三组并先用 `voice_bridge` 刷新 Swift 链接归档。新增与旧用例全绿。
- [ ] 提交 `feat: 区分语音终稿期限与预览回退`。

### Task 2: 分档配置与向后兼容

**Files:** H/{VoiceTypes,VoiceSettingsStore,VoiceSettingsView}.swift、+H/VoiceRecognitionPlan.swift、T/LingxiVoiceHostTests/VoiceSettingsStoreTests.swift。

**Interfaces:** `VoiceRecognitionMode: String, Codable, Sendable` 三值 system、localModel、cloud。VoiceSettings 追加 recognitionMode、localModelRefinementEnabled、localModelDirectory，保留 refinementEnabled。`VoiceRecognitionPlan.init(settings: VoiceSettings, revision: UInt64)` 生成只读 mode、localeIdentifier、refinementEnabled、localModelDirectory、revision。

- [ ] 写 `oldSettingsPreserveOnlySystemPreference` 与 `modeRoundTrip`。断言 `#expect(plan.mode == .system)`、`#expect(!loaded.localModelRefinementEnabled)`，旧开关为真时系统仍为真。反复切换并重开后两档不同，云端永远 false。未知模式、错误类型与损坏 JSON 必须抛错并关闭外发。
- [ ] `voice_swift VoiceSettingsStoreTests` 应因缺字段失败。
- [ ] 仅缺失字段使用兼容默认值，原子保存，解码失败不得覆盖用户文件。VoiceSettingsView 初始化和 update 均保留完整设置，只规范化语言和已有限制字段。增加 `viewUpdatePreservesModelPreference`，断言 `#expect(view.settings.localModelDirectory == original.localModelDirectory)`。隔离目录与凭据，语音设置中不含密钥。
- [ ] 同命令全绿。
- [ ] 提交 `feat: 按语音识别方式保存润色偏好`。

### Task 3: 按次装配与唯一采音生命周期

**Files:** H/{VoiceHost,VoiceSessionState,VoiceEffectExecutor,AppleSpeechProvider,SpeechProvider,AudioCapture}.swift、I/VoicePipeline.swift、T/LingxiVoiceHostTests/{VoiceHostTests,VoiceEffectExecutorTests,AppleSpeechProviderTests,AudioCaptureTests,VoicePerformanceTests}.swift。

**Interfaces:** Host 接收 `@MainActor (VoiceRecognitionPlan) throws -> any SpeechProvider`。沿用 `prepare(locale:)`、`start(take:locale:audio:)`、`stop(take:)`、`cancel(take:)`。VoiceSessionState 固定 plan，释放操作捕获对应 provider，不读后来选择。

- [ ] 写 `cancelDuringPrepareCannotStartNextTake`、`finishDrainsExactlyOnce` 和 `cloudSkipsRefinerEvenWithOldSwitch`。断言 `#expect(stopCount == 1)`、`#expect(staleCommits.isEmpty)`、`#expect(refinerCalls == 0)`。回放快速切换、重复松键、背压、尾音和 2 秒释放与 20 秒识别并存。
- [ ] `voice_swift 'VoiceHostTests|AppleSpeechProviderTests|AudioCaptureTests|VoiceEffectExecutorTests'` 先确认路由入口缺失或重复停止。
- [ ] Host 先关闭采音生产端再让引擎排空，取消直接丢弃。保留 Apple 背压判断，去除重复 stop，先核对所有调用方再清理忽略的 timeoutMilliseconds 参数。按任务 1 发送结束事件，固定目标、take、generation 和配置版本，拒绝迟到的状态与结果。默认仅装配系统引擎，其余未就绪时明确失败。
- [ ] 重跑上一步和 `voice_swift 'VoiceReplayTests|VoicePerformanceTests|VoiceHostWiringTests'`，通过。
- [ ] 提交 `refactor: 固定每次听写的识别器与采音所有权`。

### Task 4: 小模型独立进程与真实流式推理

**Files:** +M/VoiceHelper/{main.cpp,protocol.h}、+M/Scripts/build-voice-helper.sh、+H/{LocalModelSpeechProvider,VoiceHelperChannel}.swift、H/AudioFormatConverter.swift、+T/LingxiVoiceHostTests/LocalModelSpeechProviderTests.swift、M/Scripts/{build-input-method,verify-navigation-bundle,test-build-install-gates}.sh。

**Interfaces:** `actor LocalModelSpeechProvider: SpeechProvider`，`init(helperURL: URL, modelDirectory: URL)`。进程管道首帧版本 1，长度前缀、消息类型、takeID、载荷。输入 prepare/audio/end/cancel，输出 ready/preview/final/error。每帧先校验长度与会话再分配。

- [ ] 写 `truncatedFrameFailsAndNextTakeRestarts`、`wrongSessionCannotPublish`、`missingModelFailsBeforeMicrophone`，断言 `#expect(restartCount == 1)`、`#expect(captureStarts == 0)`。再验证堵塞、超大包、崩溃和取消后无残留进程。
- [ ] `voice_swift LocalModelSpeechProviderTests` 应缺少适配器。用损坏模型和半帧子进程夹具复现失败。
- [ ] 参考 Linux native.rs 的 Zipformer 文件布局，核实 macOS 支持架构、发布校验和与许可后固定 sherpa-onnx 版本。辅助进程只接收已选择模型路径、语言与 PCM，禁传宿主环境凭据。非阻塞读写，异步预热，单实例空闲回收，限时终止卡住的进程。校验语言与模型文件，模型不入包。按翻译助手流程构建、内层签名、登记产物摘要和复用检查。
- [ ] `bash apple/macos/Scripts/build-voice-helper.sh && voice_swift LocalModelSpeechProviderTests` 通过。用真实中英模型对合成固定音频验证非空终稿、重启与键盘并行，记录冷启动和内存。执行 `bash apple/macos/Scripts/test-build-install-gates.sh`，缺失或替换助手必须拒绝打包。
- [ ] 提交 `feat: 隔离本地流式语音模型与故障恢复`。

### Task 5: 录音独立授权、保存和恢复

**Files:** M/Sources/HostSupport/LingxiConfiguration.swift、+M/Sources/HostSupport/VoiceASRConfiguration.swift、I/{PreferencesWindowController,VoicePipeline}.swift、+I/VoiceASRAdmission.swift、T/VoiceHostWiringTests/VoiceCloudConsentTests.swift、T/CloudAITests/CloudAISettingsStoreTests.swift。

**Interfaces:** `VoiceASRConfiguration: Codable, Equatable, Sendable` 包含 endpoint、model、apiKey、keyTarget、consent。新增可选 `LingxiConfiguration.voiceASR`。`@MainActor VoiceASRAdmission.validate(take: VoiceTake, revision: UInt64) throws -> VoiceASRConfiguration` 复读生效配置，不向宿主传凭据。

- [ ] 写 `textConsentNeverAuthorizesAudio`、`revokeFromSecondController` 和 `failedSaveStaysSuspended`。断言 `#expect(saved.voiceASR?.apiKey == nil)`、`#expect(saved.voiceASR?.consent == nil)`（换地址后）、`#expect(sendCount == 0)`。覆盖只改查询、改模型、暂停重试、恢复期间再改动、全局 local、AI 关、读失败、目标未知。
- [ ] `voice_swift 'VoiceCloudConsentTests|CloudAISettingsStoreTests'` 应缺新配置。
- [ ] 使用独立字段范围 `audio.wav,model,language`、修订 1、规范 origin、完整 target 与同意标记。校验统一地址政策，改目标撤钥撤权，改模型或密钥废止在途请求。复用写入前跨控制器暂停与取消、落盘后复读和显式恢复。保留聊天配置及文字授权，禁止默开 cloud。恢复对话框列出音频去向和授权，禁止展示密钥值。
- [ ] 同命令全绿。
- [ ] 提交 `feat: 独立管理录音外发授权与跨控制器撤销`。

### Task 6: 同段音频隐私检查

**Files:** R/ai/src/privacy.rs、R/ffi/{include/lingxi_voice_ffi.h,src/voice_abi.rs,tests/voice_abi.rs}、M/Sources/RustVoiceBridgeFFI/RustVoiceBridge.swift、+H/{CheckedVoiceAudio,CloudSpeechProvider}.swift、H/{AppleSpeechProvider,AudioFormatConverter}.swift、+T/LingxiVoiceHostTests/CloudSpeechProviderTests.swift。

**Interfaces:** `PrivacyPolicy::allows_voice_audio(text: &str) -> bool` 经新增 `int32_t lx_voice_audio_allowed(const uint8_t *text, uint32_t len)` 暴露，只有 1 允许。Swift `CheckedVoiceAudio` 仅允许在检查文件内初始化，携带 wav: Data 和 language: String?。引擎 `CloudSpeechProvider: SpeechProvider` 依赖 `@Sendable (CheckedVoiceAudio, VoiceTake) async throws -> String`，此任务注入计数替身。

- [ ] 写 `spoken_digits_are_rejected`、`oneFrameOverLimitNeverSends`、`missingTailOrPrivatePreviewNeverPublishes`。断言 `assert!(!PrivacyPolicy::allows_voice_audio("电话一三八 零零一三 八零零零"))`、`#expect(sentBytes == 0)`、`#expect(previews.isEmpty)`。覆盖无声、检查不完整、不支持语言、序号缺口、空指针、无效 UTF-8、邮箱、身份证、50 秒提醒。正常 960000 采样允许一次，960001 拒绝整段。
- [ ] `voice_cargo test --locked -p ai --lib privacy && voice_cargo test --locked -p ffi --test voice_abi` 及 `voice_swift CloudSpeechProviderTests` 分开确认新接口或隐私规则缺失导致测试失败。
- [ ] Rust 对原文、规范化口述数字等变体复用 sanitize_for_cloud，有改动、风险或不确定均拒绝。走现有 ABI 防护。Swift 消费一次采音帧，以同源采样送入本机 Apple 流与有界缓冲，检查已安装语言、静音、完整区间、终稿与丢帧。到上限再来一个采样立即停录。只在完整通过后构造内存 WAV，取消清空，检查文本不进入 Host 预览和日志。
- [ ] 重跑 Rust 两组，执行 `voice_bridge && voice_swift 'CloudSpeechProviderTests|VoiceReplayTests'`，确认拒发零调用、通过一次调用与无临时录音。
- [ ] 提交 `feat: 发送录音前验证整段本机转写和音频完整性`。

### Task 7: 云端转录与真实装配

**Files:** +M/Sources/CloudAI/VoiceASRTransport.swift、M/Sources/CloudAI/CloudTransport.swift、I/{VoicePipeline,VoiceASRAdmission,VoiceRefinementRouter}.swift、+T/CloudAITests/VoiceASRTransportTests.swift、T/VoiceHostWiringTests/{VoiceHostWiringTests,VoiceRefinementRouterTests}.swift。

**Interfaces:** `VoiceASRTransport.transcribe(wav: Data, language: String?, configuration: VoiceASRConfiguration) async throws -> String`。I/VoicePipeline.swift 的 `makeProvider(for plan: VoiceRecognitionPlan) throws -> any SpeechProvider` 绑定任务 3、4、5、6。跨模块只通过公开接口和注入闭包连接，CloudAI 不导入 Host。

- [ ] 写 `authorizedAudioProducesExactlyOneFinal`、`redirectAndLateResponseAreRejected`、`revokeBetweenCheckAndSend`。在 URLProtocol 替身核对 multipart 仅 file/model/可选 language，断言 `#expect(uploadCount == 1 && refinementCount == 0)`、`#expect(commits == ["测试终稿"])`。覆盖非 2xx、空白、格式错、超大响应、失焦、取消、跨控制器改配置，拒绝路径无提交。
- [ ] `voice_swift 'VoiceASRTransportTests|VoiceHostWiringTests|VoiceRefinementRouterTests'` 应暴露未接通的第三档。
- [ ] 复用平台 HTTPS 目标校验和请求取消，以内存 multipart、固定 voice.wav 和禁缓存会话发至已授权完整地址。禁止重定向与自动重试，流式限制响应 1 MiB，只采用非空 JSON text。识别使用现有 Voice 会话和计时调度，文字 AI 沿用 Rust Scheduler，禁止经聊天接口转交音频。发送和采用前复核任务 5 及截止。云端不进入精修。其他两档按快照调用已有精修与本机校验，失败使用原文。
- [ ] 重跑上一步，逐一验证三档与两种润色状态，网络替身核对目的地、调用次数、取消与输出。
- [ ] 提交 `feat: 接通受授权的云端语音转录和三档装配`。

### Task 8: 设置、状态与端到端验收

**Files:** I/{PreferencesWindowController,VoicePipeline}.swift、H/{VoiceSettingsView,VoiceOverlayController}.swift、T/VoiceHostWiringTests/{VoiceHostWiringTests,VoiceCloudConsentTests}.swift、T/LingxiVoiceHostTests/{VoiceOverlayTests,VoiceReplayTests}.swift、M/Scripts/test-voice-tiers.sh、tools/voice-eval/scripts/run-macos.sh、docs/{voice-input,reference/FEATURE_LOCATOR,reference/desktop-preferences,architecture/system-contract,governance/privacy-and-cloud}.md。新增 docs/superpowers/verification/2027-01-02-macos-voice-tier-routing.md。

**Interfaces:** 延续 `VoicePipeline.update(settings: VoiceSettings)`、`PreferencesWindowController.makeVoiceSection() -> NSStackView`。脚本 `bash apple/macos/Scripts/test-voice-tiers.sh compare` 对比任务 1 的同条件基线。

- [ ] 写 `modeControlsFollowEffectiveRoute`、`reopenRetainsIndependentSwitches`、`cloudOverlayShowsStateOnly`。断言 `#expect(!showsRefinementSwitch)`（云端）、`#expect(summary.contains(destination))`（已授权云端文字精修）。覆盖恢复失败、丢失模型、切档时旧状态回调、键盘继续输入。
- [ ] `voice_swift 'VoiceHostWiringTests|VoiceOverlayTests|VoiceCloudConsentTests'` 确认旧设置无法展示路由。
- [ ] 同一语音分区按档展示语种、模型目录、就绪状态、录音与文字目的地、授权与撤销。保持热键、无障碍和语言选择。检查静态引用和动态选择器后清理过期入口。改动后同命令全绿。
- [ ] 执行 `bash apple/macos/Scripts/test-voice-tiers.sh test`，要求依次运行以下各组，失败即返回非零。
- [ ] `voice_cargo fmt --all -- --check`、`voice_cargo test --locked -p ai --tests`、`voice_cargo test --locked -p ffi --test voice_abi`、`voice_bridge && voice_swift 'Voice|Speech|AudioCapture|CloudAI'`、`swift test --package-path apple/shared --scratch-path "$VROOT/shared" --cache-path "$VROOT/cache" --filter Voice` 全绿。
- [ ] 执行 `env -u LINGXI_FFI_ARCHIVE bash apple/macos/Scripts/build-input-method.sh --app-only --manual-dictionaries --allow-dirty --dist "$VROOT/dist"`，核验签名、架构、助手清单和无模型资源，禁止替换用户安装。
- [ ] 在隔离配置启动签名应用，用测试客户端读回三档终稿，检查短按、松键、取消、授权、撤权、失焦、麦克风断开和设置重开。仅在有相应授权时用合成语音验证真实服务。记录每个未具备条件的场景与影响。
- [ ] 以 `bash tools/voice-eval/scripts/run-macos.sh` 在已配置 LINGXI_VOICE_EVAL_DIR 的本地同批真人语料上对比系统和小模型，统计 CER、完全正确句、首预览和终稿 P50/P95。无优于系统的真人证据则标为实验。运行 compare 并列峰值内存、CPU、丢帧和同口径代码净变化。性能下降先定位复测。
- [ ] 复核 `git diff --stat 9a1ee76e`，用 `rg` 逐处检查被移除的旧构造器、开关写回和重复采音释放引用。保留其他平台及所有旧行为回归测试。
- [ ] 将真实结果、未验证项与取舍写入验收记录。校对定位表、桌面偏好适用平台、麦克风权限、双转写器、上传条件、授权及失败恢复。检查相对链接与路径，按代码记录差异。
- [ ] 提交 `feat: 完成三档语音设置与端到端验收记录`。删除本轮测试临时目录并核对 `git status --short`。
