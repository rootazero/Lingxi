import AIHostBridge
import AIProvider
import CandidatePanelController
import CloudAI
import Dispatch
import Foundation
import HostSupport
import OSLog
import RustHostBridge
import RustHostBridgeFFI

/// Provider 物理派发端口：生产经 ``AIProviderDispatcher``（进程唯一 FM slot），测试同步记录。
/// 只传 owned V2 请求（Task 5/8）；结果另经 ``TrackBCoordinator/deliver(_:)`` 回到 MainActor。
///
/// 端口上的 V2 请求带 **冻结的** `requestConfig`（mode / configRevision /
/// capabilityRevision / localModelIdentity）：由 TrackBCoordinator 在派发时从
/// ``L2ConfigV2`` 取一次快照后写入；cancel / revoke 严格按原 stamp 查原 Provider，
/// 绝不读当前模式去取消别的请求。
public struct TrackBProviderPort: Sendable {
    /// Cloud 同步准入：`(stamp, 冻结 requestConfig, deadlineMs)`；返回 `false` 时协调器不派发。
    public typealias Admit = @MainActor @Sendable (AIRequestStamp, L2RequestConfigV2, UInt64) -> Bool
    /// cloud 事实镜像刷新：`(facts, 已校验 cloud 配置)`；生产实现为 `gate.update`。
    public typealias UpdateFacts = @MainActor @Sendable (CloudFacts, CloudL2Configuration?) -> Void

    /// 自动 L3 提供方独立授权/能力尚未实现时必须返回 false；不落回 explicit rewrite。
    public let l3: @MainActor @Sendable (AIL3AutoEffect, AIRequestStamp) -> Bool
    public let cancelL3: @MainActor @Sendable (UInt64, AIRequestStamp) -> Void
    public let invalidateL3: @MainActor @Sendable () -> Void
    public let l3Admissible: @MainActor @Sendable () -> Bool
    public let l2: @MainActor @Sendable (AIL2Request, AIRequestStamp) -> Void
    public let rank: @MainActor @Sendable (OwnedRankRequestV2) -> Void
    public let cancel: @MainActor @Sendable (AIRequestStamp) -> Void
    public let revoke: @MainActor @Sendable (UInt64) -> Void
    public let admit: Admit
    public let updateFacts: UpdateFacts
    /// 生命周期入口的同步失效（生产实现为 `gate.invalidateAll`）。
    public let invalidate: @MainActor @Sendable () -> Void

    /// 后三个 cloud 钩子默认放行/no-op：既有测试 fake 源码兼容；生产 cloud 必须用
    /// ``dispatching(_:gate:)``，不得依赖默认 no-op 准入。
    public init(rank: @escaping @MainActor @Sendable (OwnedRankRequestV2) -> Void,
                cancel: @escaping @MainActor @Sendable (AIRequestStamp) -> Void,
                revoke: @escaping @MainActor @Sendable (UInt64) -> Void,
                admit: @escaping Admit = { _, _, _ in true },
                updateFacts: @escaping UpdateFacts = { _, _ in },
                invalidate: @escaping @MainActor @Sendable () -> Void = {},
                l2: @escaping @MainActor @Sendable (AIL2Request, AIRequestStamp) -> Void = { _, _ in },
                l3: @escaping @MainActor @Sendable (AIL3AutoEffect, AIRequestStamp) -> Bool = { _, _ in false },
                cancelL3: @escaping @MainActor @Sendable (UInt64, AIRequestStamp) -> Void = { _, _ in },
                invalidateL3: @escaping @MainActor @Sendable () -> Void = {},
                l3Admissible: @escaping @MainActor @Sendable () -> Bool = { true }) {
        self.l3 = l3; self.cancelL3 = cancelL3; self.invalidateL3 = invalidateL3; self.l3Admissible = l3Admissible
        self.l2 = l2
        self.rank = rank
        self.cancel = cancel
        self.revoke = revoke
        self.admit = admit
        self.updateFacts = updateFacts
        self.invalidate = invalidate
    }

    /// 生产端口（无专用 Provider）：每次派发一个 Task 进入 dispatcher actor；取消先于占 slot 到达由 slot 墓碑兜底。
    @MainActor
    public static func dispatching(_ dispatcher: AIProviderDispatcher) -> TrackBProviderPort {
        TrackBProviderPort(
            rank: { request in Task { await dispatcher.submitRankV2(request) } },
            cancel: { stamp in Task { await dispatcher.cancel(stamp) } },
            revoke: { epoch in Task { await dispatcher.revoke(handleEpoch: epoch) } }
        )
    }

    /// 生产 cloud 端口（Task 3）：Cloud 请求在 MainActor 同步 `gate.register` 后才创建
    /// dispatcher Task；Local 保持原路径。cancel/revoke 先同步撤销 gate 登记（物理 task
    /// 由 gate 取消），再排队异步 dispatcher 清账。Task 继承 MainActor，不是 detached。
    @MainActor
    public static func dispatching(_ dispatcher: AIProviderDispatcher,
                                   gate: CloudGatekeeper,
                                   handleEpoch: UInt64,
                                   l2Dispatcher: AIL2ProviderDispatcher? = nil,
                                   l3Dispatcher: AIL3ProviderDispatcher? = nil) -> TrackBProviderPort {
        TrackBProviderPort(
            rank: { request in Task { await dispatcher.submitRankV2(request) } },
            cancel: { stamp in
                gate.cancel(stamp)
                l2Dispatcher?.cancel(stamp)
                Task { await dispatcher.cancel(stamp) }
            },
            revoke: { epoch in
                gate.invalidateAll()
                l2Dispatcher?.revoke()
                l3Dispatcher?.revoke()
                Task { await dispatcher.revoke(handleEpoch: epoch) }
            },
            admit: { stamp, config, deadlineMs in
                guard config.mode == .cloud else { return true }
                return gate.register(stamp: stamp, config: config, deadlineMs: deadlineMs)
            },
            updateFacts: { facts, configuration in gate.update(facts: facts, configuration: configuration) },
            invalidate: {
                gate.invalidateAll()
                l2Dispatcher?.invalidate()
                l3Dispatcher?.invalidate()
                Task { await dispatcher.cancelAll(handleEpoch: handleEpoch) }
            },
            l2: { request, owner in l2Dispatcher?.submit(request, owner: owner) },
            l3: { effect, owner in l3Dispatcher?.submit(effect, owner: owner) ?? false },
            cancelL3: { requestID, owner in l3Dispatcher?.cancel(requestID: requestID, owner: owner) },
            invalidateL3: { l3Dispatcher?.invalidate() },
            l3Admissible: { gate.l3Admissible(platformAllowsL3: false) }
        )
    }
}

/// 平台 Timer：只按 Rust `RankWake` 设置/撤销，Swift 不自行决定二次 debounce 或 retry。
@MainActor
public protocol TrackBTimerScheduling: AnyObject {
    func schedule(after milliseconds: UInt64, fire: @escaping @MainActor () -> Void)
    func cancelAll()
}

/// 生产 Timer：主队列 `asyncAfter`；`cancelAll` 以代际使已排程回调失效。
@MainActor
public final class TrackBDispatchTimers: TrackBTimerScheduling {
    private var epoch: UInt64 = 0

    public init() {}

    public func schedule(after milliseconds: UInt64, fire: @escaping @MainActor () -> Void) {
        let scheduled = epoch
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(min(milliseconds, 60_000)))) {
            MainActor.assumeIsolated {
                guard self.epoch == scheduled else { return }
                fire()
            }
        }
    }

    public func cancelAll() { epoch &+= 1 }
}

/// install 后实际展示帧的身份（OrderPublished 的 frame_generation 来源）。
///
/// geometry_revision 不由发布面提供：布局 revision 首次组成或竖排时为 0，而 Rust 要求非零；
/// 协调器为每次成功发布自持从 1 起递增的几何版本（复核 H1）。
public struct TrackBPublication: Equatable, Sendable {
    public let frameGeneration: UInt64

    public init(frameGeneration: UInt64) {
        self.frameGeneration = frameGeneration
    }
}

public enum L2PublicationResult: Equatable { case failed, unchanged, displayed }

/// 输入控制器侧的发布面：几何预构建、同 tuple 帧展示、续写独立区。全部只显示，不写文档。
@MainActor
public protocol TrackBPublishing: AnyObject {
    var candidatesExpanded: Bool { get }
    /// install 前预构建几何；`false` 时不安装（契约 §11.3：几何失败在 install 前退出）。
    func canPublishInstalledOrder(_ prepared: OwnedPreparedOrder) -> Bool
    /// 展示 install 后同 tuple 的真实 Frame；返回实际展示身份，`nil` 表示发布失败。
    func publishInstalledFrame(_ frame: FrameSnapshot) -> TrackBPublication?
    /// PublicationFailed 已送达 Rust 后，只刷新当前 L1 候选；失败时隐藏旧 UI，不写文档。
    func resetAfterPublicationFailure()
    func showContinuation(_ display: ContinuationDisplay)
    func hideContinuation()

