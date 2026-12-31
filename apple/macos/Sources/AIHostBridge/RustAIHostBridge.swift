import Foundation
import HostSupport
import RustHostBridge

/// 错误：结果/请求的 handle 代际不属于本桥接（例如 host 已销毁重建），在进入 FFI 前拒绝。
public enum AIHostBridgeError: Error, Equatable, Sendable {
    case foreignHandleEpoch
    case l2Unsupported
    case missingEffect
    /// Task 35：V2 preview / finalize / select 路径在 backend 未实现时抛错。
    /// 旧 fake backend 与未实现 V2 路径的 adapter 走协议扩展默认实现。
    case previewUnsupported
    /// 导航计数溢出、setView 帧或完整 returned identity 未通过校验。
    case invalidDisplayNavigation
}

/// `AIHostBridgeProtocol` 的生产实现（契约 §11.2 / §11.3）。
///
/// 只做 typed ↔ transport 转换，经 `RustHostBridge.withBackendTransaction` 在既有宿主串行
/// 队列上调用同一个 backend；不直接调用 C、不新建 host、不外露 handle。install 与
/// continuation accept 在**同一个**后端事务里完成 AI 调用与随后的 Track A 取帧，期间不会
/// 插入其它宿主调用。
///
/// install / accept 的协议签名不带时间（契约 §11.2），但 Rust runtime 拒绝倒退的
/// `now_ms`；因此这两条事件由注入的宿主单调时钟在调用时刻采样（与 Track A 事件同一
/// `DispatchTime` uptime 基准），绝不传 0、也不沿用上个事件的时间。
@MainActor
public final class RustAIHostBridge: AIHostBridgeProtocol {
    public typealias Clock = @MainActor () -> UInt64

    private let host: RustHostBridge
    private let clock: Clock
    /// 本桥接所属 handle 的代际；Provider 结果必须原样回显。
    public let handleEpoch: UInt64

    public init(host: RustHostBridge, handleEpoch: UInt64,
                clock: @escaping Clock = { DispatchTime.now().uptimeNanoseconds / 1_000_000 }) {
        self.host = host
        self.handleEpoch = handleEpoch
        self.clock = clock
    }

    public func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch {
        let transport = try AIWireCodec.encode(event)
        let batch = try host.withBackendTransaction { try $0.aiProcess(transport, nowMs: now_ms) }
        return try AIWireCodec.decode(batch)
    }

    /// `now_ms` 必须是宿主在物理回调时刻采样的单调时间，而不是请求发出时的旧时间。
    public func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch {
        guard result.stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let transport = try AIWireCodec.encode(result)
        let batch = try host.withBackendTransaction { try $0.aiDeliver(transport, nowMs: now_ms) }
        return try AIWireCodec.decode(batch)
    }

    public func manualL2(_ identity: AIIdentity, now_ms: UInt64) throws -> (action: UInt32, batch: OwnedAIBatch) {
        let result = try host.withBackendTransaction { try $0.aiManualL2(identity.transport, nowMs: now_ms) }
        return (result.action, try AIWireCodec.decode(result.batch))
    }

    public func deliverL2(_ result: AIL2ResultDelivery, now_ms: UInt64) throws -> OwnedAIBatch {
        guard result.owner.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        var writer = AIL2WireResultWriter()
        if result.kind == AIL2WireTag.resultDelivery { writer.appendTopLevelPrefix(kind: result.kind) }
        let combined = Data(writer.bytes) + result.body
        guard combined.count <= AIL2WireResultLimit.ownedBytes else { throw AIL2WireResultError.oversizedPayload }
        let transport = AITransportResult(status: AIProviderStatus.success.rawValue,
            kind: result.kind, flags: 0, identity: result.owner.identity.transport,
            error_code: 0, payload: combined, proof: Data())
        let batch = try host.withBackendTransaction { try $0.aiDeliver(transport, nowMs: now_ms) }
        return try AIWireCodec.decode(batch)
    }

    public func l2Timer(owner: AIRequestStamp, generation: UInt64, deadline: UInt64, now_ms: UInt64) throws -> OwnedAIBatch {
        guard owner.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        var w = AIL2WireResultWriter()
        w.appendU32(3); w.appendU32(29); w.appendU64(generation); w.appendU64(deadline)
        let event = AITransportEvent(tag: 28, flags: 0, identity: owner.identity.transport, payload: Data(w.bytes))
        return try AIWireCodec.decode(try host.withBackendTransaction { try $0.aiProcess(event, nowMs: now_ms) })
    }

