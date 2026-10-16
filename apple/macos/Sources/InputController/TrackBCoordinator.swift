import AIHostBridge
import AIProvider
import CandidatePanelController
import Dispatch
import Foundation
import HostSupport
import OSLog
import RustHostBridge

/// Provider 物理派发端口：生产经 ``AIProviderDispatcher``（进程唯一 FM slot），测试同步记录。
/// 只传 owned V2 请求（Task 5/8）；结果另经 ``TrackBCoordinator/deliver(_:)`` 回到 MainActor。
///
/// 端口上的 V2 请求带 **冻结的** `requestConfig`（mode / configRevision /
/// capabilityRevision / localModelIdentity）：由 TrackBCoordinator 在派发时从
/// ``L2ConfigV2`` 取一次快照后写入；cancel / revoke 严格按原 stamp 查原 Provider，
/// 绝不读当前模式去取消别的请求。
public struct TrackBProviderPort: Sendable {
    public let rank: @Sendable (OwnedRankRequestV2) -> Void
    public let continuation: @Sendable (OwnedContinuationRequestV2) -> Void
    public let cancel: @Sendable (AIRequestStamp) -> Void
    public let revoke: @Sendable (UInt64) -> Void

    public init(rank: @escaping @Sendable (OwnedRankRequestV2) -> Void,
                continuation: @escaping @Sendable (OwnedContinuationRequestV2) -> Void,
                cancel: @escaping @Sendable (AIRequestStamp) -> Void,
                revoke: @escaping @Sendable (UInt64) -> Void) {
        self.rank = rank
        self.continuation = continuation
        self.cancel = cancel
        self.revoke = revoke
    }

