# Cloud L2 Direct BYOK Implementation Plan

> **〔2026-10-18 执行约束（Task 0 文档同步）〕** 不得按旧 rank/reorder/Continuation 步骤执行；相关 L2 步骤已被 `docs/superpowers/specs/2026-10-18-l1-l2-l3-behavior-revision-design.md`（已批准，§16）覆盖，L2 只登记尾槽候选 + 联想。BYOK 的官方 Cloud 分离、Keychain key、`fieldScope`、save-before-publish、物理取消与密钥不落日志等非冲突步骤可在重审后继续。

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 接通本机既有 Keychain 凭据与 OpenAI 兼容接口，让 Cloud L2 在独立授权与现有延迟预算内可手测，失败保持完整 L1。

**Architecture:** Swift-only 增量；独立 BYOK codec/transport/provider，复用既有 dispatcher/router 的唯一 cloud slot。MainActor gatekeeper 只持宿主事实、冻结配置与全 stamp 请求登记；端口先同步登记/撤销，再异步进入 dispatcher。官方短 token transport 保持默认拒绝，不伪造服务证据。

**Tech Stack:** Swift 6 严格并发、Foundation URLSession、Security Keychain、AppKit、现有 Rust FFI archive；无新增第三方依赖。

**Spec:** `docs/superpowers/specs/2026-10-17-cloud-l2-direct-byok-design.md`（完整设计已确认）。状态：**实施计划已确认（2026-10-17 用户“继续”）；按下列任务执行，未通过实际验证的步骤不记完成**。

## Global Constraints

- Worktree `/Volumes/TBU4/Workspace/Lingxi-cloud-l2-impl`，branch `feat/cloud-l2`；保留其它工作，不 merge/push，不全量 git add。
- Rust、Track A、FFI wire 与既有选择/学习不改。引擎 p99 ≤5ms、host AI 增量 p99 ≤1ms 分开验收。
- debounce 100ms、rank 750ms、continuation 750ms、cohort 1600ms；不为冒烟放宽预算，不增第二 Scheduler、不重试或自动切 Local。
- HTTP body/response 各 ≤64 KiB；JSON 深度 ≤8；owned AI Rust/Swift 各 ≤8 MiB，限长不是总峰值证明。
- 仅允许 `https://api.wokey.ai` origin、默认 HTTPS 端口；保留合法 API base path，追加 `/chat/completions`。拒绝 userinfo/query/fragment/redirect。
- Key 仅由现有 `CloudAIKeyProviding.readAPIKey()` 在异步 Provider 准备阶段读取，仅入 Authorization；不放环境变量、URL、正文、仓库、日志或测试诊断。
- 不自动启用 AI/授权；沿用同一个 `L2Consent` 文件与结构，以实际 HTTPS origin 和精确 scope `byok-l2-v1:composition.keys,composition.candidates,context` 区分新许可；旧许可不迁移。
- 无用户文档/历史/剪贴板真实数据上传；真实调用只用合成样例。第三方账户关联与保留风险明确告知，不声称第三方无日志。
- 所有 Cargo 命令（含 fmt）经 `/tmp/lingxi-cargo-dual-wrap.sh`；构建/真实 FM ≥4 GiB 资源门失败即记录受阻，不等待循环、kill 用户程序或降低阈值。
- Swift 命令在 worktree 根，显式 `export LINGXI_FFI_ARCHIVE="$PWD/core/target/release/libffi.a"` 且先 `test -f "$LINGXI_FFI_ARCHIVE"`。
- 中文交流/注释/文档，英文标识符/提交类型；不复制 GPL 代码/词条/固定件。

## Review Focus

1. 旧授权、同 host 但不同 scheme/端口的 origin 都不能意外放行：Task 2/3 固定拒绝测试。
2. Keychain/偏好部分保存失败会使凭据与配置错配：Task 3 验证先关闭 gate，部分失败不发布配置，不伪称跨存储回滚。
3. actor 排队中的旧请求不能在撤权之后重新登记：Task 2/3 验证只允许 MainActor port 登记，adapter 只消费已有登记。
4. 展示 phonetic 不等于剩余原键，尤其双拼/已选前缀：Task 1/2 固定使用 witness，原坐标不转换，非法纠错不拖累合法 rank。
5. HTTP 成功、模型质量与 750ms 产品时限不是同一件事：Task 4 分列结果，不靠放宽预算、mock 或 availability 宣称可用。