    // MARK: - Task 31：V2 owned publication 接线

    /// V2 preview 入口预检：无法承接 order 或真实几何时立即失败闭并恢复 L1。
    /// 只有成功测量但 P 不收敛时才进入 rank-only preview 回退，避免空发回执。
    func canPublishV2Order(_ prepared: OwnedPreparedOrderV2, geometryRevision: UInt64) -> Bool
    /// V2 finalize 成功后原子发布：本方法在 `hostContext.sync` 之外预取面板可见集合，
    /// 然后以 receipt/order/visibleEntries 原子绑定 publication。返回 `true` 表示
    /// 面板已就位；`false` 时由协调器按 publicationFailed 走 L1 恢复。
    @discardableResult
    func publishV2Order(_ publication: V2Publication, frame: FrameSnapshot) -> Bool
    /// 主动清空当前 V2 publication（composition change / commit / reset /
    /// secure input / 被新 publication 覆盖等场景）。
    func clearV2Order(_ reason: V2PublicationClearReason)
    /// 当前 V2 publication；面板/导航/选择仅当本方法返回非 nil 时走 V2 分支。
    func currentV2Publication() -> V2Publication?
    /// 纯 UI 测量；不安装、不发布 preview，也不授予选择权限。
    func initialV2PageCount() -> UInt32?
    func measureV2Preview(_ preview: OwnedDisplayPreviewV2) -> UInt32?
    /// 独立 L2 已验证投影；不得转成旧 V2/Rank publication。
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> L2PublicationResult
    func clearL2Overlay()
}

public extension TrackBPublishing {
    var candidatesExpanded: Bool { false }
    func publishL2Overlay(_ overlay: AIL2ValidatedOverlay) -> L2PublicationResult { .failed }
    func clearL2Overlay() {}
}

/// AI 能力配置；默认全关（真实端侧模型运行需用户单独授权后再开启）。
/// `cloudPolicy`：Disabled（缺省）、MockOnly、Cloud（用户授权的 DeepSeek，见契约 §13）。
public struct TrackBConfig: Equatable, Sendable {
    public let localEnabled: Bool
    public let continuationEnabled: Bool
    public let cloudPolicy: AICloudPolicy

    public init(localEnabled: Bool, continuationEnabled: Bool, cloudPolicy: AICloudPolicy = .disabled) {
        self.localEnabled = localEnabled
        self.continuationEnabled = continuationEnabled
        self.cloudPolicy = cloudPolicy
    }

    public static let disabled = TrackBConfig(localEnabled: false, continuationEnabled: false)
}

/// 组成变化的 metadata 种类（按键同步路径只发 O(1) metadata，完整快照由 Rust 在 wake 后构造）。
public enum TrackBInput: Equatable, Sendable {
    case key(AIKeyMutationKind)
    case delete
}

/// Track B 协调器（契约 §4.1、§11.2、§11.3）：Rust Scheduler 是唯一调度点，本类型只把宿主
/// 事实翻译为 AIEvent、按 effect 设置 Timer / 派发 Provider / 安装排序 / 展示续写。
///
/// 全部方法在 MainActor 同步执行、无 await；跨 await 只经 ``TrackBProviderPort`` 传 owned 值。
/// `now_ms` 一律在调用前一刻同步采样（复核 M1：禁止跨 await 缓存时间，否则 Rust 丢弃倒退事件）。
@MainActor
public final class TrackBCoordinator {
    public typealias Clock = @MainActor () -> UInt64
    private static let log = Logger(subsystem: "com.lingxi.inputmethod", category: "track-b")

    let bridge: any AIHostBridgeProtocol
    let handleEpoch: UInt64
    let provider: TrackBProviderPort
    private let timers: any TrackBTimerScheduling
    let clock: Clock
    public weak var publisher: (any TrackBPublishing)?

    var host: (session: UInt64, activation: UInt64, client: UInt64)?
    var generation: UInt64 = 0
    var inputEpoch: UInt64 = 0
    private(set) var compositionRevision: UInt64 = 1
    private var publicationRevision: UInt64 = 1
    /// 当前配置修订（C 预览与确认须匹配）。
    public private(set) var configRevision: UInt64 = 0
    /// Task 6/8：最近一次 `L2ConfigV2`；派发 V2 请求时从中取出冻结的 mode /
    /// capabilityRevision / localModelIdentity 写入 `L2RequestConfigV2`。
    private(set) var currentL2Config: L2ConfigV2?
    private var segmentCounter: UInt64 = 0
    private var geometryRevision: UInt64 = 0
    /// 已核实上屏的整句/短句历史（内存 only）；只作为 L2 语义上下文，不生成整句。
    private var userHistoryContext = UserHistoryContext()
    /// 与 Rust Engine L2 注册 stamp 的 `context_revision` 对账；只由成功送达的
    /// `ContextChanged` 推进（Rust 要求严格 current+1，失败路径不推进）。
    private var contextRevision: UInt64 = 0
    /// 最近一次成功送达的上下文（去重；force 时忽略）。
    private var lastPushedContext: AIContextRecord?
    /// 宿主提供的证据复核：对**有界自产范围**逐字节回读比对。
    /// 返回 false 表示该范围已不成立（文档被改写 / 选区非空 / 读回失败）。
    /// 由 `InputController` 在激活时注入（绑定当次客户端对象）。
    var userHistoryEvidenceVerifier: ((AIUtf16Span, String) -> Bool)?
    private var shown: UInt64?
    private var rankWake: AIIdentity?
    private var lookupFeedbackOwner: AIRequestStamp?
    private(set) var publishingManualLookup = false
    var lookupFeedback: ((String?) -> Void)?

    var canLookup: Bool {
        guard publisher?.candidatesExpanded != true, let rankWake, host != nil, !cloudSecure, currentL2Config?.aiEnabled == true,
              rankWake.generation == generation, rankWake.input_epoch == inputEpoch,
              rankWake.composition_revision == compositionRevision else { return false }
        if currentL2Config?.mode == .local { return localAIAllowed }
        guard let cloudPolicy else { return false }
        return cloudPolicy.aiEnabled && cloudPolicy.privacyAllowsAI && !cloudPolicy.secureInputActive
            && cloudPolicy.targetConfigured && cloudPolicy.consentGranted && cloudPolicy.configuration != nil
    }

    func dismissLookup() {
        lookupFeedbackOwner = nil
        lookupFeedback?(nil)
        lookupFeedback = nil
    }

    @discardableResult
    func manualLookup() throws -> Bool {
        guard canLookup, let rankWake else { return false }
        let now = clock()
        let result = try bridge.manualL2(rankWake, now_ms: now)
        switch result.action {
        case 1, 2:
            if result.action == 1 { handle(result.batch, now: now, trusted: true) }
            lookupFeedbackOwner = pendingL2?.owner
            lookupFeedback?(pendingL2 == nil ? "当前无法补查" : "正在补查")
        case 3:
            dismissLookup()
            if let l2Overlay {
                publishingManualLookup = true
                defer { publishingManualLookup = false }
                guard publisher?.publishL2Overlay(l2Overlay) == .displayed else { return false }
            }
        default: return false
        }
        return true
    }

    private func finishLookup(_ owner: AIRequestStamp, message: String?) {
        guard lookupFeedbackOwner == owner else { return }
        lookupFeedbackOwner = nil
        lookupFeedback?(message)
    }

    private var pendingL2: (owner: AIRequestStamp, stamp: AIL2RequestStamp, deferFollowUp: Bool, deadline: UInt64)?
    // Can outlive the visible request during ordinary phonetic input.
    private var historyRequestOwner: AIRequestStamp?
    /// Retain the existing debounce token while Local exact owns the physical slot.
    private var deferredL2FollowUp: (owner: AIRequestStamp, identity: AIIdentity, deadline: UInt64, token: UInt64)?
    public private(set) var l2Overlay: AIL2ValidatedOverlay?
    /// Rust/codec 拒收的事件数（诊断用；只计数，不记录用户文本）。
    public private(set) var rejectedEvents = 0
    /// 当前可接受的续写（Rust 校验后的 ContinuationReady）与其 retained stamp。
    public private(set) var ready: (record: AIContinuationRecord, stamp: AIRequestStamp)?

