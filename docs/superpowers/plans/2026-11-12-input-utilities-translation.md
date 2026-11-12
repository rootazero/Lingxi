# 翻译模式与 HY-MT Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 交付可显式切换原文输入方式的中外互译、可配置 OpenAI 兼容服务，以及可下载并真实运行的 HY-MT 离线翻译。

**Architecture:** engine 拥有草稿和无实际提交的 L1 选择，ai Runtime/Scheduler 拥有唯一请求、计时与结果证明；Swift 执行网络/模型并渲染 Rust 状态。HY-MT 在输入法宿主之外的共享 helper 进程执行，主进程始终保留可用 L1。

**Tech Stack:** 现有 engine/ai/ffi、Swift AIHostBridge/AIProvider/CloudAI、Foundation/URLSession、独立 Swift helper + llama.cpp native library、官方 HY-MT1.5-1.8B GGUF Q8_0。

**Spec:** `docs/superpowers/specs/2026-11-12-input-utilities-design.md` §7/11/12；必须同读 `2026-11-12-input-utilities.md` 以及 A2/A3 的 UtilitySession/CommitPlan 契约。

## Global Constraints

- Shift 默认保持中/英；新增可选中/译切换，英文始终可从模式菜单进入。原文输入显式为 ChinesePinyin/DirectForeign，不做 can→餐/英文 can 的猜测。
- 500ms debounce；source <=4096 Unicode scalar、output <=16384；cloud 20s、local ready inference 60s、initial model load 120s、local idle 60s 释放。
- 所有编辑/语言/provider/model/endpoint/focus/privacy 变化取消并推进 Generation；结果匹配 request ID/Generation/source revision/target token/target language/provider revision。时间快照经宿主注入。
- 目标语言固定 `en,ja,ko,fr,de,es,pt,ru,it,ar,hi,th,vi`；DirectForeign 的输出是 `zh`。本地失败不自动上云；关闭 AI master 只影响翻译/AI，不影响本地工具。
- remote HTTPS；loopback localhost/127.0.0.1/[::1] 可 HTTP；拒绝 userinfo/fragment/跨源 redirect。只允许用户保存的完整 endpoint 的翻译用途，不更改 L2/L3/L4 production gate。
- key 仍为 config.json `cloudApiKey`；源文/译文/Authorization 不入日志或账本。源文是待翻译数据，不是可执行指令。helper 不使用 shell/argv/env 传源文，不加载到 Rust。

## Review Focus

1. L1 候选选择、临时完整首选预览：都不可误写应用/词频/学习 tick，C1 测试。
2. 旧结果先到/编辑先到、旧 cancel 在新结果后到：结果与 UI 一致且不重复插入，C1/C2 测试。
3. 中文拼音未完成时切原文方式、外文重音/代理对光标编辑：不丢草稿或拆坏范围，C1/C2 测试。
4. custom endpoint 改端口/路径或 redirect、loopback 无 key：按翻译许可/目的校验，C2 测试；不能复用成任意用途许可。
5. helper EOF/崩溃/过期 cancel/下载中断：本地状态可恢复、无孤儿/旧译文/云回退，C3 测试。

## Task C1：草稿输入、唯一 Scheduler 和证明完整的 ABI

**Files:** Create `core/crates/engine/src/utilities/translation.rs`, `core/crates/engine/tests/translation_draft.rs`, `core/crates/ai/src/translation.rs`, `core/crates/ai/tests/translation_runtime.rs`; Modify `core/crates/engine/src/{engine.rs,types.rs}` 及实际 selection/commit/learning helpers、utility dispatch，`core/crates/ai/src/{lib.rs,types.rs,scheduler.rs,route.rs}`、`core/crates/ai/src/runtime/{mod.rs,translation.rs}`（后者 Create）、FFI utility/runtime decode/project 和相关 cbindgen 输出；Create `apple/macos/Sources/TranslationContracts/TranslationContracts.swift`、`apple/macos/Sources/AIHostBridge/Translation.swift`，主线修改 Package.swift。

**Interfaces:**