## 1. 文件与依赖

| Task | 文件边界 | 产物 |
|---|---|---|
| 1 | 新 `CloudAI/CloudL2BYOKCodec.swift`、`CloudL2BYOKPinyinTable.swift`；`CloudAITests/CloudL2BYOKCodecTests.swift`、`CloudL2BYOKPinyinTableTests.swift` | 请求/响应合同、414 项规范音节表 |
| 2 | 新 `CloudAI/CloudL2BYOKGatekeeper.swift`、`CloudL2BYOKTransport.swift`、`CloudL2BYOKProvider.swift`；对应 CloudAISafetyTests；`apple/macos/Package.swift` 仅补 CloudAI→HostSupport 显式本地依赖 | MainActor gate、物理取消、有界传输、协议实现 |
| 3 | `InputController/TrackBCoordinator.swift` 及必要同模块 extension、`InputController.swift`、`PreferencesWindowController.swift`；HostSupport/L2SettingsStore.swift 仅必要小增量；对应 TrackBTests/HostSupportTests | 真实生命周期、现有 cloud slot、保存/授权/UI 接线 |
| 4 | 新 `CloudAISafetyTests/CloudL2BYOKRealSmokeTests.swift`、`docs/eval/2026-10-17-cloud-l2-byok-validation.md` | 回归、真实合成冒烟、独立审查、安装与分列风险 |

路径均相对 `apple/macos/Sources/` 或 `apple/macos/Tests/`，文档路径相对仓库。Task 1→2→3→4；每个 task 独立测试、独立 review 后提交。不改 `L2ProviderRouter`、不加第三个 slot，不创建第二套许可文件。其它 worker 的 `core/crates/ffi/tests/cloud_l2_end_to_end.rs` 仅保留/独立验收，不混入 BYOK 提交，也不是 Task 1–3 的编译前置。

## 2. 冻结接口

下列是跨任务合同；实现体由任务作者编写，先核对既有 API。若接口必须变化，先回报主流程修计划，不补占位类型或自行改产品行为。

```swift
// Task 1，CloudAI；configuration 不含凭据。
public struct CloudL2BYOKConfiguration: Equatable, Sendable {
    public let endpoint: URL // 合法 API base；origin 由规范化 scheme/host/port 构成
    public let model: String
    public let epoch: UInt64 // endpoint/model/Key 保存变更即推进，checked overflow 关闭 gate
}
public enum CloudL2BYOKCodec {
    public static func encodeRank(_ request: OwnedRankRequestV2,
        configuration: CloudL2BYOKConfiguration) throws -> Data
    public static func encodeContinuation(_ request: OwnedContinuationRequestV2,
        configuration: CloudL2BYOKConfiguration) throws -> Data
    public static func decodeRank(_ data: Data,
        request: OwnedRankRequestV2) throws -> RankWithCorrections
    public static func decodeContinuation(_ data: Data) throws -> String
}
public enum CloudL2BYOKPinyinTable {
    public static func id(forCanonical text: String) -> UInt16?
    public static func text(forID id: UInt16) -> String?
    public static let entries: [String]
}

// Task 2，CloudAI；Facts 只从 MainActor 的宿主镜像产生。
public struct CloudL2BYOKFacts: Equatable, Sendable {
    public let handleEpoch: UInt64
    public let sessionID: UInt64
    public let activationToken: UInt64
    public let clientToken: UInt64
    public let generation: UInt64
    public let inputEpoch: UInt64
    public let compositionRevision: UInt64
    public let contextRevision: UInt64
    public let candidateRevision: UInt64
    public let configRevision: UInt64
    public let capabilityRevision: UInt64
    public let consentRevision: UInt64
    public let active: Bool
    public let targetConfigured: Bool
    public let secureInputActive: Bool
    public let aiEnabled: Bool
    public let mode: L2ProviderMode
    public let origin: String
    public let fieldScope: String
    public let consentGranted: Bool
}
@MainActor public final class CloudL2BYOKGatekeeper {
    public init(nowMs: @escaping @MainActor @Sendable () -> UInt64)
    public func update(facts: CloudL2BYOKFacts,
        configuration: CloudL2BYOKConfiguration?)
    public func register(stamp: AIRequestStamp, config: L2RequestConfigV2,
        deadlineMs: UInt64) -> Bool
    public func configuration(for stamp: AIRequestStamp) -> CloudL2BYOKConfiguration?
    public func resume(_ task: URLSessionDataTask, stamp: AIRequestStamp) -> Bool
    public func complete(stamp: AIRequestStamp) -> Bool
    public func cancel(stamp: AIRequestStamp)
    public func invalidateAll()
    public var pendingCount: Int { get }
}
public actor CloudL2BYOKTransport {
    public init(gatekeeper: CloudL2BYOKGatekeeper,
        configuration: URLSessionConfiguration) // 生产 hardened ephemeral；测试 URLProtocol 注入
    public func send(body: Data, configuration: CloudL2BYOKConfiguration,
        apiKey: String, stamp: AIRequestStamp) async throws -> Data
    public func cancel(_ stamp: AIRequestStamp) async
}
public actor CloudL2BYOKProvider: L2LanguageModelProvider {
    public init(keychain: any CloudAIKeyProviding,
        gatekeeper: CloudL2BYOKGatekeeper, transport: CloudL2BYOKTransport)
    public func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult
    public func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult
    public func cancel(_ stamp: AIRequestStamp) async
}
```