    // MARK: - cloud 事实镜像（Task 3；逻辑见 TrackBCoordinator+CloudL2.swift）

    /// InputController+CloudL2 写入的策略镜像；`nil` 表示无完整可信镜像 → gate 关闭。
    var cloudPolicy: CloudPolicy?
    /// 当前 secure input 宿主事实（activate / secureChanged 同步维护）。
    var cloudSecure = false
    /// 只有平台插入点 + 精确回读核实的 OwnCommit 才能开放 cloud rank。
    /// 独立于 Rust 的可选 context：无 context / 空 prefix 不能绕过插入证明门禁。
    var cloudOwnCommitVerified = false
    /// 本 generation 内可信同步 request effect 镜像的 context/candidate revision；advance 时归零。
    var cloudTrustedRevisions: (context: UInt64, candidate: UInt64) = (0, 0)
    /// 最近一次推给 gate 的事实；相同则不重复 update（gate.update 必然 invalidateAll）。
    var publishedCloud: (facts: CloudFacts, configuration: CloudL2Configuration?)?
    /// 每次写入策略镜像递增；异步回传令牌含此值，撤销/改配置后旧回传必然失配。
    var cloudPolicyEpoch: UInt64 = 0

    public init(bridge: any AIHostBridgeProtocol, handleEpoch: UInt64, provider: TrackBProviderPort,
                timers: any TrackBTimerScheduling, clock: @escaping Clock) {
        self.bridge = bridge
        self.handleEpoch = handleEpoch
        self.provider = provider
        self.timers = timers
        self.clock = clock
    }

    /// C 请求被 Rust 取消（deadline/新输入/配置等）时的发送端撤销钩子；B 请求仍走 Provider 端口。
    public var rewriteCancelled: (@MainActor (AIRequestStamp, AICancelKind) -> Void)?

    /// 当前空闲身份的 stamp（C 预览事件使用）；未激活时为 `nil`。
    public func idleStamp() -> AIRequestStamp? {
        host == nil ? nil : stamp(identity(frameGeneration: 0))
    }

    /// 执行一个由其他入口（Track C）取得的 batch 中的共享 effect：Timer、取消、续写隐藏等。
    /// C 专属 effect（预览/结果/许可/发送）由 Track C 协调器自行消费，这里忽略。
    /// `now_ms` 必须是取得该 batch 的那次 bridge.process/deliver 所用的同一个值（deadline 起算点）。
    /// 外部 batch 不可信：不镜像其 identity，只按当前事实准入。
    public func route(_ batch: OwnedAIBatch, now_ms: UInt64) {
        handle(batch, now: now_ms, trusted: false)
    }

    /// 当前展示中的续写 token（宿主据此拒绝旧面板动作）。
    public var visibleContinuationToken: UInt64? { ready == nil ? nil : shown }

    // MARK: - 生命周期

    public func activate(session: UInt64, activation: UInt64, client: UInt64, config: TrackBConfig, secure: Bool) {
        activate(session: session, activation: activation, client: client, legacyConfig: config, secure: secure)
    }

    func activate(session: UInt64, activation: UInt64, client: UInt64, legacyConfig: TrackBConfig?, secure: Bool) {
        invalidateCloudRequests()
        cloudOwnCommitVerified = false
        host = (session, activation, client)
        currentL2Config = nil
        let now = clock()
        userHistoryContext = UserHistoryContext()
        userHistoryContext.bind(target: .init(session: session, activation: activation, client: client))
        userHistoryEvidenceVerifier = nil
        UserHistoryPersistence.cleanup()
        lastPushedContext = AIContextRecord(segments: [])
        cloudSecure = secure
        let id = advance(frameGeneration: 0)

        run(.activate(identity: id, activation_token: activation, client_token: client, session_id: session), now)
        if let config = legacyConfig {
            configRevision &+= 1
            run(.configChanged(identity: identity(frameGeneration: 0), config_revision: configRevision,
                               provider_capability_revision: 1, local_enabled: config.localEnabled,
                               continuation_enabled: config.continuationEnabled, cloud_policy: config.cloudPolicy), now)
        }
        if secure { run(.secureChanged(identity: identity(frameGeneration: 0), secure: true), now) }
    }

    private var inputSchemeBoundaryEpoch: UInt64 = 0

    func inputSchemeBoundary() {
        inputSchemeBoundaryEpoch &+= 1
        invalidateAutoL3(reason: 8)
        deactivate()
    }

    public func deactivate() {
        guard let host else { return }
        cloudOwnCommitVerified = false
        invalidateCloudRequests()
        clearContinuation()
        publisher?.clearV2Order(.deactivated)
        let now = clock()
        // 先清本地历史并 force 推送空上下文，让旧 L2 在 deactivate 前就失效。
        userHistoryContext.clear()
        pushUserHistoryContext(force: true, now: now)
        run(.deactivate(identity: identity(frameGeneration: 0), activation_token: host.activation,
                        reason: .deactivate), now)
        timers.cancelAll()
        self.host = nil
        refreshCloudFacts()
    }

    /// host 销毁：撤销全部回调并请求取消；物理 slot 仍待返回才释放。
    public func revoke() {
        cloudOwnCommitVerified = false
        invalidateCloudRequests()
        clearContinuation()
        publisher?.clearV2Order(.deactivated)
        timers.cancelAll()
        // host 销毁前尽力清空上下文；host 已为 nil 时 push 自身保守跳过（本地仍已清空）。
        userHistoryContext.clear()
        pushUserHistoryContext(force: true, now: clock())
        provider.revoke(handleEpoch)
        host = nil
        refreshCloudFacts()
    }

    // MARK: - 宿主事实

    /// L1 已处理的组成变化（键入/删除）：撤销可见续写，推进 generation，发 O(1) metadata。
    public func compositionChanged(_ input: TrackBInput, frameGeneration: UInt64) {
        guard host != nil else { return }
        // L3 的 produced-span 证明与异步 provider 都必须在 generation 前同步作废；
        // L2 仍保留其既有的迟到结果身份校验路径。
        invalidateAutoL3(reason: 8)
        discardPendingL2Surface()
        dismissContinuation()
        publisher?.clearV2Order(.compositionChange)
        compositionRevision &+= 1
        let id = advance(frameGeneration: frameGeneration)
        let now = clock()
        // 逐键路径只读冻结快照并做 O(1) 失效检查：只有 TTL 到期才推送一次空上下文。
        refreshExpiredUserHistory(now: now)
        switch input {
        case let .key(kind):
            ingestKeyMetadata(.keyInput(identity: id, key: kind, metadata_generation: id.generation), now_ms: now)
        case .delete:
            ingestKeyMetadata(.delete(identity: id, count: 1), now_ms: now)
        }
    }

    /// 宿主上屏回执：回读核实成功 → Success + proof；否则 Unknown + nil（fail-closed）。
    public func committed(frameGeneration: UInt64, receipt: OwnCommitReceipt?, entersHistory: Bool = true) {
        committed(frameGeneration: frameGeneration, outcome: receipt == nil ? .unknown : .success, receipt: receipt,
                  entersHistory: entersHistory)
    }

    /// 普通 L1 上屏的平台回执（OwnCommit）；`outcome` 只能来自真实平台结果，不伪造 proof。
    /// proof 只在 Success 且有核实回执时附带（Rust 拒绝 Failure/Unknown + proof）。
    public func committed(frameGeneration: UInt64, outcome: AICommitOutcome, receipt: OwnCommitReceipt? = nil,
                           entersHistory: Bool = true) {
        guard host != nil else { return }
        // A commit replaces the evidence used by any tracked history-bearing request.
        cancelHistoryRequest()
        discardPendingL2Surface()
        dismissContinuation()
        publisher?.clearV2Order(.commit)
        segmentCounter &+= 1
        let id = advance(frameGeneration: frameGeneration)
        let proof = outcome == .success ? receipt?.proof(segmentID: segmentCounter) : nil
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBCoordinator")
        os_log(.error, log: logger, "[COORD-COMMIT] verified=%{public}d cloudSecure=%{public}d", proof != nil, cloudSecure)

        // 只有成功提交且有 proof 时才更新 cloudOwnCommitVerified；失败时保留上一次成功的 proof。
        if outcome == .success, proof != nil, !cloudSecure {
            cloudOwnCommitVerified = true
            os_log(.error, log: logger, "[COORD-COMMIT] cloudOwnCommitVerified=1 (updated)")
        } else {
            os_log(.error, log: logger, "[COORD-COMMIT] cloudOwnCommitVerified=%{public}d (preserved)", cloudOwnCommitVerified)
        }

        let now = clock()
        ingestKeyMetadata(.l1Commit(identity: id, kind: .ownCommit, outcome: outcome,
                                    segment_id: segmentCounter, proof: proof), now_ms: now)
        guard entersHistory, outcome == .success, !cloudSecure, let receipt,
              userHistoryEvidenceVerifier != nil else {
            invalidateRecentHistory(now: now)
            return
        }
        let accepted = userHistoryContext.accept(receipt, now: now)
        if userHistoryContext.revoked && !accepted {
            invalidateRecentHistory(now: now)
            return
        }
        guard accepted else { return }
        guard validateRecentHistory() else { return }
        if let closed = userHistoryContext.takeClosedReceipt() {
            UserHistoryPersistence.append(entry: .init(timestamp: Date().timeIntervalSince1970,
                                                       text: closed.text, receipt: closed))
        }
        pushUserHistoryContext(force: false, now: now)
    }