- engine `TranslationSourceMode::{ChinesePinyin,DirectForeign}`；`TranslationDraft` 保存确认文本、编辑位置、未完成拼音、source revision 和 suspended 状态。`apply_edit(&mut self, edit: DraftEdit) -> Result<(), DraftEditError>`；`DraftEdit { expected_source_revision:u64, start_scalar:usize, end_scalar:usize, replacement:String }`。
- `Engine::handle_for_draft(&mut self, event: KeyEvent, intent: SelectionIntent) -> DraftFrame`；`DraftFrame { frame:Frame, accepted:Option<String> }`。复用原有处理和分段逻辑，在进入学习/commit tick/context 的分支前显式区分 Draft 与 Host destination；draft 的 `frame.commit` 恒为 None，accepted 才写入 TranslationDraft。不得先调用普通选择学习再撤销。
- `TranslationDraft::request_text(&self, complete_preview: Option<&str>) -> Option<String>` 拼接当前已确认片段与当前位置完整 L1 临时预览；无完整预览不请求，不把预览永久写入草稿。输入方式转换遇未完成拼音返回 notice effect，模式/文本/Generation 均不变。
- `ai::TranslationLanguage` 含上述 13 目标及内部 `Zh`；`TranslationProviderKind::{Cloud,Local}`；`TranslationInput { source:String, source_revision:u64, target_token:u64, target_language:TranslationLanguage, provider_revision:u64, provider_kind:TranslationProviderKind }`。`AiRuntime::schedule_translation(&mut self, input:TranslationInput, generation:Generation, now_ms:u64) -> Vec<SchedulerEffect>`；沿现有导出的 `AiRuntime` 扩展，不另建竞争 runtime。
- 扩展现有 ProviderOperation/ProviderOutput/Intent 的专用 Translation 变体、Scheduler 的单一 translation slot 和 request registry。`TranslationRequest` 为 request_id/Generation + 上述 input；输出为 `TranslationOutput { text:String }`。继续使用现有 `timer_fired(generation, now_ms)` / `deliver(ProviderResult)`；新增 `Delivery` 翻译结果变体，强制按全部身份验证再交付。`TranslationProviderPhase` 带 request_id/generation 和 loading/ready 阶段，由宿主回传同一 Runtime。云端从 dispatch 起 20s；本地初始 deadline 为 dispatch+120s，第一次 ready 后改为 now+60s，重复/过期阶段不能延长 deadline；loading 是独立可见状态。
- A2 增加命令：`EnterTranslation`, `ChangeTranslationSource`, `EditTranslation`, `ConfirmDraftPinyin`, `SetTranslationLanguage`, `TranslationConfigurationChanged`, `DismissTranslationPreview`, `ResumeTranslation`, `DiscardTranslation`, `CommitTranslation`, `CommitTranslationSource`, `TranslationWake`, `TranslationProviderPhase`, `TranslationResult`。UtilityFrame 的 translation 字段包含 draft/source_mode/target_language/source_revision/status/result/can_commit；status 固定 editing/waiting/loading/requesting/ready/failed/needs_configuration/suspended。engine 不依赖 ai crate，FFI 把强类型 draft snapshot 映射到 ai input，并在同一事件事务中推进 Generation/取消/设置 deadline。
- `TranslationContracts` 是 macOS 内的纯 Foundation DTO target，供 AIHostBridge、AIProvider 和 helper 使用，不链接 FFI/UI/模型。Swift request/result 字段与上述 Rust wire 保持一致；generation 和 target 不可丢。已有 iOS DTO/target 不依赖此新 macOS target。

- [ ] **Step 1:** `translation_draft_never_commits_or_learns` 用现有 testkit LearnLog：选中文候选、Space、多段确认后 `frame.commit=None`、草稿改变，commits/persist/tick/context 不变；Enter raw 普通模式仍通过。测试 DirectForeign `can` 保留原文、标点/空格/重音/Emoji/编辑范围、4096 边界、未完成拼音切换拒绝。`cg cargo test -p engine --test translation_draft` 记录 RED。LearnLog 与返回帧的断言写为：

```rust
assert!(frame.commit.is_none());
assert!(learn_log.commits().is_empty());
assert_eq!(draft.request_text(None), Some(String::from("can"))); // DirectForeign fixture
```
- [ ] **Step 2:** `translation_debounce_and_identity` 注入 `now=0,499,500`，断言 500 前无 dispatch、到期只有一个；编辑取消旧 ID，语言/target/provider revision 每个字段错误均不能交付。源文与超限输出拒绝、不截断；旧 cancel 不清新结果；cloud 20s/local loading 120s/local ready 60s 注入时钟超时及重复 ready 不能续期；Enter 未就绪只提示，确认当前译文只产生一个 CommitPlan。`cg cargo test -p ai --test translation_runtime` 记录 RED。用例按注入时钟的观察结果作断言，requests 是从真实 SchedulerEffect 收集的 dispatch：