### 宿主接缝裁决（独立审查后补充）

- **Actor 边界：** `TrackBProviderPort` 的四个 closure 类型及对应 init 参数均为 `@MainActor @Sendable`，`dispatching(_:)` 明确标 `@MainActor`。rank/continuation closure 先同步消费已登记请求，再创建 `Task { await dispatcher.submit… }`；cancel/revoke 先同步 gate 撤销再创建异步清账 Task。`Task` 继承创建处 actor 隔离，不是 detached；不得靠 `MainActor.assumeIsolated` 将任意后台调用伪装安全。
- **事实聚合：** InputController 的新 `InputController+BYOK.swift` 负责 MainActor 策略镜像（active/target/secure/开关/许可/origin/configuration），不暴露控制器 private 字段为 public。TrackBCoordinator 类体内新增内部 `refreshBYOKFacts` 接缝，组合自身 lifecycle/counters 和策略镜像；context/candidate revisions 仅镜像本轮同步 Rust 事件成功返回的可信 identity，不能从任意 Provider 回调“认领”当前状态。初始无完整镜像时关闭 gate；hostQueue 异步回传必须核对捕获的 activation/client/输入epoch 后才更新，旧回传不能复活已撤销登记。各生命周期入口先同步失效，再排队处理原事件；不跨线程读取 session 私有状态。coordinator 仅调用 gate/port，不访问 Keychain。
- **绝对 deadline：** `TrackBCoordinator.handle` 及需要转交共享 batch 的 route 调用链显式传入**该次 bridge.process/deliver 所用的同一个 `now_ms`**。request effect 本身的 `arg1` 是 request_id，不是 deadline，不能误读；同步消费 effect 时 checked 计算 `deadlineMs = requestIssuedAtMs + 750`，以注入同源clock核对，不能在 register/await/resume 后另采样起算延长。port 新增默认允许的 `admit(stamp:config:deadlineMs:) -> Bool` 同步钩子，coordinator 先 admit 再 rank/continuation；生产Cloud admit执行gate.register，Local保持原路径。现有测试fake可用默认钩子，生产 BYOK 不得用 no-op admission。cohort取消仍由Rust负责，Swift不加Timer/第二Scheduler。
- **生产注入：** 在现有 `InputController.installTrackB(bridge:handleEpoch:)` 内一次创建并持有 gate/transport/BYOKProvider，替换当前 `cloud:nil` 为 BYOKProvider；dispatcher/router 不重建、不加 replace API。未授权/缺配置时 gate关闭，构造adapter不发送网络。设置成功只更新 gate镜像/配置并发送原ConfigChangedV2，不建立第二dispatcher。`PreferencesWindowController.saveCloudSettings` 当前直接写 Keychain/store，必须改为调用active controller的 `@MainActor func applyCloudSettings(_ settings: CloudAISettings, newAPIKey: String?) throws` 单入口；调用链只在已有用户保存动作中取新Key，不能自动授权。
- **音节及字符：** Task1用一次性本地脚本抽取414项为Swift常量，不运行Cargo、不联网、不生成运行时Rust文件依赖；一致性测试读Rust静态字符串数组。网络编辑的单ASCII String映射为现有 `KeyboardEditV2.from/to` 的 `UInt32?`，测试明确校验码点。
- **安装依赖：** 其它writer测试不能以“未提交”阻止Task1–3；只有实际重新安装受既有clean-tree门约束。它若未验收，保留文件并报告Task4安装受阻，不删除/搬走/stash它、放宽门禁或请求合并。该外部条件不需要新增产品裁决，也不能把部分交付称全部完成。