    /// 普通 L1 用户导航。V2 导航尚未接入时必须终结旧 publication；
    /// 不能用会清空 cohort/request 的 idle identity 重绑 mixed 表。
    public func navigated(displayIndex: UInt32, kind: AINavKind, frameGeneration: UInt64) {
        guard host != nil else { return }
        // 光标/候选目标改变会使旧 produced-span 的 range 与 anchor 失效。
        invalidateAutoL3(reason: 8)
        freezePendingForNavigation()
        cloudOwnCommitVerified = false
        if publisher?.currentV2Publication() != nil {
            failV2Publication()
            return
        }
        dismissContinuation()
        let id = advance(frameGeneration: frameGeneration)
        ingestKeyMetadata(.userNavigate(identity: id, display_index: displayIndex, stable_id: nil,
                                        navigation_kind: kind), now_ms: clock())
    }

    /// Escape / 组成结束 / 错误复位：清 AI 临时状态，保留 L1 reset 语义。
    public func reset(reason: AIReason = .reset) {
        guard host != nil else { return }
        cloudOwnCommitVerified = false
        invalidateCloudRequests()
        clearContinuation()
        let now = clock()
        userHistoryContext.clear()
        pushUserHistoryContext(force: true, now: now)
        ingestKeyMetadata(.reset(identity: identity(frameGeneration: 0), reason: reason), now_ms: now)
        publisher?.clearV2Order(.reset)
    }

    public func secureChanged(_ secure: Bool) {
        guard host != nil else { return }
        invalidateCloudRequests()
        UserHistoryPersistence.invalidatePendingWrites()
        cloudSecure = secure
        refreshCloudFacts()
        let now = clock()
        if secure {
            cloudOwnCommitVerified = false
            clearContinuation()
            publisher?.clearV2Order(.secureInputEntered)
            // 进入安全输入：先清本地历史并 force 推送空上下文，任何旧的普通文本都不能
            // 继续留在 Rust 的 L2 上下文里。
            userHistoryContext.clear()
            pushUserHistoryContext(force: true, now: now)
        }
        ingestKeyMetadata(.secureChanged(identity: identity(frameGeneration: 0), secure: secure), now_ms: now)
    }

    // MARK: - Task 6：L2 配置（V2 envelope；不接 V1 兼容）

    /// 推送一次 ConfigChangedV2。`configRevision` 来自 `L2ConfigV2.configRevision`，
    /// 每次调用 +1；Rust 端据此撤销旧 revision 的 in-flight 请求。
    /// `host == nil` 时直接返回（未激活不发送），已拒绝事件计入 `rejectedEvents`。
    public func updateL2Config(_ config: L2ConfigV2, now_ms: UInt64) {
        guard host != nil else { return }
        cloudOwnCommitVerified = false
        invalidateCloudRequests()
        UserHistoryPersistence.invalidatePendingWrites()
        invalidateRecentHistory(now: now_ms)
        let id = identity(frameGeneration: 0)
        do {
            let batch = try bridge.process(.configChangedV2(identity: id, config: config), now_ms: now_ms)
            configRevision = config.configRevision
            currentL2Config = config
            refreshCloudFacts()
            publisher?.clearV2Order(.superseded)
            handle(batch, now: now_ms, trusted: true)
        } catch {
            // Rust/codec 拒收的配置不能改变后续请求的冻结路由。
            reject(error)
        }
    }

    /// 契约 §11.2 固定入口：处理一条 metadata 事件并执行其 effect。
    public func ingestKeyMetadata(_ event: AIEvent, now_ms: UInt64) {
        run(event, now_ms)
    }

    // MARK: - Provider 回调

    /// 物理回调：在 MainActor 采样宿主物理 now_ms 后投递；已撤销/外来 handle 不进入 Rust。
    public func deliver(_ result: AIProviderResult) {
        guard host != nil, result.stamp.handle_epoch == handleEpoch else { return }
        let now = clock()
        do {
            // 迟到结果的 batch 头可能是旧身份：不可信，永不据此刷新事实或重开 gate。
            handle(try bridge.deliver(result, now_ms: now), now: now, trusted: false)
        } catch {
            reject(error)
        }
    }

    private var localAIAllowed: Bool {
        host != nil && currentL2Config?.aiEnabled == true && currentL2Config?.mode == .local
            && cloudPolicy?.aiEnabled == true && cloudPolicy?.targetConfigured == true
            && cloudPolicy?.privacyAllowsAI == true && cloudPolicy?.secureInputActive == false && !cloudSecure
    }

    /// Typed provider delivery. No stale callback may refresh facts or re-open a gate.
    @discardableResult
    public func deliverL2(_ result: AIL2ResultDelivery) -> AIL2ProviderDispatcher.DeliveryState {
        defer {
            if historyRequestOwner == result.owner,
               result.kind != AIL2WireTag.localPinyinDecode || pendingL2?.owner != result.owner {
                historyRequestOwner = nil
            }
        }
        guard (result.kind != AIL2WireTag.localContextScore
                && result.kind != AIL2WireTag.localPinyinDecode
                && currentL2Config?.mode != .local)
                || localAIAllowed else {
            rejectL2(result.owner)
            return .finished
        }
        let s = result.stamp
        Self.log.error("[Coordinator] deliverL2 ENTER gen=\(result.owner.identity.generation, privacy: .public) curGen=\(self.generation, privacy: .public) pending=\(self.pendingL2 != nil ? 1 : 0, privacy: .public)")
        guard let host, result.owner.handle_epoch == handleEpoch,
              pendingL2?.owner == result.owner, pendingL2?.stamp == s,
              result.owner.identity.generation == generation,
              result.owner.identity.composition_revision == compositionRevision,
              s.session_id == host.session, s.activation_id == host.activation,
              s.config_revision == configRevision,
              s.privacy_revision == (cloudPolicy?.consentRevision ?? 0) else {
            Self.log.error("[Coordinator] deliverL2 REJECT epoch=\(result.owner.handle_epoch == self.handleEpoch ? 1 : 0, privacy: .public) pendingOwner=\(self.pendingL2?.owner == result.owner ? 1 : 0, privacy: .public) pendingStamp=\(self.pendingL2?.stamp == s ? 1 : 0, privacy: .public) gen=\(result.owner.identity.generation, privacy: .public)/\(self.generation, privacy: .public) comp=\(result.owner.identity.composition_revision, privacy: .public)/\(self.compositionRevision, privacy: .public) sess=\(s.session_id == self.host?.session && s.activation_id == self.host?.activation ? 1 : 0, privacy: .public) cfg=\(s.config_revision, privacy: .public)/\(self.configRevision, privacy: .public) priv=\(s.privacy_revision, privacy: .public)/\(self.cloudPolicy?.consentRevision ?? 0, privacy: .public)")
            provider.cancel(result.owner)
            if deferredL2FollowUp?.owner == result.owner { deferredL2FollowUp = nil }
            return .finished
        }
        guard validateRecentHistory() else { return .finished }
        let now = clock()
        do {
            let batch = try bridge.deliverL2(result, now_ms: now)
            Self.log.info("[Coordinator] deliverL2 BRIDGE_RETURN effects=\(batch.effects.count, privacy: .public)")
            // A staged decode has no effects. Keep the pending history and wake until
            // the context score or terminal L2 publication consumes the same stamp.
            if result.kind == AIL2WireTag.localPinyinDecode, batch.effects.isEmpty { return .staged }
            let followUp = deferredL2FollowUp
            deferredL2FollowUp = nil
            handle(batch, now: now, trusted: false)
            // Replay only after the original delivery has passed Rust's gates and
            // consumed its pending stamp. Rust still owns token/time eligibility.
            if let followUp, followUp.owner == result.owner, pendingL2 == nil,
               result.owner.identity.generation == generation,
               result.owner.identity.input_epoch == inputEpoch,
               result.owner.identity.composition_revision == compositionRevision,
               currentL2Config?.aiEnabled == true, currentL2Config?.mode == .local,
               !cloudSecure, s.config_revision == configRevision,
               s.privacy_revision == (cloudPolicy?.consentRevision ?? 0) {
                fire(followUp.identity, kind: .debounce, deadline: followUp.deadline, token: followUp.token)
            }
        } catch {
            Self.log.error("[Coordinator] deliverL2 BRIDGE_THROW error=\(String(describing: error), privacy: .public)")
            // RustAIHostBridge 仅在原生投递成功后解码返回批次，此时请求槽已释放。
            finishLookup(result.owner, message: "补查失败")
            if error is AIL2WireError || error is AIWireError || error is RustFFIBackend.DeliveryCopyError {
                if pendingL2?.owner == result.owner { reset(reason: .providerFailure) }
            } else {
                rejectL2(result.owner)
            }
            reject(error)
        }
        return .finished
    }