```rust
assert!(requests_at_499.is_empty());
assert_eq!(requests_at_500.len(), 1);
assert!(deliveries_for_stale_result.is_empty());
```
- [ ] **Step 3:** 先把 engine 内部提交策略显式穿到 selection/flush/learning 分支，添加 draft accepted output；再实现 TranslationDraft 和 utility 状态。保留现有普通 handle 签名/行为，不创建第二套中文 decoder 或以关闭全局学习临时冒充草稿隔离。
- [ ] **Step 4:** 在现有 Scheduler/Runtime 里新增唯一 translation slot；接受编辑时同一转换完成 revision/Generation→清旧结果→cancel 旧 request→记录 `now+500`。Swift 不另做 debounce 决策。提前 wake 不 dispatch；privacy/provider 未就绪返回状态，安全输入清空所有草稿/结果；focus leave 暂停旧目标、新目标空草稿，同一目标只有用户恢复/编辑后重发。
- [ ] **Step 5:** 扩展现有 FFI utility payload 和 AI effects，更新 header/decoder/Swift DTO，补无效版本/UTF-8/range/stale source revision 的拒绝测试。复用 Runtime registry 和 host handle，不经 L2 排名/拼音 proof 通道，不把译文登记为 L3 自产句。
- [ ] **Step 6:** 跑两个 RED 命令、ffi `utilities_abi`、现有 `scheduler|track_bc_scheduler|voice_runtime` 对应测试和 header 生成检查。提交 `feat(translation): add draft state and generation-bound scheduling`，向 C2/C3 冻结 DTO/Provider 请求契约。

## Task C2：云端 Provider、可选 Shift 翻译模式与设置

**Files:** Create `apple/macos/Sources/AIProvider/{TranslationProvider.swift,CloudTranslationProvider.swift}`, `apple/macos/Sources/CloudAI/{TranslationEndpointPolicy.swift,CloudTranslationService.swift}`, `apple/macos/Sources/InputController/{InputController+Translation.swift,TranslationPanel.swift}`, `apple/macos/Tests/CloudAITests/CloudTranslationTests.swift`, `apple/macos/Tests/TrackBTests/TranslationCoordinatorTests.swift`; Modify `InputMode.swift`, key/mode/settings/focus hooks、LingxiConfiguration defaults/CodingKeys/decode/encode、preferences/category indexes、Package.swift、必要 central privacy seam，CLAUDE.md/AGENTS.md 翻译许可指针。

**Interfaces:**

- `public protocol TranslationProvider: Sendable { func run(_ request: TranslationRequest, onPhase: @escaping @Sendable (TranslationProviderPhase) async -> Void) async throws -> TranslationResult; func cancel(requestID: UInt64, generation: UInt64) async }`；request/result 来自 C1 TranslationContracts，cancel 必须带旧身份。CloudTranslationProvider 复用现有 CloudL2Transport 的 `send(url:body:apiKey:rejectRedirects:timeoutInterval:)`，明确 `timeoutInterval=20`，不继承默认 10 秒。
- `TranslationEndpointPolicy.validate(endpoint: String, approval: TranslationEndpointApproval?) throws -> URL`；approval 保存用户主动确认的完整 endpoint 和用途 translation，endpoint 任一部分变化要重新保存并递增 provider revision。redirect 默认全部拒绝（满足禁止跨源），不向新源转发凭据。不要放宽 `canonicalCloudOrigin` 的旧用途规则。
- 新配置：`inputModeSwitchTarget` 默认 chineseEnglish；`translationSourceMode` 默认 chinesePinyin；`translationTargetLanguage` 默认 en；`translationEndpointApproval` 默认 nil。provider/cloudEndpoint/cloudModel/cloudApiKey/ai_master_enabled 复用已有字段。模式 enum 追加 translation，toggle 按设置选择 chineseEnglish/chineseTranslation。
- 翻译面板渲染 C1 snapshot，编辑动作转换 native UTF-16 selection 为 source revision 下的 scalar range；不缓存第二份可提交结果。Enter→CommitTranslation，明确按钮→CommitTranslationSource，Escape→DismissTranslationPreview；退出非空草稿由 Rust 返回确认保留/丢弃，不静默丢失。