`AIRequestStamp` 本身已是 Hashable，登记以**全 stamp**为 key，不能只用 handleEpoch。`register` 仅由同步 MainActor 端口消费可信 Rust effect 时调用，不能由异步 adapter 补登记。登记冻结 Facts/configuration；`configuration(for:)`、`resume`、`complete` 重检当前事实、许可与 deadline。`resume` 同步绑定物理 task 并执行 resume，无 await；仅 gate 可 resume。cancel/invalidate 真正取消所有已绑定物理 task，删除登记后，迟到 actor 不能自行恢复它。complete 恰好清账一次，无有效登记时结果只走取消/过期路径，不发布旧内容。

## Task 1: 严格 BYOK codec 与拼音映射

**Files:** §1 Task 1 的四个新文件。

**Interfaces:** 消费既有 `OwnedRankRequestV2` / `OwnedContinuationRequestV2` / correction DTO；产出 §2 的 Configuration、Codec、PinyinTable；不依赖 Task 3 新类型。

- [ ] **Step 1 — RED tests。** 新 suite 固定：`usesWitnessNotDisplayPhonetic`（两者故意不同）、`noWitnessFailsClosed`、`redactsContextButRejectsChangedKeysOrCandidates`、`bodyContainsNoLifecycleIDsOrCredentials`、`requestBodyLimit65536`。请求固定非流式、`model/messages/response_format={type:json_object}`，system prompt 带版本；不支持 JSON 模式时报失败，不静默重试。
- [ ] **Step 2 — 运行 RED。** `swift test --package-path apple/macos --filter CloudL2BYOKCodec`，确认新类型缺失的实际诊断，执行数为零不可记 GREEN。2026-10-17 修正：匹配实际五个 `CloudL2BYOKCodec*Tests` suite；原 `CloudL2BYOKCodecTests` 不匹配。
- [ ] **Step 3 — 实现请求和响应。** 只取 witness.originalKeys/scheme/selectedPrefix、必要候选 0 基序号、脱敏有界 context；continuation 只取冻结 anchor 文字/context。编码完整 body ≤65536 bytes。独立有界词法检查后才 Foundation 解码：包装只取单个 `choices[0].message.content`，finish_reason 必须 stop，无实际 refusal/tool_calls/数组 content；标准 `refusal:null`、`tool_calls:null` 视为无，非 null 值拒绝（2026-10-17 静态审查后澄清，不接受实际拒绝或工具调用）。总量/深度/字段数/字符串边界均受限，标准 metadata 可忽略但不可无界解析。
- [ ] **Step 4 — 固定内层合同。** rank JSON 为 `{operation:"rank",schema:1,rank?:[UInt32],corrections?:[...]}`；continuation 为 `{operation:"continuation",schema:1,suffix:String}`。内层重复/未知字段、非法 UTF-8、尾随/围栏/operation-schema 不符整包拒绝；`rank` 缺省用本地冻结顺序，null/[]/重复/越界/不完整拒绝；网络 frozen_rank/stableID 拒绝。最多两条原始 correction，超过两条整包拒绝。
- [ ] **Step 5 — 纠错与表测试 RED→GREEN。** correction 使用 original_keys/corrected_keys/text/syllables:[String]/edits:[{at:UInt32,from:String?,to:String?}]/confidence_bps；原键必须精确等于 witness，字符为小写单 ASCII 或 null，坐标为原串字节坐标（插入允许尾部）；规范读音/编辑/置信度语义失败只丢该条，结构坏整包拒绝，最终合法性仍由 Engine 证明。测试全拼/小鹤错误坐标、合法 rank+坏 correction、替换/插入/删除、confidence>10000、未知读音。表按 Rust `core/crates/pinyin/src/syllable.rs` 的实际 `pub const SYLLABLES: [&str; SYLLABLE_COUNT]` 抽取414个字符串，ID=0基索引；Swift静态表运行不读Rust源，测试按数组内容严格比较，不伪造 `(text,id)` Rust格式。
- [ ] **Step 6 — GREEN / review / commit。** 跑两套新增 suite 与 `CloudAITests`、`CloudAISafetyTests` 回归，独立 reviewer 核对；仅 add 本任务4文件，`feat: add direct byok l2 codec`。复用现有词法工具时只复用确实合适的边界，不沿用内部数字音节格式/宽松证据判断。