    /// 纯宿主事实 ingress 复用同一个 handle/队列，不创建 Provider owner。
    func sendProducedSpanFact(owner: AIRequestStamp, kind: UInt32, body: Data) throws -> OwnedAIBatch {
        guard owner.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let event = AITransportEvent(tag: kind, flags: 0, identity: owner.identity.transport, payload: body)
        return try AIWireCodec.decode(try host.withBackendTransaction { try $0.aiProcess(event, nowMs: clock()) })
    }

    public func snapshot() throws -> OwnedAIBatch {
        try AIWireCodec.decode(try host.withBackendTransaction { try $0.aiSnapshot() })
    }

    /// OrderInstall → 立即 owned-copy RankInstalled → 同事务以旧 set_view(0,0, receipt.frame_generation)
    /// 取同 tuple 纯展示 Frame（契约 §11.3）。
    public func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult {
        guard prepared.prepared_stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let identity = prepared.prepared_stamp.identity
        let event = try AIWireCodec.encode(.orderInstall(identity: identity, order: prepared.order,
            prepared_request_id: identity.request_id, prepared_publication_revision: identity.publication_revision))
        let now = clock()
        return try host.withBackendTransaction { backend in
            let batch = try AIWireCodec.decode(try backend.aiProcess(event, nowMs: now))
            guard let receipt = batch.effects.lazy.compactMap(Self.receipt).first else {
                throw AIHostBridgeError.missingEffect
            }
            let frame = try backend.setView(expectedGeneration: receipt.frame_generation, start: 0, highlight: 0)
            return InstallResult(receipt: receipt, frame: frame, batch: batch)
        }
    }

    /// ContinuationAccept：ffi 先消费 nonce、Engine 正常选择恰一次并核对实际 commit；只有
    /// ApplyDecision(continuation) 才算成功。随后同事务以不推进 generation 的刷新取组成结束 Frame。
    public func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws
        -> ContinuationAcceptResult {
        guard stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let base = stamp.identity
        let identity = AIIdentity(session_id: base.session_id, generation: base.generation,
            request_id: base.request_id, cohort_id: base.cohort_id, client_token: base.client_token,
            activation_token: base.activation_token, input_epoch: base.input_epoch,
            composition_revision: base.composition_revision, context_revision: base.context_revision,
            candidate_revision: base.candidate_revision, publication_revision: base.publication_revision,
            anchor_revision: base.anchor_revision, frame_generation: base.frame_generation,
            transaction_id: base.transaction_id, apply_nonce: ready.continuation_nonce)
        let event = try AIWireCodec.encode(.continuationAccept(identity: identity,
            continuation_nonce: ready.continuation_nonce, anchor: ready.anchor, suffix: ready.suffix))
        let now = clock()
        return try host.withBackendTransaction { backend in
            let batch = try AIWireCodec.decode(try backend.aiProcess(event, nowMs: now))
            guard let publication = batch.effects.lazy.compactMap(Self.continuationApply).first else {
                throw AIHostBridgeError.missingEffect
            }
            let frame = try backend.process(.moveSelection(delta: 0, nowMs: now))
            return ContinuationAcceptResult(stamp: AIRequestStamp(handle_epoch: handleEpoch, identity: identity),
                                            publication: publication, frame: frame, batch: batch)
        }
    }

    private static func receipt(_ effect: OwnedAIEffect) -> AIInstallReceipt? {
        if case let .rankInstalled(_, _, _, payload) = effect { return payload }
        return nil
    }

    private static func continuationApply(_ effect: OwnedAIEffect) -> AIContinuationApply? {
        if case let .applyContinuation(_, _, _, payload) = effect { return payload }
        return nil
    }

    // MARK: - Task 35：V2 Display Preview / Finalize