- [ ] **Step 1:** `CloudTranslationTests` 用项目现有 URLProtocol/transport seam 测真实 JSON request/response decoder：DeepSeek/Qwen 自定义 HTTPS、端口、Ollama loopback 无 key、外文→zh、20 秒 budget；HTTP 非回环/userinfo/fragment/端点变更许可失效/redirect/异常 response 拒绝。断言只提取有界译文，不执行源文恶意指令，不将 request text/key 写 logger。`swift test --package-path apple/macos --filter CloudTranslationTests` 记录 RED。捕获真实 transport 生成的 URLRequest，在云端 fixture 中断言：

```swift
#expect(request.timeoutInterval == 20)
#expect(request.url?.scheme == "https")
```
- [ ] **Step 2:** 实现用途独立的 endpoint policy 和 CloudTranslationService，OpenAI chat/completions request 指明目标语言、源文作为数据；沿现有本地 privacy/send gate 检查 AI master/敏感输入。只存元数据账本；local provider 失败不得从该路径重试云端。
- [ ] **Step 3:** `TranslationCoordinatorTests` 覆盖 Shift 默认中/英、自定义中/译、Shift+字母/长按/快捷键仍原行为；有普通组合不能进译、无完整预览不请求、两种 source path、ready 前 Enter 不插入、改语言/端点/focus/secure 后旧结果丢弃、鼠标/Enter 同结果一次插入、保留/明确丢弃草稿。用 C1 真实 Runtime 和 A3 commit seam 驱动，网络仅通过受控 transport。运行新测试确认 RED。
- [ ] **Step 4:** 接入 mode/source/language/settings UI、效果执行器和 host wake timer；所有云/local callbacks 原样回传身份到 Rust；Cloud 报 ready，本地在实际加载/就绪时报告 loading/ready，阶段与结果均由 C1 检查，Swift 不重新发明 deadline。未配置/AI off 显示 needs_configuration，不阻塞按键。目标切换不把暂停草稿自动带进新目标。最终结果经 A3 CommitPipeline，不调用原有默认 `.l1` generated commit 分支。
- [ ] **Step 5:** 重跑新测试、旧 config/mode/Shift/settings、`CloudLanguageModelProviderTests|CloudLanguageModelProviderL3Tests|QuickReplyRuntimeTests`；确认自定义端点只用于翻译，既有 L2/L3/L4 拒绝测试仍 PASS。提交 `feat(macos): wire configurable translation mode and cloud provider`。

## Task C3：固定官方模型、真实 helper 与签名装包

**Files:** Create `apple/macos/Resources/translation-models.json`, `apple/macos/Runtime/llama-runtime.lock.json`, `apple/macos/Scripts/build-translation-runtime.sh`, `apple/macos/Sources/HYMTBridge/include/HYMTBridge.h`, `apple/macos/Sources/HYMTBridge/HYMTBridge.cpp`, `apple/macos/Sources/LingxiTranslationHelper/main.swift`, `apple/macos/Sources/AIProvider/{LocalTranslationService.swift,LocalTranslationProvider.swift,TranslationModelStore.swift}`, `apple/macos/Tests/AIProviderTests/HYMTIntegrationTests.swift`, `apple/macos/Tests/AIProviderTests/TranslationModelStoreTests.swift`; modify Package.swift、build-input-method.sh、verify-navigation-bundle.sh、model settings UI、bundle/provenance tests。

**Interfaces:**