## Task 2: MainActor admission、物理传输与 Provider

**Files:** §1 Task 2 三个新源文件与 `CloudL2BYOKGatekeeperTests.swift`、`CloudL2BYOKTransportTests.swift`、`CloudL2BYOKProviderTests.swift`，测试都归 CloudAISafetyTests。另在 `apple/macos/Package.swift` 的 CloudAI target 仅追加已有 `HostSupport` 本地依赖（Facts.mode 使用其唯一 L2ProviderMode；不依赖隐式传递 import、不重复定义enum、不新增第三方依赖或target）。

**Interfaces:** 消费 Task 1 与既有 `CloudAIKeyProviding`；产出 §2 的 Facts/Gatekeeper/Transport/Provider。不改官方 Cloud gate、不依赖后置 UI 类型。

- [ ] **Step 1 — RED tests。** 用注入 clock/URLProtocol：完整 stamp 的 rank/continuation 可分别登记；旧 stamp/重复登记拒绝；cancel-before-task-attachment、cancel-before-actor-start、secure/deactivate/target loss/config/consent/origin/capability变化、到期前未触发 timer但 clock 已超时，都不 resume。覆盖 epoch 溢出/物理任务取消/单次 completion/清空登记。
- [ ] **Step 2 — RED run。** `swift test --package-path apple/macos --filter CloudL2BYOKGatekeeperTests`，记录新类型缺失诊断。
- [ ] **Step 3 — 实现 gate。** update 校验实际 origin（例如 `https://api.wokey.ai`，不是仅 host）、精确 BYOK scope/granted/开关/模式/active/secure/target；变化失效旧条目。register 校验 stamp 的宿主生命周期字段与 requestConfig revisions；deadline 使用 §2 宿主接缝的原 bridge 调用 `requestIssuedAtMs + 750`（checked加法），不是 effect.arg1 或 adapter 开始时间；只缩短、不在 await 后重置，cohort取消仍由Rust驱动。同步 resume 重检保存事实/配置、当前 clock 和实际 task URL；调用 task.resume 前无 await、I/O 或 JSON；同时保存 task 供同步物理取消。
- [ ] **Step 4 — transport/provider RED→GREEN。** actor 中读 Keychain、编码、脱敏；不能把这些放 MainActor send 临界段。transport 校验 endpoint/body/key非空，在 await MainActor 之后由 gate 的同步 resume 完成最终检查。ephemeral 无 cookie/cache/credential storage，拒重定向/非2xx、累计响应65536上限、无重试；request/resource超时不得超过750ms，沿用Rust取消，不新增防抖或逻辑调度。delegate跨线程buffer限长且同步保护，回调必须恰好完成一次。
- [ ] **Step 5 — Provider tests。** 只消费 port 已登记的 configuration；rank 使用 witness（绝不snapshot.phonetic），合法结果映射现有域结果；continuation独立。Keychain失败/超限/JSON坏/网络错/timeout/cancel 映射既有 AIErrorCode，保持 stamp 原样；不打印错误原文/正文。URLProtocol 测试 key 只在 header、redirect拒绝、known/unknown Content-Length超限、流中超限、乱序/重复/cancel后回调、一个坏proposal不丢rank；官方 gate 默认拒绝回归。
- [ ] **Step 6 — GREEN / review / commit。** 三个新增 suite + `CloudAISafetyTests`、`CloudAITests`，独立安全/并发 review 后 `feat: add gated direct byok l2 provider`。没有真实调用不能称服务已通过。