    /// Typed L3 auto-correction delivery。stale/foreign/secure 结果零副作用丢弃。
    /// providerBody/hostRangeProof 只经 Rust `deliverAutoL3` 语义校验，Swift 不自行 validate。
    public func deliverL3(_ result: AIL3ResultDelivery) {
        guard let host, let bridge = bridge as? RustAIHostBridge else {
            provider.cancelL3(result.requestID, result.owner)
            return
        }
        let id = result.owner.identity
        guard result.owner.handle_epoch == handleEpoch,
              id.request_id == result.requestID,
              id.session_id == host.session,
              id.activation_token == host.activation,
              id.client_token == host.client,
              id.generation == generation,
              id.input_epoch == inputEpoch,
              id.composition_revision == compositionRevision,
              id.context_revision == contextRevision,
              provider.l3Admissible(),
              !cloudSecure else {
            provider.cancelL3(result.requestID, result.owner)
            revokeAutoL3(bridge, owner: result.owner)
            return
        }
        let now = clock()
        do {
            handle(try bridge.deliverAutoL3(owner: result.owner, requestID: result.requestID,
                                            providerBody: result.providerBody,
                                            hostRangeProof: result.hostRangeProof,
                                            atomicReady: result.atomicReady), now: now, trusted: false)
        } catch {
            rejectL3(result.owner)
            reject(error)
        }
    }

    /// L3 异步失败/超时：只作废本次 produced-span 登记，不重试、不二次派发。
    public func rejectL3(_ owner: AIRequestStamp) {
        guard let bridge = bridge as? RustAIHostBridge else { return }
        revokeAutoL3(bridge, owner: owner)
    }

    // MARK: - 安装与续写

    /// 契约 §11.2 固定入口：OrderInstall → owned RankInstalled → 同 tuple 展示 Frame。
    public func installPreparedOrder(_ prepared: OwnedPreparedOrder) throws -> InstallResult {
        try bridge.install(prepared)
    }

    /// 同一 publication 的所有选择源共用入口；preview 及旧 L1 payload 无选择授权。
    /// 保留完整请求戳调用一次 typed V2 selector，失败不回退到旧 index Select。
    public func selectV2Candidate(_ payload: CandidateSelectionPayload,
                                  visible: VisibleCandidateSnapshot,
                                  selectionIntent: SelectionIntent = .passive) -> FrameSnapshot? {
        guard let host, let publication = publisher?.currentV2Publication(),
              visible.isAIActive, visible.accepts(payload),
              payload.activation == host.activation,
              publication.stamp.activationToken == host.activation,
              publication.stamp.sessionID == host.session,
              publication.stamp.clientToken == host.client,
              publication.stamp.handleEpoch == handleEpoch,
              payload.displayRevision == publication.displayRevision,
              payload.generation == publication.receipt.frameGeneration,
              let stableID = payload.stableID,
              publication.stableID(forAbsolute: payload.absoluteIndex) == stableID else { return nil }
        do {
            let frame = try bridge.selectDisplayCandidate(
                stamp: V2PublicationAdapter.requestStamp(from: publication.stamp),
                displayRevision: publication.displayRevision,
                geometryRevision: publication.geometryRevision, stableID: stableID, selectionIntent: selectionIntent)
            guard frame.error == nil, frame.generation > payload.generation else {
                failV2Publication()
                return nil
            }
            publisher?.clearV2Order(.commit)
            clearContinuation()
            return frame
        } catch {
            reject(error)
            failV2Publication()
            return nil
        }
    }

    /// 契约 §11.2 固定入口：消费 nonce → Engine 恰一次选择 → 实际 commit 逐字节核对。
    /// 无论成功与否，续写都已终态（nonce 不复用、不重试）。
    public func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws
        -> ContinuationAcceptResult {
        clearContinuation()
        return try bridge.acceptContinuation(ready, stamp: stamp)
    }

    /// 续写上屏的真实平台回执；失败/未知不重做选择或插入。接受动作推进 generation（产品稿 §7），
    /// 回执仍携带已消费 nonce 的续写身份。
    public func recordContinuationPublication(_ accepted: ContinuationAcceptResult, receipt: OwnCommitReceipt?) {
        recordContinuationPublication(accepted, outcome: receipt == nil ? .unknown : .success, receipt: receipt)
    }

    public func recordContinuationPublication(_ accepted: ContinuationAcceptResult, outcome: AICommitOutcome,
                                              receipt: OwnCommitReceipt? = nil) {
        guard host != nil else { return }
        cloudOwnCommitVerified = false
        invalidateCloudRequests()
        segmentCounter &+= 1
        let advanced = advance(frameGeneration: accepted.frame.generation)
        let base = accepted.stamp.identity
        let id = AIIdentity(session_id: base.session_id, generation: advanced.generation, request_id: base.request_id,
            cohort_id: base.cohort_id, client_token: base.client_token, activation_token: base.activation_token,
            input_epoch: advanced.input_epoch, composition_revision: base.composition_revision,
            context_revision: base.context_revision, candidate_revision: base.candidate_revision,
            publication_revision: base.publication_revision, anchor_revision: base.anchor_revision,
            frame_generation: base.frame_generation, transaction_id: base.transaction_id, apply_nonce: base.apply_nonce)
        let proof = outcome == .success ? receipt?.proof(segmentID: segmentCounter) : nil
        ingestKeyMetadata(.l1Commit(identity: id, kind: .continuationPublication,
                                    outcome: outcome, segment_id: segmentCounter, proof: proof), now_ms: clock())
    }

    /// 独立关闭控件 / 继续输入：消费续写显示，不产生 commit。
    public func dismissContinuation() {
        guard let ready else {
            clearContinuation()
            return
        }
        clearContinuation()
        run(.continuationDismiss(identity: ready.stamp.identity, continuation_nonce: ready.record.continuation_nonce),
            clock())
    }

    @discardableResult
    private func refreshExpiredUserHistory(now: UInt64) -> Bool {
        guard let expiresAt = userHistoryContext.expiresAt, now >= expiresAt else { return false }
        invalidateRecentHistory(now: now)
        return true
    }

    private func pushUserHistoryContext(force: Bool, now: UInt64) {
        guard host != nil else { return }
        let record = userHistoryContext.snapshot(mode: currentL2Config?.mode ?? .local)
        guard force || record != lastPushedContext else { return }
        let next = contextRevision &+ 1
        do {
            let id = identity(frameGeneration: 0, contextRevision: next)
            let batch = try bridge.process(.contextChanged(identity: id, context_revision: next, context: record),
                                           now_ms: now)
            contextRevision = next
            lastPushedContext = record
            handle(batch, now: now, trusted: true)
        } catch {
            reject(error)
        }
    }

    /// Edit and permission boundaries revoke the frozen evidence and any result that used it.
    func invalidateRecentHistory(now: UInt64? = nil) {
        let hadHistory = !userHistoryContext.isEmpty || lastPushedContext?.segments.isEmpty == false
        userHistoryContext.clear()
        guard hadHistory else { return }
        if let pendingL2, pendingL2.owner != historyRequestOwner { provider.cancel(pendingL2.owner) }
        cancelHistoryRequest()
        discardPendingL2Surface()
        pushUserHistoryContext(force: true, now: now ?? clock())
        publisher?.clearV2Order(.superseded)
    }

    /// Check asynchronous request boundaries and selection of a published L2 candidate.
    func validateRecentHistory() -> Bool {
        let now = clock()
        guard !refreshExpiredUserHistory(now: now) else { return false }
        guard let evidence = userHistoryContext.evidence else {
            return lastPushedContext?.segments.isEmpty != false
        }
        guard userHistoryEvidenceVerifier?(evidence.range, evidence.text) == true else {
            invalidateRecentHistory(now: now)
            return false
        }
        return true
    }