    /// 生产端口：每次派发一个 Task 进入 dispatcher actor；取消先于占 slot 到达由 slot 墓碑兜底。
    public static func dispatching(_ dispatcher: AIProviderDispatcher) -> TrackBProviderPort {
        TrackBProviderPort(
            rank: { request in Task { await dispatcher.submitRankV2(request) } },
            continuation: { request in Task { await dispatcher.submitContinuationV2(request) } },
            cancel: { stamp in Task { await dispatcher.cancel(stamp) } },
            revoke: { epoch in Task { await dispatcher.revoke(handleEpoch: epoch) } }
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

/// 输入控制器侧的发布面：几何预构建、同 tuple 帧展示、续写独立区。全部只显示，不写文档。
@MainActor
public protocol TrackBPublishing: AnyObject {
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
}

/// AI 能力配置；默认全关（真实端侧模型运行需用户单独授权后再开启）。
/// `cloudPolicy`：Disabled（缺省）、MockOnly、Cloud（用户授权的 Wokey，见契约 §13）。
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

    private let bridge: any AIHostBridgeProtocol
    private let handleEpoch: UInt64
    private let provider: TrackBProviderPort
    private let timers: any TrackBTimerScheduling
    private let clock: Clock
    public weak var publisher: (any TrackBPublishing)?

    private var host: (session: UInt64, activation: UInt64, client: UInt64)?
    private var generation: UInt64 = 0
    private var inputEpoch: UInt64 = 0
    private var compositionRevision: UInt64 = 1
    private var publicationRevision: UInt64 = 1
    /// 当前配置修订（C 预览与确认须匹配）。
    public private(set) var configRevision: UInt64 = 0
    /// Task 6/8：最近一次 `L2ConfigV2`；派发 V2 请求时从中取出冻结的 mode /
    /// capabilityRevision / localModelIdentity 写入 `L2RequestConfigV2`。
    private var currentL2Config: L2ConfigV2?
    private var segmentCounter: UInt64 = 0
    private var displayToken: UInt64 = 0
    private var geometryRevision: UInt64 = 0
    private var shown: UInt64?
    /// Rust/codec 拒收的事件数（诊断用；只计数，不记录用户文本）。
    public private(set) var rejectedEvents = 0
    /// 当前可接受的续写（Rust 校验后的 ContinuationReady）与其 retained stamp。
    public private(set) var ready: (record: AIContinuationRecord, stamp: AIRequestStamp)?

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
    public func route(_ batch: OwnedAIBatch) {
        handle(batch)
    }

    /// 当前展示中的续写 token（宿主据此拒绝旧面板动作）。
    public var visibleContinuationToken: UInt64? { ready == nil ? nil : shown }

    // MARK: - 生命周期

    public func activate(session: UInt64, activation: UInt64, client: UInt64, config: TrackBConfig, secure: Bool) {
        host = (session, activation, client)
        currentL2Config = nil
        let id = advance(frameGeneration: 0)
        let now = clock()
        run(.activate(identity: id, activation_token: activation, client_token: client, session_id: session), now)
        configRevision &+= 1
        run(.configChanged(identity: identity(frameGeneration: 0), config_revision: configRevision,
                           provider_capability_revision: 1, local_enabled: config.localEnabled,
                           continuation_enabled: config.continuationEnabled, cloud_policy: config.cloudPolicy), now)
        if secure { run(.secureChanged(identity: identity(frameGeneration: 0), secure: true), now) }
    }

    public func deactivate() {
        guard let host else { return }
        clearContinuation()
        publisher?.clearV2Order(.deactivated)
        run(.deactivate(identity: identity(frameGeneration: 0), activation_token: host.activation,
                        reason: .deactivate), clock())
        timers.cancelAll()
        self.host = nil
    }

    /// host 销毁：撤销全部回调并请求取消；物理 slot 仍待返回才释放。
    public func revoke() {
        clearContinuation()
        publisher?.clearV2Order(.deactivated)
        timers.cancelAll()
        provider.revoke(handleEpoch)
        host = nil
    }

    // MARK: - 宿主事实

    /// L1 已处理的组成变化（键入/删除）：撤销可见续写，推进 generation，发 O(1) metadata。
    public func compositionChanged(_ input: TrackBInput, frameGeneration: UInt64) {
        guard host != nil else { return }
        dismissContinuation()
        publisher?.clearV2Order(.compositionChange)
        compositionRevision &+= 1
        let id = advance(frameGeneration: frameGeneration)
        switch input {
        case let .key(kind):
            ingestKeyMetadata(.keyInput(identity: id, key: kind, metadata_generation: id.generation), now_ms: clock())
        case .delete:
            ingestKeyMetadata(.delete(identity: id, count: 1), now_ms: clock())
        }
    }

    /// 普通 L1 上屏的平台回执（OwnCommit）；`outcome` 只能来自真实平台结果，不伪造 proof。
    public func committed(frameGeneration: UInt64, outcome: AICommitOutcome) {
        guard host != nil else { return }
        dismissContinuation()
        publisher?.clearV2Order(.commit)
        segmentCounter &+= 1
        let id = advance(frameGeneration: frameGeneration)
        ingestKeyMetadata(.l1Commit(identity: id, kind: .ownCommit, outcome: outcome,
                                    segment_id: segmentCounter, proof: nil), now_ms: clock())
    }

    /// 普通 L1 用户导航。V2 导航尚未接入时必须终结旧 publication；
    /// 不能用会清空 cohort/request 的 idle identity 重绑 mixed 表。
    public func navigated(displayIndex: UInt32, kind: AINavKind, frameGeneration: UInt64) {
        guard host != nil else { return }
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
        clearContinuation()
        publisher?.clearV2Order(.reset)
        ingestKeyMetadata(.reset(identity: identity(frameGeneration: 0), reason: reason), now_ms: clock())
    }

    public func secureChanged(_ secure: Bool) {
        guard host != nil else { return }
        if secure {
            clearContinuation()
            publisher?.clearV2Order(.secureInputEntered)
        }
        ingestKeyMetadata(.secureChanged(identity: identity(frameGeneration: 0), secure: secure), now_ms: clock())
    }

    // MARK: - Task 6：L2 配置（V2 envelope；不接 V1 兼容）

    /// 推送一次 ConfigChangedV2。`configRevision` 来自 `L2ConfigV2.configRevision`，
    /// 每次调用 +1；Rust 端据此撤销旧 revision 的 in-flight 请求。
    /// `host == nil` 时直接返回（未激活不发送），已拒绝事件计入 `rejectedEvents`。
    public func updateL2Config(_ config: L2ConfigV2, now_ms: UInt64) {
        guard host != nil else { return }
        let id = identity(frameGeneration: 0)
        do {
            let batch = try bridge.process(.configChangedV2(identity: id, config: config), now_ms: now_ms)
            configRevision = config.configRevision
            currentL2Config = config
            publisher?.clearV2Order(.superseded)
            handle(batch)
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
            handle(try bridge.deliver(result, now_ms: now))
        } catch {
            reject(error)
        }
    }

    // MARK: - 安装与续写

    /// 契约 §11.2 固定入口：OrderInstall → owned RankInstalled → 同 tuple 展示 Frame。
    public func installPreparedOrder(_ prepared: OwnedPreparedOrder) throws -> InstallResult {
        try bridge.install(prepared)
    }

    /// 同一 publication 的所有选择源共用入口；preview 及旧 L1 payload 无选择授权。
    /// 保留完整请求戳调用一次 typed V2 selector，失败不回退到旧 index Select。
    public func selectV2Candidate(_ payload: CandidateSelectionPayload,
                                  visible: VisibleCandidateSnapshot) -> FrameSnapshot? {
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
                geometryRevision: publication.geometryRevision, stableID: stableID)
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
    public func recordContinuationPublication(_ accepted: ContinuationAcceptResult, outcome: AICommitOutcome) {
        guard host != nil else { return }
        segmentCounter &+= 1
        let advanced = advance(frameGeneration: accepted.frame.generation)
        let base = accepted.stamp.identity
        let id = AIIdentity(session_id: base.session_id, generation: advanced.generation, request_id: base.request_id,
            cohort_id: base.cohort_id, client_token: base.client_token, activation_token: base.activation_token,
            input_epoch: advanced.input_epoch, composition_revision: base.composition_revision,
            context_revision: base.context_revision, candidate_revision: base.candidate_revision,
            publication_revision: base.publication_revision, anchor_revision: base.anchor_revision,
            frame_generation: base.frame_generation, transaction_id: base.transaction_id, apply_nonce: base.apply_nonce)
        ingestKeyMetadata(.l1Commit(identity: id, kind: .continuationPublication,
                                    outcome: outcome, segment_id: segmentCounter, proof: nil), now_ms: clock())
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

    // MARK: - 内部

    private func clearContinuation() {
        let wasShown = ready != nil || shown != nil
        ready = nil
        shown = nil
        if wasShown { publisher?.hideContinuation() }
    }

    private func run(_ event: AIEvent, _ now: UInt64) {
        guard host != nil else { return }
        do {
            handle(try bridge.process(event, now_ms: now))
        } catch {
            reject(error)
        }
    }

    /// 拒收诊断：错误只含状态/阶段与静态说明，不含用户文本。
    private func reject(_ error: any Error) {
        rejectedEvents &+= 1
        Self.log.debug("track b event rejected: \(String(describing: error), privacy: .public)")
    }

    private func handle(_ batch: OwnedAIBatch) {
        for effect in batch.effects {
            switch effect {
            case let .rankWake(id, kind, deadline, payload):
                schedule(id, kind: kind, deadline: deadline, token: payload.timer_token)
            case let .rankRequest(id, _, _, payload):
                let request = OwnedRankRequestV2(
                    stamp: stamp(id),
                    snapshot: payload.snapshot,
                    context: payload.context,
                    requestConfig: self.frozenRequestConfig(),
                    witness: nil
                )
                provider.rank(request)
            case let .continuationRequest(id, _, _, payload):
                let request = OwnedContinuationRequestV2(
                    stamp: stamp(id),
                    anchor: payload.anchor,
                    context: payload.context,
                    requestConfig: self.frozenRequestConfig()
                )
                provider.continuation(request)
            case let .cancelRequest(id, _, _, payload):
                if id.transaction_id != 0 {
                    rewriteCancelled?(stamp(id), payload.reason)
                } else {
                    provider.cancel(stamp(id))
                }
            case let .rankPrepared(id, _, _, order):
                installAndPublish(OwnedPreparedOrder(prepared_stamp: stamp(id), order: order))
            case let .continuationReady(id, _, _, record):
                show(record, stamp: stamp(id))
            case .hideContinuation:
                clearContinuation()
            case let .rankPreparedV2(id, _, _, prepared):
                installAndPublishV2(OwnedPreparedOrderV2(prepared_stamp: stamp(id), prepared: prepared))
            case let .rankRequestV2(id, _, _, payload, config, witness):
                provider.rank(OwnedRankRequestV2(stamp: stamp(id), snapshot: payload.snapshot,
                    context: payload.context, requestConfig: config, witness: witness))
            case let .continuationRequestV2(id, _, _, payload, config):
                provider.continuation(OwnedContinuationRequestV2(stamp: stamp(id), anchor: payload.anchor,
                    context: payload.context, requestConfig: config))
            case .rankInstalledV2, .displayPreviewReadyV2:
                // preview/finalize 的结果由同步桥接事务消费。
                continue
            case .rankInstalled, .localBusy, .localUnavailable, .staleDropped, .rewritePreview, .rewriteResult,
                 .applyContinuation, .applyRewrite, .rewriteRequest:
                // 诊断或由专门入口消费的 effect：此处不产生 UI/学习/新请求副作用。
                continue
            }
        }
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
        guard let timerKind = AITimerKind(rawValue: kind) else { return }
        let now = clock()
        timers.schedule(after: deadline > now ? deadline - now : 0) { [weak self] in
            self?.fire(id, kind: timerKind, deadline: deadline, token: token)
        }
    }

    /// 平台 Timer 早到则按剩余时间重排；只送已登记的 token 与绝对 deadline。
    private func fire(_ id: AIIdentity, kind: AITimerKind, deadline: UInt64, token: UInt64) {
        let now = clock()
        guard now >= deadline else {
            schedule(id, kind: kind.rawValue, deadline: deadline, token: token)
            return
        }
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

    private func show(_ record: AIContinuationRecord, stamp: AIRequestStamp) {
        clearContinuation()
        displayToken &+= 1
        ready = (record, stamp)
        shown = displayToken
        publisher?.showContinuation(ContinuationDisplay(prefix: record.anchor.expected_commit,
                                                        suffix: record.suffix, token: displayToken))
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

    private func failV2Publication() {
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

    private func stamp(_ id: AIIdentity) -> AIRequestStamp {
        AIRequestStamp(handle_epoch: handleEpoch, identity: id)
    }

    private func advance(frameGeneration: UInt64) -> AIIdentity {
        generation &+= 1
        inputEpoch &+= 1
        return identity(frameGeneration: frameGeneration)
    }

    private func identity(frameGeneration: UInt64) -> AIIdentity {
        AIIdentity(session_id: host?.session ?? 0, generation: generation, request_id: 0, cohort_id: 0,
                   client_token: host?.client ?? 0, activation_token: host?.activation ?? 0,
                   input_epoch: inputEpoch, composition_revision: compositionRevision, context_revision: 0,
                   candidate_revision: 0, publication_revision: publicationRevision,
                   anchor_revision: publicationRevision, frame_generation: frameGeneration,
                   transaction_id: 0, apply_nonce: 0)
    }
}