## Task 3: 生产生命周期、设置与唯一 cloud slot

**Files:** §1 Task 3，新增 `InputController/InputController+BYOK.swift`；共享 batch 的 `TrackCCoordinator` 调用点仅传递原 `now_ms`，不改 C 的权限/业务；新增 `TrackBTests/CloudL2BYOKIntegrationTests.swift`、`TrackBTests/CloudL2BYOKSettingsTests.swift`，必要 HostSupport 测试。大文件仅加入口，逻辑优先独立同模块 extension。

**Interfaces:** 消费 Task 1/2；保留 `L2ProviderRouter.init(local:cloud:)` 与 `InputController.applyL2Settings(_:consent:)` 既有公共形状，复用既有单 consent 记录。`TrackBProviderPort` 四个 closure 改为 `@MainActor @Sendable`；新增可默认 no-op 的同步 facts/失效钩子供真实生产实现调用，已有 fake 保持源码兼容。更新/撤销必须先于异步 dispatcher Task。

- [ ] **Step 1 — RED tests。** 旧 granted=true consent 不构成 BYOK许可；新许可 origin/scope/字段文案准确、独立 revision不等同config；未开启AI/未授权/缺Key/secure/无target完全无网络；已授权 Cloud 只路由BYOK，Local仍走原Local；失败不切Local、不触发TrackC。测试经真实 coordinator+Rust bridge，不仅手动调用fake gate。
- [ ] **Step 2 — RED run。** `swift test --package-path apple/macos --filter CloudL2BYOKIntegrationTests`，记录新增接缝缺失；不改已有 FFI 验证。
- [ ] **Step 3 — 接线。** bootstrap将BYOKProvider注入现有cloud slot（无许可时gate拒绝），保留dispatcher结果回送。所有宿主生命周期入口（输入/删除/导航/commit/reset/deactivate/secure/目标变更/配置/许可）先同步失效MainActor镜像/旧登记，不能只等hostQueue处理完成后才撤销。hostQueue返回新帧后由MainActor更新Facts，旧frame callback不得重开新epoch；端口在可信Rust request effect上同步register，再Task submit；取消先gate.cancel再dispatcher.cancel。必要新增原子操作顺序测试，不跨线程读hostQueue私有字段，不额外setView。
- [ ] **Step 4 — 设置保存 tests RED→GREEN。** 继续同一 L2Consent 文件；新授权明确显示主机、字段/用途、第三方账户关联及保留风险。授权由用户主动点，旧record不自动升级。Cloud Endpoint/Model/Key保存统一走active controller入口；开始写前gate.invalidateAll，Keychain/偏好全部成功后checked推进配置/能力epoch并更新运行快照。失败保留旧运行配置/关闭gate与L1，提示类别，不能承诺跨两种存储回滚；不对未修改Key做无谓覆盖、不在保存Cloud设置时自动grant许可。applyL2Settings继续save-before-publish；origin/扩大scope需重新授权，单模型/Key变更只失效在途，不无故抹掉同origin同scope授权。
- [ ] **Step 5 — GREEN。** 新增两suite + `L2SettingsStoreTests`、`L2ConfigIntegrationTests`、`InputControllerL2SettingsFailureTests`、`InputControllerV2UITests`、`AIProviderTests`、`TrackBTests`、`TrackCTests`。验证配置/许可每次仅一次ConfigChangedV2、保存失败无新事件，取消真实URLProtocol任务；单独核对前后按键路径增量。
- [ ] **Step 6 — review / commit。** 独立 review 实际生产路由、最末发送gate、撤权竞态、物理取消与一次commit/学习；`feat: wire direct byok l2 into macos host`。

## Task 4: 分层验证、真实合成调用与重新安装

**Files:** §1 Task 4；工具/测试只为本计划范围，不写历史决定原文。风险归入新增评测文档及既有Task11账本的引用。

**Interfaces:** 消费 Task 1–3 的生产 adapter/gate/设置；现有 SPM、构建/安装脚本与已存在 Keychain。依赖通过；真实质量/服务证据缺项可分列，不能阻止已选BYOK路径完成，也不能伪称这些缺项通过。