    public func previewDisplay(_ prepared: OwnedPreparedOrderV2,
                               firstPageCount: UInt32,
                               geometryRevision: UInt64,
                               includeCorrections: Bool) throws -> OwnedDisplayPreviewV2 {
        guard prepared.prepared_stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let stamp = prepared.prepared_stamp
        let install = OrderInstallV2(
            prepared_request_id: stamp.identity.request_id,
            prepared_publication_revision: stamp.identity.publication_revision,
            geometry_revision: geometryRevision,
            first_page_count: firstPageCount,
            prepared: prepared.prepared
        )
        let event = try AIWireCodec.encode(.displayPreviewV2(
            identity: stamp.identity,
            preview: DisplayPreviewV2(include_corrections: includeCorrections, install: install)
        ))
        let now = clock()
        return try host.withBackendTransaction { backend in
            let batch = try AIWireCodec.decode(try backend.aiProcess(event, nowMs: now))
            guard let effect = batch.effects.lazy.compactMap(Self.previewReady).first else {
                throw AIHostBridgeError.missingEffect
            }
            guard batch.identity == stamp.identity,
                  effect.identity == stamp.identity,
                  effect.payload.prepared_request_id == install.prepared_request_id,
                  effect.payload.prepared_publication_revision == install.prepared_publication_revision,
                  effect.payload.geometry_revision == geometryRevision,
                  effect.payload.first_page_count == firstPageCount,
                  effect.payload.include_corrections == includeCorrections,
                  effect.payload.preview_revision != 0 else {
                throw AIHostBridgeError.missingEffect
            }
            return OwnedDisplayPreviewV2(stamp: stamp, preview: effect.payload)
        }
    }

    public func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2 {
        guard preview.stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let value = preview.preview
        // 安装（finalize_v2_with_batch）正常推进 publication_revision 到 order.display_revision
        // （旧 display_revision = prepared_publication_revision + 1）；其它 14 个字段保持与
        // preview.stamp.identity 严格相等。这是与 Rust 侧 installed_id 构造
        // （`TrackBCIdentity { publication_revision: stage.order.display_revision, ..id }`）
        // 唯一允许的差异；任何其它字段失配都按 stale 拒绝。
        let expectedInstalledIdentity = AIIdentity(
            session_id: preview.stamp.identity.session_id,
            generation: preview.stamp.identity.generation,
            request_id: preview.stamp.identity.request_id,
            cohort_id: preview.stamp.identity.cohort_id,
            client_token: preview.stamp.identity.client_token,
            activation_token: preview.stamp.identity.activation_token,
            input_epoch: preview.stamp.identity.input_epoch,
            composition_revision: preview.stamp.identity.composition_revision,
            context_revision: preview.stamp.identity.context_revision,
            candidate_revision: preview.stamp.identity.candidate_revision,
            publication_revision: value.display_revision,
            anchor_revision: preview.stamp.identity.anchor_revision,
            frame_generation: preview.stamp.identity.frame_generation,
            transaction_id: preview.stamp.identity.transaction_id,
            apply_nonce: preview.stamp.identity.apply_nonce
        )
        let finalize = DisplayFinalizeV2(
            preview_revision: value.preview_revision,
            prepared_request_id: value.prepared_request_id,
            prepared_publication_revision: value.prepared_publication_revision,
            geometry_revision: value.geometry_revision,
            first_page_count: value.first_page_count
        )
        let event = try AIWireCodec.encode(.displayFinalizeV2(identity: preview.stamp.identity, finalize: finalize))
        let now = clock()
        return try host.withBackendTransaction { backend in
            let batch = try AIWireCodec.decode(try backend.aiProcess(event, nowMs: now))
            guard let effect = batch.effects.lazy.compactMap(Self.installedV2).first else {
                throw AIHostBridgeError.missingEffect
            }
            let order = effect.payload.order
            let previewEntries = value.candidates.map {
                DisplayPreviewCandidate(stable_id: $0.stable_id, source: $0.source, text: $0.text)
            }
            let installedEntries = order.candidates.map {
                DisplayPreviewCandidate(stable_id: $0.stableID, source: $0.source, text: $0.text)
            }
            guard batch.identity == expectedInstalledIdentity,
                  effect.identity == expectedInstalledIdentity,
                  effect.payload.receipt.prepared_request_id == value.prepared_request_id,
                  effect.payload.receipt.publication_revision == order.displayRevision,
                  order.displayRevision == value.display_revision,
                  order.geometryRevision == value.geometry_revision,
                  order.firstPageCount == value.first_page_count,
                  order.tailSlots == value.tail_slots,
                  previewEntries == installedEntries else {
                throw AIHostBridgeError.missingEffect
            }
            let frame = try backend.setView(expectedGeneration: effect.payload.receipt.frame_generation,
                                             start: 0, highlight: 0)
            // Rust ABI v1 的 frame.session_id 尚未贯通 AI identity；其生命周期门禁由
            // batch/effect identity 与 receipt generation 负责，不能将二者伪装成同一字段。
            guard frame.generation == effect.payload.receipt.frame_generation,
                  frame.windowStart == 0, frame.highlight == 0,
                  frame.commit == nil, frame.error == nil else {
                throw AIHostBridgeError.missingEffect
            }
            return DisplayInstallResultV2(receipt: effect.payload.receipt, order: order,
                                          frame: frame, batch: batch)
        }
    }

