import AIHostBridge
import Foundation

/// C 最后闸门所需的宿主事实快照（MainActor 同段读取）。原文只在这里与 MainActor 受限上下文中出现。
public struct TrackCGateState: Equatable, Sendable {
    public let secure: Bool
    public let activation: UInt64
    public let client: UInt64
    public let selection: AIUtf16Span?
    public let selectedText: String?
    public let configRevision: UInt64
    public let policy: AICloudPolicy

    public init(secure: Bool, activation: UInt64, client: UInt64, selection: AIUtf16Span?, selectedText: String?,
                configRevision: UInt64, policy: AICloudPolicy) {
        self.secure = secure
        self.activation = activation
        self.client = client
        self.selection = selection
        self.selectedText = selectedText
        self.configRevision = configRevision
        self.policy = policy
    }

    /// 返回替换了给定字段的新快照（不可变更新）。
    public func with(secure: Bool? = nil, activation: UInt64? = nil, client: UInt64? = nil,
                     selection: AIUtf16Span? = nil, selectedText: String? = nil,
                     configRevision: UInt64? = nil, policy: AICloudPolicy? = nil) -> TrackCGateState {
        TrackCGateState(secure: secure ?? self.secure, activation: activation ?? self.activation,
                        client: client ?? self.client, selection: selection ?? self.selection,
                        selectedText: selectedText ?? self.selectedText,
                        configRevision: configRevision ?? self.configRevision, policy: policy ?? self.policy)
    }
}

/// 输入控制器侧的 C 宿主面：闸门事实、剪贴板复制（只在用户点击后）、结果预览。
@MainActor
public protocol TrackCHosting: AnyObject {
    func currentGate() -> TrackCGateState
    func copy(_ text: String) -> Bool
    func showRewriteResult(_ result: RewriteResult)
    /// 已确认发送的请求最终失败（网络、HTTP、超时）：只提示一次，不含 key 或原文。
    func showRewriteFailure()
}

/// C 发送端口：`start` 必须在同一同步段内先求值 `gate()` 再启动发送（URLSession 即 resume），
/// 返回是否已启动；`cancel` 撤销在途请求。结果另经 ``TrackCCoordinator/deliver(_:)`` 进入 Rust。
public struct TrackCSendPort {
    public let start: @MainActor (OwnedRewriteRequest, @escaping @MainActor () -> Bool) -> Bool
    public let cancel: @MainActor (AIRequestStamp) -> Void

    public init(start: @escaping @MainActor (OwnedRewriteRequest, @escaping @MainActor () -> Bool) -> Bool,
                cancel: @escaping @MainActor (AIRequestStamp) -> Void) {
        self.start = start
        self.cancel = cancel
    }
}

public enum TrackCError: Error, Equatable, Sendable {
    /// 策略禁用、安全输入或不支持的应用方式。
    case disabled
    /// 选区/原文/激活/配置已变化，或最后闸门关闭。
    case gateClosed
    /// Rust Scheduler 未产生对应 effect（stale、nonce 已消费、校验失败）。
    case rejected
    /// 不是当前展示中的预览/结果。
    case stale
}

/// Track C 协调器（契约 §4.2、§11.2）：Rust Scheduler 拥有 C 状态与全部 nonce，本类型只做
/// MainActor 闸门与平台动作，不建立第二套 C 状态机或调度。
///
/// 预览分配 transaction/confirm_nonce；确认在 send 授权时消费 confirm_nonce；成功结果另生成
/// apply_nonce，Apply/Copy 再独立消费。无自产 proof 的目标恒为 copy-only；复制不是文档上屏。
@MainActor
public final class TrackCCoordinator {
    private let bridge: any AIHostBridgeProtocol
    private let trackB: TrackBCoordinator
    private let handleEpoch: UInt64
    private let sender: TrackCSendPort
    private let clock: TrackBCoordinator.Clock
    public weak var host: (any TrackCHosting)?

    private var previewGate: (preview: RewritePreview, gate: TrackCGateState)?
    /// Rust/codec 拒收计数（诊断；不记录文本）。
    public private(set) var rejectedEvents = 0
    private var shown: RewriteResult?
    /// 已启动发送、尚未返回的请求；只对它的失败提示用户。
    private var sending: AIRequestStamp?

    public init(bridge: any AIHostBridgeProtocol, trackB: TrackBCoordinator, handleEpoch: UInt64,
                sender: TrackCSendPort, clock: @escaping TrackBCoordinator.Clock) {
        self.bridge = bridge
        self.trackB = trackB
        self.handleEpoch = handleEpoch
        self.sender = sender
        self.clock = clock
        trackB.rewriteCancelled = { [weak self] stamp, reason in
            guard let self else { return }
            self.sender.cancel(stamp)
            guard reason == .deadline, self.sending == stamp else { return }
            self.sending = nil
            self.host?.showRewriteFailure()
        }
    }

    /// 本地预览：只校验并由 Rust 分配 transaction/confirm_nonce，不授权发送。
    public func prepareRewritePreview(_ target: AICPreviewTarget, stamp: AIRequestStamp, now_ms: UInt64) throws
        -> RewritePreview {
        guard let host else { throw TrackCError.disabled }
        let gate = host.currentGate()
        guard gate.policy != .disabled, !gate.secure else { throw TrackCError.disabled }
        guard gate.selection == target.selected_range, gate.selectedText == target.original,
              gate.configRevision == target.config_revision else { throw TrackCError.gateClosed }
        let batch = try bridge.process(.rewritePreview(identity: stamp.identity, target: target), now_ms: now_ms)
        trackB.route(batch, now_ms: now_ms)
        for effect in batch.effects {
            if case let .rewritePreview(id, _, _, payload) = effect {
                let preview = RewritePreview(stamp: self.stamp(id), target: payload)
                previewGate = (preview, gate)
                shown = nil
                return preview
            }
        }
        throw TrackCError.rejected
    }