- [ ] **Step 1 — 可选真实测试 RED→GREEN。** 新suite默认 `XCTSkip`，仅 `LINGXI_RUN_REAL_SMOKE=1` 显式启动；只从生产KeyProviding读取既有Key，**没有密钥环境变量**。合成授权/host Facts只作用于该测试session，不改用户许可文件或自动开AI。分别运行生产rank/continuation与真实FM respond；只输出状态/耗时/计数/错误类别，不输出prompt/body/header/key。生产预算内没返回就记录超时，不放宽timeout以冒充成功；FM不可用/资源门失败据实记录，availability不是生成。
- [ ] **Step 2 — 离线回归。** 确认archive现有且与当前Rust源码匹配，设LINGXI_FFI_ARCHIVE；串行 `swift test --package-path apple/macos`，汇总唯一executed/fail/skipped并列跳过原因；`git diff --check`。Cargo按需经wrapper复跑ffi已有suite；未完成/未编译的另一worker新增E2E不得声称已通过，不吞并其改动。coverage工具若用户安装范围内确有必要且资源足够才安装，不能凭缺工具宣称覆盖达标。
- [ ] **Step 3 — 性能/owned证据。** 复用现有性能入口，分别报告engine p99、host AI增量p99、Rust/Swift active+prepared+retired总owned峰值；没有可复现计数就列未验证，不用HTTP响应64KiB替代总峰值。模型标定/准确率/第三方保留政策独立列出，BYOK模型身份nil tail-only不变。
- [ ] **Step 4 — 全分支独立 review。** 检查每个spec条款与真实生产调用、无secret泄漏、所有after-await发送路径和取消矩阵；失败形成具体补丁再验收，不能只看worker报告。实际真实调用失败也给HTTP/解析/超时分类，不把fixture失败混成服务不可用。
- [ ] **Step 5 — 提交并重新安装。** 仅stage本计划文件，提交验证报告。安装要求整个工作树满足既有clean-tree gate；若另一worker文件未验收/未提交，先独立完成它或报告安装受阻，绝不reset/stash/delete它，也不 --allow-dirty 绕安装门。保留持久旧版备份后正常 `bash apple/macos/Scripts/build-input-method.sh --install`（Rust构建仍经wrapper），验证 `verify-navigation-bundle.sh --bundle "$HOME/Library/Input Methods/Lingxi.app" --manifest "$HOME/Library/Input Methods/Lingxi.app/Contents/Resources/navigation-build.json" --require-signature`，核对commit/tree/archive/executable。目标是 **Lingxi.app**，不是LingxiHost.app；不新造xcodebuild工程或 --no-build receipt。完成后提供手动重载输入法步骤，不kill旧进程或改系统输入源。
- [ ] **Step 6 — 交付。** `docs: record direct byok l2 validation`；分列完成/受阻/未验证；不merge/push、不自动启用AI/许可，不把本机测试版称正式服务或全CloudL2项目已验收。

## 3. 自审与执行交接

覆盖：spec §1/2→Task2/3；§3→Task3；§4→Task1/2；§5→Task2/3；§6→Task4。前置文件/类型先按源码确认；接口一致，Task1不依赖后置授权类型；Task2只有port登记，无adapter补登记；Task3保持两个mode/唯一cloud slot/同一consent文件；Task4不把密钥放环境或放宽预算。

独立只读审查已核对既有DTO/协议、414项音节表与文档一致性；其actor/镜像聚合/deadline/生产注入疑点已在§2明确裁决。未进行编译/真实调用，不能据此声称实现通过。外部Rust测试与资源门仍列受阻，不作为删除文件或放宽安装门的理由。

每任务命令均先设置文首archive环境并检查既存文件。RED必须是预期功能缺失，不把资源门/包无关编译错误当TDD证据。只有实际编译/测试/review通过才勾选对应完成项。

执行方式已定为 subagent-driven，不重复要求选择方法。用户已审阅并以“继续”确认本计划；逐任务执行，独立review后推进，不对已授权的安装/真实合成调用/feature提交重复索要许可。merge/push仍无授权。