    func clearContinuation() {
        let wasShown = ready != nil || shown != nil
        ready = nil
        shown = nil
        if wasShown { publisher?.hideContinuation() }
    }

    private func run(_ event: AIEvent, _ now: UInt64) {
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBCoordinator")
        os_log(.info, log: logger, "[Coordinator] run: event type=%{public}@",
               String(describing: type(of: event)))
        guard host != nil else {
            os_log(.error, log: logger, "[Coordinator] run: host is nil, skipping")
            return
        }
        do {
            handle(try bridge.process(event, now_ms: now), now: now, trusted: true)
        } catch {
            reject(error)
        }
    }

    /// 拒收诊断：错误只含状态/阶段与静态说明，不含用户文本。
    func reject(_ error: any Error) {
        rejectedEvents &+= 1
        Self.log.error("track b event rejected: \(String(describing: error), privacy: .public)")
    }

    /// `now` = 取得 batch 的同一次 bridge 调用所用 now_ms；`trusted` 仅对本轮同步 Rust 事件为真。
    func handle(_ batch: OwnedAIBatch, now: UInt64, trusted: Bool) {
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBCoordinator")
        os_log(.info, log: logger, "[Coordinator] handle: batch.effects.count=%{public}d trusted=%{public}@",
               batch.effects.count, String(describing: trusted))
        for effect in batch.effects {
            // 展开冻结候选请求；取消、隐私清除及非候选功能仍按原路径处理。
            if publisher?.candidatesExpanded == true {
                switch effect {
                case .rankWake, .rankRequest, .rankPrepared, .rankRequestV2, .rankPreparedV2, .l2Request:
                    continue
                default: break
                }
            }
            os_log(.info, log: logger, "[Coordinator] effect case: %{public}@",
                   Mirror(reflecting: effect).children.first?.label ?? String(describing: effect))
            switch effect {
            case let .rankWake(id, kind, deadline, payload):
                if trusted, kind == AITimerKind.debounce.rawValue { rankWake = id }
                schedule(id, kind: kind, deadline: deadline, token: payload.timer_token)
            case let .rankRequest(id, _, _, payload):
                let config = frozenRequestConfig()
                guard admitRequest(id, config: config, now: now, trusted: trusted) else { continue }
                provider.rank(OwnedRankRequestV2(stamp: stamp(id), snapshot: payload.snapshot,
                    context: payload.context, requestConfig: config, witness: nil))
            case .continuationRequest, .continuationRequestV2:
                // 独立联想（association / continuation）生产入口已下线：compat decoder 仍保留
                // 该 effect，但协调器不再把它转成任何 provider 请求。
                clearContinuation()
                continue
            case let .cancelRequest(id, _, _, payload):
                if id.transaction_id != 0 {
                    rewriteCancelled?(stamp(id), payload.reason)
                } else {
                    provider.cancel(stamp(id))
                }
            case let .rankPrepared(id, _, _, order):
                installAndPublish(OwnedPreparedOrder(prepared_stamp: stamp(id), order: order))
            case .continuationReady, .hideContinuation:
                clearContinuation()
            case let .rankPreparedV2(id, _, _, prepared):
                installAndPublishV2(OwnedPreparedOrderV2(prepared_stamp: stamp(id), prepared: prepared))
            case let .rankRequestV2(id, _, _, payload, config, witness):
                guard admitRequest(id, config: config, now: now, trusted: trusted) else {
                    continue
                }
                provider.rank(OwnedRankRequestV2(stamp: stamp(id), snapshot: payload.snapshot,
                    context: payload.context, requestConfig: config, witness: witness))
            case .rankInstalledV2, .displayPreviewReadyV2:
                // preview/finalize 的结果由同步桥接事务消费。
                continue
            case let .staleDropped(id, _, _, stale):
                os_log(.error, log: logger, "[Coordinator] staleDropped request_id=%{public}llu reason=%{public}@",
                       id.request_id, String(describing: stale))
            case let .localUnavailable(id, _, _, rec):
                os_log(.error, log: logger, "[Coordinator] localUnavailable request_id=%{public}llu reason=%{public}@",
                       id.request_id, String(describing: rec))
            case .rankInstalled, .localBusy, .rewritePreview, .rewriteResult,
                 .applyContinuation, .applyRewrite, .rewriteRequest:
                // 诊断或由专门入口消费的 effect：此处不产生 UI/学习/新请求副作用。
                continue
            case let .l2Request(id, _, _, payload):
                func dx(_ why: String) {
                    os_log(.error, log: logger, "[Coordinator] L2REJECT %{public}@", why)
                    if trusted { reportL2Failure(id) }
                }
                guard trusted else {
                    dx("untrusted"); continue
                }
                // Rust 在派发时已撤销旧提升。复用同代次恢复路径，不清除新请求。
                if l2Overlay != nil {
                    l2Overlay = nil
                    publisher?.clearL2Overlay()
                }
                if publisher?.currentV2Publication() == nil {
                    publisher?.clearV2Order(.superseded)
                }
                guard let config = currentL2Config else {
                    dx("no-config"); continue
                }
                guard config.aiEnabled else {
                    dx("ai-disabled"); continue
                }
                guard payload.privacy != .local || localAIAllowed else {
                    dx("local-privacy-denied"); continue
                }
                // Exact L2 may run without document context after activation/reset. A context-bearing
                // request still requires a verified Lingxi-owned commit; this keeps continuation
                // evidence tied to a real readback while preserving pinyin-only cloud L2.
                guard config.mode != .cloud || cloudOwnCommitVerified || payload.payload.context == nil else {
                    dx("cloud-unverified-context"); continue
                }
                guard !cloudSecure else {
                    dx("cloud-secure"); continue
                }
                guard payload.privacy == (config.mode == .cloud ? .cloud : .local) else {
                    dx("privacy-mismatch payload=\(payload.privacy)"); continue
                }
                guard id.request_id == payload.request_id else {
                    dx("request-id-mismatch"); continue
                }
                guard let host else {
                    dx("no-host"); continue
                }
                guard id.session_id == host.session,
                      id.activation_token == host.activation,
                      id.client_token == host.client else {
                    dx("host-mismatch"); continue
                }
                guard id.generation == generation else {
                    dx("generation-mismatch id=\(id.generation) cur=\(generation)"); continue
                }
                guard id.input_epoch == inputEpoch else {
                    dx("epoch-mismatch id=\(id.input_epoch) cur=\(inputEpoch)"); continue
                }
                guard id.composition_revision == compositionRevision else {
                    dx("composition-mismatch id=\(id.composition_revision) cur=\(compositionRevision)"); continue
                }
                guard payload.stamp.config_revision == configRevision else {
                    dx("config-rev-mismatch id=\(payload.stamp.config_revision) cur=\(configRevision)"); continue
                }
                let expectedPrivacyRev = cloudPolicy?.consentRevision ?? 0
                guard payload.stamp.privacy_revision == expectedPrivacyRev else {
                    dx("privacy-rev-mismatch id=\(payload.stamp.privacy_revision) cur=\(expectedPrivacyRev)"); continue
                }
                let now = clock()
                guard payload.deadline_ms > now else {
                    dx("deadline-passed"); continue
                }
                if payload.payload.context != nil {
                    guard id.context_revision == contextRevision, validateRecentHistory() else {
                        dx("stale-history"); continue
                    }
                }
                os_log(.error, log: logger,
                       "[Coordinator] L2ACCEPT -> provider.l2 request_id=%{public}llu generation=%{public}llu timing_eligible=%{public}d association_mode=%{public}@ context=%{public}d",
                       payload.request_id, payload.generation, payload.payload.timing_eligible ? 1 : 0,
                       String(describing: payload.payload.association_mode),
                       payload.payload.context == nil ? 0 : 1)
                let owner = stamp(id)
                deferredL2FollowUp = nil
                pendingL2 = (owner, payload.stamp,
                             payload.privacy == .local && !payload.payload.timing_eligible, payload.deadline_ms)
                historyRequestOwner = payload.payload.context == nil ? nil : owner
                provider.l2(payload, owner)
            case let .l2Overlay(id, overlay):
                Self.log.error("[Coordinator] effect l2Overlay cands=\(overlay.candidates.count, privacy: .public) gen=\(id.generation, privacy: .public) curGen=\(self.generation, privacy: .public)")
                guard let pending = pendingL2, pending.owner == stamp(id),
                      pending.stamp == overlay.stamp,
                      id.generation == generation, overlay.stamp.config_revision == configRevision,
                      overlay.stamp.privacy_revision == (cloudPolicy?.consentRevision ?? 0) else {
                    // stale / 乱序 / 未知回传：不得触碰当前（可能更新的）pending。
                    os_log(.debug, log: logger, "[Coordinator] stale l2Overlay ignored")
                    continue
                }
                // 原子终结：同一个 L2 请求只允许生效一次，重复/迟到结果不再匹配。
                pendingL2 = nil
                // 仅提升、无补充的结果也可能在 Rust 留下待发布的投影。
                l2Overlay = overlay.candidates.isEmpty && overlay.tokenIDs.isEmpty ? nil : overlay
                publishingManualLookup = lookupFeedbackOwner == pending.owner
                defer { publishingManualLookup = false }
                switch publisher?.publishL2Overlay(overlay) ?? .failed {
                case .displayed: finishLookup(pending.owner, message: nil)
                case .unchanged: finishLookup(pending.owner, message: "没有新增")
                case .failed:
                    let feedback = lookupFeedbackOwner == pending.owner ? lookupFeedback : nil
                    lookupFeedback = nil
                    // 发布失败只终结本次 L2；不得降级成 L1 下标选择或重置 L1。
                    l2Overlay = nil
                    publisher?.clearL2Overlay()
                    reset(reason: .providerFailure)
                    lookupFeedback = feedback
                    feedback?("补查失败")
                }
            case let .l3Auto(id, effect):
                guard let host, id.session_id == host.session, id.activation_token == host.activation,
                      id.client_token == host.client else { continue }
                handleAutoL3(effect, owner: stamp(id))
            case let .l2Wake(id, l2Generation, deadline):
                guard trusted else { continue }
                let owner = stamp(id)
                os_log(.info, log: logger,
                       "[Coordinator] L2WAKE_SCHEDULE request_id=%{public}llu generation=%{public}llu deadline=%{public}llu now=%{public}llu",
                       owner.identity.request_id, owner.identity.generation, deadline, clock())
                let boundaryEpoch = inputSchemeBoundaryEpoch
                timers.schedule(after: deadline > clock() ? deadline - clock() : 0) { [weak self] in
                    guard let self, self.inputSchemeBoundaryEpoch == boundaryEpoch,
                          let current = self.idleStamp(),
                          current.identity.generation == owner.identity.generation,
                          current.identity.activation_token == owner.identity.activation_token else { return }
                    let now = self.clock()
                    guard self.validateRecentHistory() else { return }
                    os_log(.info, log: logger,
                           "[Coordinator] L2WAKE_FIRE request_id=%{public}llu generation=%{public}llu deadline=%{public}llu now=%{public}llu",
                           owner.identity.request_id, owner.identity.generation, deadline, now)
                    do {
                        self.handle(try self.bridge.l2Timer(owner: owner, generation: l2Generation,
                            deadline: deadline, now_ms: now), now: now, trusted: true)
                    } catch { self.reject(error) }
                }
            }
        }
    }