    /// 用户取消隐私确认：丢弃 Swift 侧持有的预览闸门（含原文快照），之后不可再确认。
    public func discardPreview() {
        previewGate = nil
    }

    /// 用户确认：同步授权/启动段（非 async）。先核验闸门，再由 Rust 消费 confirm_nonce 产生唯一
    /// RewriteRequest，最后由发送端在 resume 前同段再验闸门；闸门关闭则取消 Rust 请求。
    public func confirmAndSend(_ preview: RewritePreview, now_ms: UInt64) throws {
        guard let held = previewGate, held.preview == preview else { throw TrackCError.stale }
        previewGate = nil
        let gate = held.gate
        guard isOpen(gate) else { throw TrackCError.gateClosed }
        let target = preview.target
        let batch = try bridge.process(.rewriteConfirm(identity: preview.stamp.identity,
            transaction_id: preview.stamp.identity.transaction_id, confirm_nonce: target.confirm_nonce,
            confirmed_redacted: target.redacted, config_revision: target.config_revision), now_ms: now_ms)
        trackB.route(batch, now_ms: now_ms)
        guard let request = Self.rewriteRequest(batch, epoch: handleEpoch) else { throw TrackCError.rejected }
        let started = sender.start(request) { [weak self] in self?.isOpen(gate) ?? false }
        if started { sending = request.stamp }
        guard started else {
            // 同一同步段沿用本次 now_ms：Rust 拒绝倒退时间，另采样会让取消被静默丢弃。
            cancel(request, now_ms: now_ms)
            throw TrackCError.gateClosed
        }
    }

    /// 物理返回：宿主物理回调时刻采样 now_ms；只有 Rust 校验通过的结果才展示。
    public func deliver(_ result: AIProviderResult) {
        guard result.stamp.handle_epoch == handleEpoch else { return }
        let wasSending = sending == result.stamp
        if wasSending { sending = nil }
        if wasSending, result.status != .success { host?.showRewriteFailure() }
        let batch: OwnedAIBatch
        // 同一 now 既交给 bridge.deliver 也交给共享 route（Direct deadline 起算点不另采样）。
        let now = clock()
        do {
            batch = try bridge.deliver(result, now_ms: now)
        } catch {
            rejectedEvents &+= 1
            if wasSending, result.status == .success { host?.showRewriteFailure() }
            return
        }
        trackB.route(batch, now_ms: now)
        var accepted = false
        for effect in batch.effects {
            if case let .rewriteResult(id, _, _, preview) = effect {
                accepted = true
                let shown = RewriteResult(stamp: stamp(id), preview: preview)
                self.shown = shown
                host?.showRewriteResult(shown)
            }
        }
        if wasSending, result.status == .success, !accepted { host?.showRewriteFailure() }
    }

    /// 用户显式 Apply/Copy：Rust 消费 apply_nonce 并返回许可；一次性，不重试。
    public func requestPermit(_ result: RewriteResult, intent: AIOrderIntent, now_ms: UInt64) throws -> ApplyPermit {
        guard let shown, shown == result else { throw TrackCError.stale }
        self.shown = nil
        let id = result.stamp.identity
        let batch = try bridge.process(.rewriteApply(identity: id, transaction_id: id.transaction_id,
            apply_nonce: result.preview.apply_nonce, result_revision: result.preview.result_revision,
            intent: intent), now_ms: now_ms)
        trackB.route(batch, now_ms: now_ms)
        for effect in batch.effects {
            if case let .applyRewrite(permitId, _, _, payload) = effect {
                return ApplyPermit(stamp: stamp(permitId), payload: payload)
            }
        }
        throw TrackCError.rejected
    }

    /// 执行许可：copy-only 写剪贴板（不是文档上屏，不发 L1Commit）；OwnedApply 在 G4 实测前禁用。
    public func apply(_ result: RewriteResult, permit: ApplyPermit, now_ms: UInt64) throws -> ApplyResult {
        guard permit.stamp.identity.transaction_id == result.stamp.identity.transaction_id,
              permit.payload.apply_nonce == result.preview.apply_nonce else { throw TrackCError.stale }
        switch permit.payload.apply_mode {
        case .copyOnly:
            let copied = host?.copy(permit.payload.result) ?? false
            return ApplyResult(stamp: permit.stamp, outcome: copied ? .success : .failure, proof: nil)
        case .ownedApply:
            throw TrackCError.disabled
        }
    }

    private func isOpen(_ gate: TrackCGateState) -> Bool {
        guard let current = host?.currentGate() else { return false }
        return current == gate && !current.secure && current.policy != .disabled
            && current.configRevision == trackB.configRevision
    }

    private func cancel(_ request: OwnedRewriteRequest, now_ms: UInt64) {
        let id = request.stamp.identity
        do {
            trackB.route(try bridge.process(.cancel(identity: id, request_id: id.request_id, cancel_kind: .user),
                                            now_ms: now_ms), now_ms: now_ms)
        } catch {
            rejectedEvents &+= 1
        }
    }

    private func stamp(_ id: AIIdentity) -> AIRequestStamp {
        AIRequestStamp(handle_epoch: handleEpoch, identity: id)
    }

    private static func rewriteRequest(_ batch: OwnedAIBatch, epoch: UInt64) -> OwnedRewriteRequest? {
        for effect in batch.effects {
            if case let .rewriteRequest(id, _, _, send) = effect {
                return OwnedRewriteRequest(stamp: AIRequestStamp(handle_epoch: epoch, identity: id), payload: send)
            }
        }
        return nil
    }
}