    /// Task38：setView 的帧先 owned-copy，再以 stable ID 完成 Rust pending 授权。
    /// 中间不发布 UI、不选择、不再次 setView；任何失败由调用方负责 reset。
    public func navigateDisplay(stamp: AIRequestStamp, start: UInt32, highlight: UInt32,
                                stableID: UInt64, kind: AINavKind) throws -> OwnedDisplayNavigationV2 {
        guard stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let navigation = try DisplayNavigationIdentityV2(stamp.identity)
        let now = clock()
        return try host.withBackendTransaction { backend in
            let frame = try backend.setView(expectedGeneration: stamp.identity.frame_generation,
                                            start: start, highlight: highlight)
            // ABI frame.sessionId 并不等于 AI session；仅核验本次 tuple、frame 与副作用。
            guard frame.windowStart == start, frame.highlight == highlight,
                  frame.generation >= stamp.identity.frame_generation,
                  frame.commit == nil, frame.error == nil else {
                throw AIHostBridgeError.invalidDisplayNavigation
            }
            let retained = navigation.identity(frameGeneration: frame.generation)
            let event = try AIWireCodec.encode(.userNavigate(
                identity: navigation.identity(frameGeneration: frame.generation, idle: true),
                display_index: highlight, stable_id: stableID, navigation_kind: kind))
            let batch = try AIWireCodec.decode(try backend.aiProcess(event, nowMs: now))
            // run_event 成功后将完整 next 写入 last_identity，batch 头不是 idle 事件身份。
            // cancellation effects 可以携带旧请求身份，不要求它们等于新展示身份。
            guard batch.identity == retained else { throw AIHostBridgeError.invalidDisplayNavigation }
            return OwnedDisplayNavigationV2(stamp: AIRequestStamp(handle_epoch: handleEpoch, identity: retained),
                                             frame: frame, batch: batch)
        }
    }

    private static func previewReady(_ effect: OwnedAIEffect) -> (identity: AIIdentity,
                                                                   payload: DisplayPreviewReadyV2)? {
        if case let .displayPreviewReadyV2(identity, _, _, payload) = effect {
            return (identity, payload)
        }
        return nil
    }

    private static func installedV2(_ effect: OwnedAIEffect) -> (identity: AIIdentity,
                                                                  payload: RankInstalledV2)? {
        if case let .rankInstalledV2(identity, _, _, payload) = effect {
            return (identity, payload)
        }
        return nil
    }



    /// 宿主选择 L1/Correction 候选（契约 §11.2 / Task 5 brief）。
    ///
    /// 路径：构造 V2 SelectionRecordV2 → `lx_host_select_candidate_v2`（kind=24, schema=2）
    /// → 立即 owned-copy 帧。失败零写入零学习。
    ///
    /// 输入身份（displayRevision/geometryRevision/stableID）必须与最近一次展示 Frame
    /// 匹配；不匹配时 Rust 侧以 `stale` 拒绝并返回 stale Frame。调用方在 stale 时应重取
    /// snapshot，不要把 stale Frame 交付给用户。
    @discardableResult
    public func selectDisplayCandidate(stamp: AIRequestStamp,
                                       displayRevision: UInt64,
                                       geometryRevision: UInt64,
                                       stableID: UInt64) throws -> FrameSnapshot {
        try selectDisplayCandidate(stamp: stamp, displayRevision: displayRevision,
                                    geometryRevision: geometryRevision, stableID: stableID, selectionIntent: .passive)
    }

    public func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64,
                                       geometryRevision: UInt64, stableID: UInt64,
                                       selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard stamp.handle_epoch == handleEpoch else { throw AIHostBridgeError.foreignHandleEpoch }
        let record = SelectionRecordV2(
            displayRevision: displayRevision,
            geometryRevision: geometryRevision,
            stableID: stableID
        )
        let payload = CloudL2EffectEncoder.encodeSelectionRecordV2(record)
        let event = AITransportEvent(
            tag: CloudL2WireTag.selectionRecordV2,
            flags: 0,
            identity: stamp.identity.transport,
            payload: payload
        )
        let now = clock()
        return try host.withBackendTransaction { try $0.aiSelectDisplayCandidate(event, nowMs: now, selectionIntent: selectionIntent) }
    }
}