    private func handleAutoL3(_ effect: AIL3AutoEffect, owner: AIRequestStamp) {
        guard let bridge = bridge as? RustAIHostBridge else { return }
        switch effect {
        case let .wake(id, due, deadline):
            let boundaryEpoch = inputSchemeBoundaryEpoch
            for time in [due, deadline] {
                timers.schedule(after: time > clock() ? time - clock() : 0) { [weak self] in
                    guard let self, self.inputSchemeBoundaryEpoch == boundaryEpoch,
                          let current = self.idleStamp(),
                          current.identity.session_id == owner.identity.session_id,
                          current.identity.activation_token == owner.identity.activation_token else { return }
                    do { self.handle(try bridge.l3AutoTimer(owner: owner, requestID: id, due: due,
                        deadline: deadline), now: self.clock(), trusted: true) }
                    catch { self.reject(error) }
                }
            }
        case .request:
            // 当前生产端口无可用自动 L3 backend；拒绝即取消，不能落回旧 rewrite。
            if cloudSecure || !provider.l3(effect, owner) { revokeAutoL3(bridge, owner: owner) }
        case let .cancel(id): provider.cancelL3(id, owner)
        case .atomicReplace:
            // IMK 能力 unavailable，禁止 decode 后直接 insertText。未来真实 adapter 才能消费 127。
            revokeAutoL3(bridge, owner: owner)
        }
    }
    private func invalidateAutoL3(reason: UInt32) {
        provider.invalidateL3()
        guard let bridge = bridge as? RustAIHostBridge, let owner = idleStamp() else { return }
        do { handle(try bridge.invalidateProducedSpans(owner: owner, reason: reason), now: clock(), trusted: true) }
        catch { reject(error) }
    }

    private func revokeAutoL3(_ bridge: RustAIHostBridge, owner: AIRequestStamp) {
        do { handle(try bridge.invalidateProducedSpans(owner: owner, reason: 8), now: clock(), trusted: true) }
        catch { reject(error) }
    }

    private func cancelHistoryRequest() {
        guard let owner = historyRequestOwner else { return }
        historyRequestOwner = nil
        provider.cancel(owner)
    }

    func invalidateCloudRequests() {
        historyRequestOwner = nil
        provider.invalidate()
        discardPendingL2Surface()
    }

    /// 只丢弃本地可见的 L2 状态，不取消已在飞行中的网络请求。
    /// 用于「输入继续推进」这类不应否决已发请求的场景；结果仍由身份校验拦截。
    func discardPendingL2Surface() {
        rankWake = nil
        dismissLookup()
        deferredL2FollowUp = nil
        pendingL2 = nil
        l2Overlay = nil
        publisher?.clearL2Overlay()
    }

    /// 导航冻结迟到 AI：取消在途请求并丢弃其回传，但**不**清已发布 overlay，
    /// 保证当前合法 L2 补充候选仍可用 Space 提交。
    public func freezePendingL2() {
        freezePendingForNavigation()
    }

    private func freezePendingForNavigation() {
        rankWake = nil
        dismissLookup()
        historyRequestOwner = nil
        provider.invalidate()
        deferredL2FollowUp = nil
        pendingL2 = nil
    }

    /// Provider 失败/超时只关闭本次请求和 overlay，不触发重试或切换 Provider。
    public func rejectL2(_ owner: AIRequestStamp, unavailable: Bool = false) {
        if historyRequestOwner == owner { historyRequestOwner = nil }
        guard pendingL2?.owner == owner else { return }
        finishLookup(owner, message: unavailable ? "当前无法补查" : "补查失败")
        provider.cancel(owner)
        deferredL2FollowUp = nil
        pendingL2 = nil
        l2Overlay = nil
        publisher?.clearL2Overlay()
        reportL2Failure(owner.identity)
    }

    private func reportL2Failure(_ identity: AIIdentity) {
        // Only the failed request is released. A delayed callback cannot reset its replacement.
        do { _ = try bridge.process(.reset(identity: identity, reason: .providerFailure), now_ms: clock()) }
        catch { reject(error) }
    }

    /// 从最近一次 `L2ConfigV2` 取出冻结的 `L2RequestConfigV2`；未推送配置时按
    /// `local` 兜底（保留尚未启用 V2 配置的生产兼容路径）。
    private func frozenRequestConfig() -> L2RequestConfigV2 {
        if let c = currentL2Config {
            return L2RequestConfigV2(
                mode: c.mode,
                configRevision: c.configRevision,
                capabilityRevision: c.capabilityRevision,
                localModelIdentity: c.localModelIdentity
            )
        }
        return L2RequestConfigV2(
            mode: .local,
            configRevision: configRevision,
            capabilityRevision: 0,
            localModelIdentity: nil
        )
    }

    private func schedule(_ id: AIIdentity, kind: UInt32, deadline: UInt64, token: UInt64) {
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBCoordinator")
        guard let timerKind = AITimerKind(rawValue: kind) else {
            os_log(.error, log: logger, "[Timer] schedule FAILED: unknown kind=%{public}u", kind)
            return
        }
        let now = clock()
        let delay = deadline > now ? deadline - now : 0
        os_log(.error, log: logger, "[Timer] schedule kind=%{public}@ delay=%{public}llu token=%{public}llu",
               String(describing: timerKind), delay, token)
        timers.schedule(after: delay) { [weak self] in
            self?.fire(id, kind: timerKind, deadline: deadline, token: token)
        }
    }