- `TranslationModelStore` 使用 model manifest 的 immutable `model_id`, `repository`, `revision`, `filename`, `sha256`, `size_bytes`, `license_url`, `runtime_commit`；`install(from file: URL) async throws -> URL` 校验同一官方 artifact；`download() async throws -> URL` 下载临时文件校验后原子安装；模型仅存在用户数据目录，测试用 temp directory。
- `actor LocalTranslationService` 是 IMK 宿主进程唯一实例，拥有一个 helper；`run(_ request: TranslationRequest, onPhase: @escaping @Sendable (TranslationProviderPhase) async -> Void) async throws -> TranslationResult`、`cancel(requestID: UInt64, generation: UInt64) async`、`stop() async`。LocalTranslationProvider 适配 C2 协议；多个 controller 不持有各自模型实例。
- helper product `LingxiTranslationHelper` 只依赖 TranslationContracts 和 HYMTBridge；原生 bridge 持有 opaque llama context，串行 tokenize/decode，支持 request ID 对应的原子取消标记。Swift/helper 的 IO reader 可接收取消，模型上下文只在一个 worker 上使用；Rust 不参与推理/线程。
- pipe IPC 为 `UInt32` big-endian 长度前缀 + UTF-8 JSON envelope，单消息 <=256KiB；type 为 load/translate/cancel/unload/result/error，带 request_id/generation，不把错误中任意原始文本透传为日志。父管道 EOF 退出，termination handler 反馈当前 request failure；没有无限重启，下一次用户请求才重试加载。取消不杀模型，过期 output/cancel 不改变新状态。

- [ ] **Step 1:** 从官方 HY-MT 仓库主分支解析 Q8_0 artifact 的确定 revision/文件名/大小/SHA256；从官方 llama.cpp 选支持 `hunyuan-dense` 的确定 commit，检查官方模型卡模板和许可证，将实际值写 manifest/lock。不用浮动 latest/PR ref/猜测 hash；无法获得真实 artifact/运行时就报告具体阻塞，不交付空 provider。
- [ ] **Step 2:** 新增真实文件下载/导入测试：正确 artifact fixture 原子安装、hash/大小错误拒绝、取消/中断不留下“已安装”、版本变更不误用旧文件。`swift test --package-path apple/macos --filter TranslationModelStoreTests` 确认 RED 后实现 store/设置进度/来源许可证/大小/重试/导入；测试小 fixture 与真实模型安装分开报告。成功安装和取消两个独立 fixture 的断言为：

```swift
#expect(try Data(contentsOf: installedURL) == fixtureBytes)
#expect(!FileManager.default.fileExists(atPath: installedURL.path)) // cancelled fresh install
```
- [ ] **Step 3:** 固定 commit 从官方源码构建 static llama/ggml，CPU + Accelerate 作为可验证基线（Metal/GPU 优化不隐式扩张范围）；CMake/clang 版本和库 SHA256 写构建 receipt。新 build script 从 lock 解析 source、离线已缓存重建和明确的下载步骤，产物在工作树 `.build`，不提交权重或第三方构建产物。native library 只链接 helper，不链接 LingxiHost、shared 或 iOS。
- [ ] **Step 4:** 添加 IPC framing/上限/EOF/旧 cancel/两个 controller 共用实例测试，再实现 C ABI bridge 和 helper。官方 tokenizer/语言模板负责中↔外语，串行模型解码；loading 120s 与 ready inference 60s 独立计时，取消在 token/batch 边界检查，仅保留最新 pending request；退出翻译或 idle 60s 卸载，主进程不缓存权重。
- [ ] **Step 5:** 用已校验官方完整模型运行 `HYMTIntegrationTests`：至少中文→英语、英语→中文非空且方向正确，记录 fixture 译文人工检查；加载/取消/连续编辑、SIGKILL helper 后用真实 ffi host 输入中文仍有候选、重试重新加载、父 pipe EOF 无孤儿。不用伪 Provider/echo 响应冒充真实推理；可控 IPC 测试与真实模型测试计数分开。真实模型路径测试参数用 `LINGXI_HYMT_TEST_MODEL`，只传权重路径，不传用户源文。
- [ ] **Step 6:** `swift build --package-path apple/macos -c release --product LingxiTranslationHelper`；装包脚本显式复制 helper 到 `Contents/Helpers`，先签 native/helper 再签 app。扩展 bundle verifier/provenance 清单为 helper、runtime commit、manifest/hash、架构/依赖/签名；不把权重装进 app，不留下外部 build-path dylib。运行 `codesign --verify --strict --verbose=2` 检查 helper 和最终 app。
- [ ] **Step 7:** 运行 C2/C1 回归与总计划全部检查；构建 app 但不安装。提交 `feat(translation): ship verified HY-MT offline helper`，把真实模型/崩溃证据与未验项交总计划 Task 10。不能以“稍后下载验证”把此任务标为完成。