    /// 平台 Timer 早到则按剩余时间重排；只送已登记的 token 与绝对 deadline。
    private func fire(_ id: AIIdentity, kind: AITimerKind, deadline: UInt64, token: UInt64) {
        let logger = OSLog(subsystem: "com.lingxi.inputmethod", category: "TrackBCoordinator")
        let now = clock()
        os_log(.error, log: logger, "[Timer] fire kind=%{public}@ deadline=%{public}llu now=%{public}llu token=%{public}llu",
               String(describing: kind), deadline, now, token)
        guard now >= deadline else {
            os_log(.error, log: logger, "[Timer] fire TOO EARLY, reschedule")
            schedule(id, kind: kind.rawValue, deadline: deadline, token: token)
            return
        }
        // The short-input follow-up must not replace an in-flight Local exact.
        // Retain its original token, identity and deadline; never restamp a result.
        if kind == .debounce, let pending = pendingL2, pending.deferFollowUp,
           now < pending.deadline, currentL2Config?.aiEnabled == true,
           currentL2Config?.mode == .local, !cloudSecure,
           pending.stamp.config_revision == configRevision,
           pending.stamp.privacy_revision == (cloudPolicy?.consentRevision ?? 0),
           id.session_id == pending.owner.identity.session_id,
           id.activation_token == pending.owner.identity.activation_token,
           id.client_token == pending.owner.identity.client_token,
           id.cohort_id == pending.owner.identity.cohort_id,
           id.candidate_revision == pending.owner.identity.candidate_revision,
           id.context_revision == pending.owner.identity.context_revision,
           id.generation == pending.owner.identity.generation, id.generation == generation,
           id.input_epoch == pending.owner.identity.input_epoch, id.input_epoch == inputEpoch,
           id.composition_revision == pending.owner.identity.composition_revision,
           id.composition_revision == compositionRevision {
            deferredL2FollowUp = (pending.owner, id, deadline, token)
            return
        }
        os_log(.error, log: logger, "[Timer] fire EXECUTE run(.timer(...))")
        run(.timer(identity: id, timer_kind: kind, deadline_ms: deadline, timer_token: token), now)
    }

    /// RankPrepared → 几何预构建 → 同步 install → 展示真实同 tuple Frame → OrderPublished。
    /// 安装被拒（用户导航/stale）保留当前 L1 视图；安装后发布失败终态关闭 cohort，不重试。
    private func installAndPublish(_ prepared: OwnedPreparedOrder) {
        guard let publisher else {
            reset(reason: .publicationFailed)
            return
        }
        // 几何预检失败也必须终结 RankPrepared cohort；不能把 prepared 留在 Rust
        // 里等待一个已经不会到来的 OrderPublished。
        guard publisher.canPublishInstalledOrder(prepared) else {
            reset(reason: .publicationFailed)
            // 当前 host 可能仍有上一轮的已安装排序；Reset 后也须同步显示视图。
            publisher.resetAfterPublicationFailure()
            return
        }
        let result: InstallResult
        do {
            result = try installPreparedOrder(prepared)
        } catch {
            // 闸门拒绝（用户导航/stale）或 ABI 失败：保留当前 L1 视图，不重试。
            reject(error)
            return
        }
        guard let installed = Self.installedIdentity(result.batch) else { return }
        publicationRevision = result.receipt.publication_revision
        guard let publication = publisher.publishInstalledFrame(result.frame) else {
            // 先由 Rust 撤销已安装排序，再取 L1 刷新帧；反序会读回 AI 顺序。
            // 恢复只显示候选，不清 composition、不重放 commit、不重试 cohort。
            reset(reason: .publicationFailed)
            publisher.resetAfterPublicationFailure()
            return
        }
        geometryRevision = geometryRevision == UInt64.max ? 1 : geometryRevision + 1
        run(.orderPublished(identity: installed, prepared_request_id: result.receipt.prepared_request_id,
                            publication_revision: result.receipt.publication_revision,
                            frame_generation: publication.frameGeneration,
                            geometry_revision: geometryRevision), clock())
    }

    // MARK: - Task 31：V2 owned publication 安装与发布

    /// RankPreparedV2 → 最多 3 轮几何收敛（includeCorrections=true）→ 1 轮 rank-only
    /// 回退（includeCorrections=false）→ 仍不收敛则清 pending；任一阶段失败按
    /// `publicationFailed` 走 L1 恢复，不重试 cohort。
    private func installAndPublishV2(_ owned: OwnedPreparedOrderV2) {
        guard let publisher, var pageCount = publisher.initialV2PageCount(), pageCount > 0 else {
            failV2Publication()
            return
        }
        for includeCorrections in [true, true, true, false] {
            guard geometryRevision < UInt64.max else { failV2Publication(); return }
            geometryRevision += 1
            guard publisher.canPublishV2Order(owned, geometryRevision: geometryRevision) else {
                failV2Publication()
                return
            }
            do {
                let preview = try bridge.previewDisplay(owned, firstPageCount: pageCount,
                    geometryRevision: geometryRevision, includeCorrections: includeCorrections)
                guard preview.stamp == owned.prepared_stamp,
                      preview.preview.first_page_count == pageCount,
                      preview.preview.geometry_revision == geometryRevision,
                      preview.preview.include_corrections == includeCorrections,
                      let measured = publisher.measureV2Preview(preview), measured > 0 else {
                    failV2Publication()
                    return
                }
                if measured == pageCount {
                    finalizeAndPublishV2(preview, publisher: publisher)
                    return
                }
                pageCount = measured
            } catch {
                reject(error)
                failV2Publication()
                return
            }
        }
        failV2Publication()
    }

    func failV2Publication() {
        reset(reason: .publicationFailed)
        publisher?.resetAfterPublicationFailure()
    }

    private func finalizeAndPublishV2(_ preview: OwnedDisplayPreviewV2, publisher: any TrackBPublishing) {
        do {
            let installed = try bridge.finalizeDisplay(preview)
            guard installed.order.geometryRevision == preview.preview.geometry_revision,
                  installed.order.firstPageCount == preview.preview.first_page_count,
                  installed.order.displayRevision == preview.preview.display_revision,
                  installed.order.candidates.count == preview.preview.candidates.count,
                  zip(installed.order.candidates, preview.preview.candidates).allSatisfy({
                      $0.stableID == $1.stable_id && $0.text == $1.text && $0.source == $1.source
                  }),
                  case let .success(publication) = V2PublicationAdapter.assemble(
                    result: installed, handleEpoch: handleEpoch, highlight: installed.frame.highlight,
                    totalCount: UInt32(installed.order.candidates.count)) else {
                failV2Publication()
                return
            }
            publicationRevision = installed.receipt.publication_revision
            if installed.order.candidates.first?.source == .correction { clearContinuation() }
            guard publisher.publishV2Order(publication, frame: installed.frame) else {
                failV2Publication()
                return
            }
            run(.orderPublished(identity: installed.batch.identity,
                prepared_request_id: installed.receipt.prepared_request_id,
                publication_revision: installed.receipt.publication_revision,
                frame_generation: installed.receipt.frame_generation,
                geometry_revision: installed.order.geometryRevision), clock())
        } catch {
            reject(error)
            failV2Publication()
        }
    }

    private static func installedIdentity(_ batch: OwnedAIBatch) -> AIIdentity? {
        for effect in batch.effects {
            if case let .rankInstalled(id, _, _, _) = effect { return id }
        }
        return nil
    }

    func stamp(_ id: AIIdentity) -> AIRequestStamp {
        AIRequestStamp(handle_epoch: handleEpoch, identity: id)
    }

    private func advance(frameGeneration: UInt64) -> AIIdentity {
        generation &+= 1
        inputEpoch &+= 1
        cloudTrustedRevisions = (0, 0)
        refreshCloudFacts()
        return identity(frameGeneration: frameGeneration)
    }

    private func identity(frameGeneration: UInt64) -> AIIdentity {
        identity(frameGeneration: frameGeneration, contextRevision: contextRevision)
    }

    /// `contextRevision` 参数只用于 `ContextChanged`：该事件的 wire identity 必须携带
    /// 本次要推进到的 revision，与 payload 严格一致；其余事件使用当前对账值。
    private func identity(frameGeneration: UInt64, contextRevision: UInt64) -> AIIdentity {
        AIIdentity(session_id: host?.session ?? 0, generation: generation, request_id: 0, cohort_id: 0,
                   client_token: host?.client ?? 0, activation_token: host?.activation ?? 0,
                   input_epoch: inputEpoch, composition_revision: compositionRevision,
                   context_revision: contextRevision,
                   candidate_revision: 0, publication_revision: publicationRevision,
                   anchor_revision: publicationRevision, frame_generation: frameGeneration,
                   transaction_id: 0, apply_nonce: 0)
    }
}
