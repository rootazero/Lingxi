import Foundation
import HostSupport
import RustHostBridge

// Track B/C 跨任务共享契约（契约 §11.2）：§5.4 每条 wire record 的 AI 前缀 owned 镜像、
// §5.5/§5.6 枚举、身份/戳/批次/Provider 结果，以及桥接与本地 Provider 协议。全部为不可变
// Sendable 值；字段名保留 wire 的 snake_case。Task 6/7 不重定义这些类型。

// 契约 §5.5 / §5.6 枚举：数值固定，未列出的数值解码即拒绝（不回退为默认值）。

public enum AINavKind: UInt32, Sendable { case keyboard = 1, mouse = 2, accessibility = 3 }
public enum AIKeyMutationKind: UInt32, Sendable { case phoneticMutation = 1, separatorMutation = 2, otherMutation = 3 }
public enum AITimerKind: UInt32, Sendable { case debounce = 1, rankDeadline = 2, contDeadline = 3, cDeadline = 4 }
public enum AICancelKind: UInt32, Sendable {
    case generation = 1, user = 2, deadline = 3, deactivate = 4, secure = 5, config = 6
}
public enum AIReason: UInt32, Sendable {
    case stale = 1, dismiss = 2, reset = 3, deactivate = 4, secure = 5, config = 6, invalidProof = 7
    case providerFailure = 8, capacity = 9, busy = 10, unavailable = 11, publicationFailed = 12
}
public enum AICandidateKind: UInt32, Sendable { case sentence = 1, word = 2, char = 3, raw = 4, completion = 5 }
public enum AICommitKind: UInt32, Sendable { case ownCommit = 1, continuationPublication = 2, cPublication = 3 }
public enum AICommitOutcome: UInt32, Sendable { case success = 0, failure = 1, unknown = 2 }
public enum AIOrderIntent: UInt32, Sendable { case apply = 1, copy = 2 }
public enum AIRewriteApplyMode: UInt32, Sendable { case ownedApply = 1, copyOnly = 2 }
public enum AIPublicationMode: UInt32, Sendable { case continuation = 1, rewrite = 2 }
/// 2026-10-13 修订：`cloud` = 用户授权的正式云端（DeepSeek）；缺省仍 `disabled`。
public enum AICloudPolicy: UInt32, Sendable { case disabled = 0, mockOnly = 1, cloud = 2 }
public enum AIProofSource: UInt32, Sendable { case ownCommit = 1 }
public enum AIProviderStatus: UInt32, Sendable { case success = 0, failure = 1, cancelled = 2 }
public enum AIRequestKind: UInt32, Sendable { case rank = 1, continuation = 2, rewrite = 3 }
/// 契约 §5.7：Result.error_code 与本地 diagnostic 共用。
public enum AIErrorCode: UInt64, Sendable {
    case none = 0, providerFailure = 1, localBusy = 2, localUnavailable = 3, transport = 4
    case gateRejected = 5, cancelled = 6, timeout = 7
}

/// 契约 §5.4 `Utf16Span` 的 owned 镜像。
public struct AIUtf16Span: Equatable, Sendable {
    public let location: UInt64
    public let length: UInt64

    public init(location: UInt64, length: UInt64) {
        self.location = location
        self.length = length
    }
}

/// 契约 §5.4 `ContextSegment` 的 owned 镜像。
public struct AIContextSegment: Equatable, Sendable {
    public let segment_id: UInt64
    public let text: String

    public init(segment_id: UInt64, text: String) {
        self.segment_id = segment_id
        self.text = text
    }
}

/// 契约 §5.4 `ContextRecord` 的 owned 镜像。
public struct AIContextRecord: Equatable, Sendable {
    public let segments: [AIContextSegment]

    public init(segments: [AIContextSegment]) {
        self.segments = segments
    }
}

/// 契约 §5.4 `Candidate` 的 owned 镜像。
public struct AICandidate: Equatable, Sendable {
    public let stable_id: UInt64
    public let base_index: UInt32
    public let key_span: UInt32
    public let kind: AICandidateKind
    public let text: String

    public init(stable_id: UInt64, base_index: UInt32, key_span: UInt32, kind: AICandidateKind, text: String) {
        self.stable_id = stable_id
        self.base_index = base_index
        self.key_span = key_span
        self.kind = kind
        self.text = text
    }
}

/// 契约 §5.4 `FullSnapshot` 的 owned 镜像。
public struct AIFullSnapshot: Equatable, Sendable {
    public let phonetic: String
    public let candidates: [AICandidate]
    public let anchor: AIFullSpanAnchor?

    public init(phonetic: String, candidates: [AICandidate], anchor: AIFullSpanAnchor?) {
        self.phonetic = phonetic
        self.candidates = candidates
        self.anchor = anchor
    }
}

/// 契约 §5.4 `CandidateOrder` 的 owned 镜像。
public struct AICandidateOrder: Equatable, Sendable {
    public let ids: [UInt64]
    public let anchor: AIFullSpanAnchor?

    public init(ids: [UInt64], anchor: AIFullSpanAnchor?) {
        self.ids = ids
        self.anchor = anchor
    }
}

/// 契约 §5.4 `CommitProof` 的 owned 镜像。
public struct AICommitProof: Equatable, Sendable {
    public let segment_id: UInt64
    public let source: AIProofSource
    public let range: AIUtf16Span
    public let original: String
    public let expected_replacement_range: AIUtf16Span

    public init(segment_id: UInt64, source: AIProofSource, range: AIUtf16Span, original: String, expected_replacement_range: AIUtf16Span) {
        self.segment_id = segment_id
        self.source = source
        self.range = range
        self.original = original
        self.expected_replacement_range = expected_replacement_range
    }
}

/// 契约 §5.4 `CPreviewTarget` 的 owned 镜像。
public struct AICPreviewTarget: Equatable, Sendable {
    public let original: String
    public let redacted: String
    public let selected_range: AIUtf16Span
    public let proof: AICommitProof?
    public let config_revision: UInt64
    public let confirm_nonce: UInt64

    public init(original: String, redacted: String, selected_range: AIUtf16Span, proof: AICommitProof?, config_revision: UInt64, confirm_nonce: UInt64) {
        self.original = original
        self.redacted = redacted
        self.selected_range = selected_range
        self.proof = proof
        self.config_revision = config_revision
        self.confirm_nonce = confirm_nonce
    }
}

/// 契约 §5.4 `InstallReceipt` 的 owned 镜像。
public struct AIInstallReceipt: Equatable, Sendable {
    public let prepared_request_id: UInt64
    public let publication_revision: UInt64
    public let frame_generation: UInt64

    public init(prepared_request_id: UInt64, publication_revision: UInt64, frame_generation: UInt64) {
        self.prepared_request_id = prepared_request_id
        self.publication_revision = publication_revision
        self.frame_generation = frame_generation
    }
}

/// 契约 §5.4 `RankProviderRequest` 的 owned 镜像。
public struct AIRankProviderRequest: Equatable, Sendable {
    public let snapshot: AIFullSnapshot
    public let context: AIContextRecord

    public init(snapshot: AIFullSnapshot, context: AIContextRecord) {
        self.snapshot = snapshot
        self.context = context
    }
}

/// 契约 §5.4 `ContinuationProviderRequest` 的 owned 镜像。
public struct AIContinuationProviderRequest: Equatable, Sendable {
    public let anchor: AIFullSpanAnchor
    public let context: AIContextRecord

    public init(anchor: AIFullSpanAnchor, context: AIContextRecord) {
        self.anchor = anchor
        self.context = context
    }
}

/// 契约 §5.4 `RewriteSend` 的 owned 镜像。
public struct AIRewriteSend: Equatable, Sendable {
    public let system: String
    public let redacted: String
    public let config_revision: UInt64

    public init(system: String, redacted: String, config_revision: UInt64) {
        self.system = system
        self.redacted = redacted
        self.config_revision = config_revision
    }
}

/// 契约 §5.4 `ContinuationRecord` 的 owned 镜像。
public struct AIContinuationRecord: Equatable, Sendable {
    public let anchor: AIFullSpanAnchor
    public let suffix: String
    public let continuation_nonce: UInt64

    public init(anchor: AIFullSpanAnchor, suffix: String, continuation_nonce: UInt64) {
        self.anchor = anchor
        self.suffix = suffix
        self.continuation_nonce = continuation_nonce
    }
}

/// 契约 §5.4 `RewritePreviewResult` 的 owned 镜像。
public struct AIRewritePreviewResult: Equatable, Sendable {
    public let result: String
    public let result_revision: UInt64
    public let apply_nonce: UInt64
    public let apply_mode: AIRewriteApplyMode

    public init(result: String, result_revision: UInt64, apply_nonce: UInt64, apply_mode: AIRewriteApplyMode) {
        self.result = result
        self.result_revision = result_revision
        self.apply_nonce = apply_nonce
        self.apply_mode = apply_mode
    }
}

/// 契约 §5.4 `ApplyPermit` 的 owned 镜像。
public struct AIApplyPermit: Equatable, Sendable {
    public let result: String
    public let selected_range: AIUtf16Span
    public let proof: AICommitProof?
    public let result_revision: UInt64
    public let apply_nonce: UInt64
    public let apply_mode: AIRewriteApplyMode

    public init(result: String, selected_range: AIUtf16Span, proof: AICommitProof?, result_revision: UInt64, apply_nonce: UInt64, apply_mode: AIRewriteApplyMode) {
        self.result = result
        self.selected_range = selected_range
        self.proof = proof
        self.result_revision = result_revision
        self.apply_nonce = apply_nonce
        self.apply_mode = apply_mode
    }
}

/// 契约 §5.4 `ContinuationApply` 的 owned 镜像。
public struct AIContinuationApply: Equatable, Sendable {
    public let anchor: AIFullSpanAnchor
    public let suffix: String
    public let continuation_nonce: UInt64

    public init(anchor: AIFullSpanAnchor, suffix: String, continuation_nonce: UInt64) {
        self.anchor = anchor
        self.suffix = suffix
        self.continuation_nonce = continuation_nonce
    }
}

/// 契约 §5.4 `CancelRecord` 的 owned 镜像。
public struct AICancelRecord: Equatable, Sendable {
    public let reason: AICancelKind

    public init(reason: AICancelKind) {
        self.reason = reason
    }
}

/// 契约 §5.4 `BusyRecord` 的 owned 镜像。
public struct AIBusyRecord: Equatable, Sendable {
    public let reason: AIReason

    public init(reason: AIReason) {
        self.reason = reason
    }
}

/// 契约 §5.4 `UnavailableRecord` 的 owned 镜像。
public struct AIUnavailableRecord: Equatable, Sendable {
    public let reason: AIReason

    public init(reason: AIReason) {
        self.reason = reason
    }
}

/// 契约 §5.4 `StaleRecord` 的 owned 镜像。
public struct AIStaleRecord: Equatable, Sendable {
    public let reason: AIReason

    public init(reason: AIReason) {
        self.reason = reason
    }
}

/// 契约 §5.4 `FullSpanAnchor` 的 owned 镜像；expected_preedit 与 expected_commit 各 UTF-8 ≤ 4096 bytes。
public struct AIFullSpanAnchor: Equatable, Sendable {
    public let candidate: AICandidate
    public let phonetic_len: UInt32
    public let marked_range: AIUtf16Span
    public let expected_preedit: String
    public let expected_commit: String

    public init(candidate: AICandidate, phonetic_len: UInt32, marked_range: AIUtf16Span,
                expected_preedit: String, expected_commit: String) {
        self.candidate = candidate
        self.phonetic_len = phonetic_len
        self.marked_range = marked_range
        self.expected_preedit = expected_preedit
        self.expected_commit = expected_commit
    }
}

/// 契约 §5.4 `EmptyPayload`：无 stored property（外层仍有 schema=1）。
public struct AIEmptyPayload: Equatable, Sendable {
    public init() {}
}

// MARK: - 身份、戳与批次（契约 §11.2）

/// 15 个 UInt64 身份字段（与 native `LxAiIdentity`、`AITransportIdentity` 同名同序）。
public struct AIIdentity: Equatable, Hashable, Sendable {
    public let session_id: UInt64
    public let generation: UInt64
    public let request_id: UInt64
    public let cohort_id: UInt64
    public let client_token: UInt64
    public let activation_token: UInt64
    public let input_epoch: UInt64
    public let composition_revision: UInt64
    public let context_revision: UInt64
    public let candidate_revision: UInt64
    public let publication_revision: UInt64
    public let anchor_revision: UInt64
    public let frame_generation: UInt64
    public let transaction_id: UInt64
    public let apply_nonce: UInt64

    public init(session_id: UInt64, generation: UInt64, request_id: UInt64, cohort_id: UInt64,
                client_token: UInt64, activation_token: UInt64, input_epoch: UInt64,
                composition_revision: UInt64, context_revision: UInt64, candidate_revision: UInt64,
                publication_revision: UInt64, anchor_revision: UInt64, frame_generation: UInt64,
                transaction_id: UInt64, apply_nonce: UInt64) {
        self.session_id = session_id
        self.generation = generation
        self.request_id = request_id
        self.cohort_id = cohort_id
        self.client_token = client_token
        self.activation_token = activation_token
        self.input_epoch = input_epoch
        self.composition_revision = composition_revision
        self.context_revision = context_revision
        self.candidate_revision = candidate_revision
        self.publication_revision = publication_revision
        self.anchor_revision = anchor_revision
        self.frame_generation = frame_generation
        self.transaction_id = transaction_id
        self.apply_nonce = apply_nonce
    }
}

/// 请求戳：宿主 handle 代际 + retained identity（Provider 结果必须原样回显）。
public struct AIRequestStamp: Equatable, Hashable, Sendable {
    public let handle_epoch: UInt64
    public let identity: AIIdentity

    public init(handle_epoch: UInt64, identity: AIIdentity) {
        self.handle_epoch = handle_epoch
        self.identity = identity
    }
}

/// `RankWake` 的 payload（`timer_token:u64`）。
public struct AIRankWakePayload: Equatable, Sendable {
    public let timer_token: UInt64

    public init(timer_token: UInt64) {
        self.timer_token = timer_token
    }
}

/// 契约 §7 的 15 种 effect；`ApplyDecision`（wire tag 14）按 PublicationMode 拆为两个 case。
/// arg0/arg1 保留 native 原值（UInt32/UInt64），payload 为该行唯一 typed 记录。
public enum OwnedAIEffect: Equatable, Sendable {
    case rankWake(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIRankWakePayload)
    case rankRequest(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIRankProviderRequest)
    case rankPrepared(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AICandidateOrder)
    case rankInstalled(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIInstallReceipt)
    case continuationRequest(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIContinuationProviderRequest)
    case continuationReady(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIContinuationRecord)
    case hideContinuation(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIEmptyPayload)
    case cancelRequest(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AICancelRecord)
    case localBusy(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIBusyRecord)
    case localUnavailable(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIUnavailableRecord)
    case staleDropped(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIStaleRecord)
    case rewritePreview(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AICPreviewTarget)
    case rewriteResult(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIRewritePreviewResult)
    case applyContinuation(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIContinuationApply)
    case applyRewrite(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIApplyPermit)
    case rewriteRequest(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIRewriteSend)
    // Task 35：V2 Cloud L2 effects 16..20。
    // - 16 RankRequestV2：frozen snapshot+context+requestConfig+?witness（V2 envelope
    //   内嵌 V1 inline sub-records，不重新从当前状态构造）。
    // - 17 RankPreparedV2：order + proposals_v2（≤2）。
    // - 18 RankInstalledV2：receipt + 完整 DisplayOrderV2（含 DisplayTarget）。
    // - 19 ContinuationRequestV2：anchor+context+requestConfig。
    // - 20 DisplayPreviewReadyV2：不含 token / target 的 preview 响应。
    case rankRequestV2(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIRankProviderRequest,
                       requestConfig: L2RequestConfigV2, witness: KeyboardWitness?)
    case rankPreparedV2(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: RankPreparedV2)
    case rankInstalledV2(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: RankInstalledV2)
    case continuationRequestV2(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIContinuationProviderRequest,
                               requestConfig: L2RequestConfigV2)
    case displayPreviewReadyV2(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: DisplayPreviewReadyV2)

    // Task 5：L2 provider envelope（Rust `core/crates/ai/src/l2_contract.rs`）。
    // effect.kind == 27（`AIL2WireTag.effectRequest`），schema=4。
    // 严格独立于 V1 (schema=1) 与 V2 (schema=2) envelope；wire reader
    // 见 `AIL2WireCodec`。`arg0/arg1` 原样保留 native 值：
    // arg0 = `u32(request_id)`、arg1 = `u64(generation)`。
    case l2Request(identity: AIIdentity, arg0: UInt32, arg1: UInt64, payload: AIL2Request)
    case l2Overlay(identity: AIIdentity, payload: AIL2ValidatedOverlay)
    case l2Wake(identity: AIIdentity, generation: UInt64, deadline: UInt64)
    case l3Auto(identity: AIIdentity, effect: AIL3AutoEffect)
}

/// 一次桥接调用返回的 owned batch。
public struct OwnedAIBatch: Equatable, Sendable {
    public let identity: AIIdentity
    public let effects: [OwnedAIEffect]

    public init(identity: AIIdentity, effects: [OwnedAIEffect]) {
        self.identity = identity
        self.effects = effects
    }
}

/// 契约 §6 的 20 个事件；flags 恒为 0，`now_ms` 由桥接方法单独传入。
public enum AIEvent: Equatable, Sendable {
    case keyInput(identity: AIIdentity, key: AIKeyMutationKind, metadata_generation: UInt64)
    case delete(identity: AIIdentity, count: UInt32)
    case l1Commit(identity: AIIdentity, kind: AICommitKind, outcome: AICommitOutcome, segment_id: UInt64,
                  proof: AICommitProof?)
    case userNavigate(identity: AIIdentity, display_index: UInt32, stable_id: UInt64?, navigation_kind: AINavKind)
    case candidateChanged(identity: AIIdentity, candidate_revision: UInt64, total_count: UInt32,
                          snapshot: AIFullSnapshot?, anchor: AIFullSpanAnchor?)
    case contextChanged(identity: AIIdentity, context_revision: UInt64, context: AIContextRecord)
    case timer(identity: AIIdentity, timer_kind: AITimerKind, deadline_ms: UInt64, timer_token: UInt64)
    case orderInstall(identity: AIIdentity, order: AICandidateOrder, prepared_request_id: UInt64,
                      prepared_publication_revision: UInt64)
    case activate(identity: AIIdentity, activation_token: UInt64, client_token: UInt64, session_id: UInt64)
    case deactivate(identity: AIIdentity, activation_token: UInt64, reason: AIReason)
    case secureChanged(identity: AIIdentity, secure: Bool)
    case configChanged(identity: AIIdentity, config_revision: UInt64, provider_capability_revision: UInt64,
                       local_enabled: Bool, continuation_enabled: Bool, cloud_policy: AICloudPolicy)
    case cancel(identity: AIIdentity, request_id: UInt64, cancel_kind: AICancelKind)
    case rewritePreview(identity: AIIdentity, target: AICPreviewTarget)
    case rewriteConfirm(identity: AIIdentity, transaction_id: UInt64, confirm_nonce: UInt64,
                        confirmed_redacted: String, config_revision: UInt64)
    case rewriteApply(identity: AIIdentity, transaction_id: UInt64, apply_nonce: UInt64, result_revision: UInt64,
                      intent: AIOrderIntent)
    case continuationAccept(identity: AIIdentity, continuation_nonce: UInt64, anchor: AIFullSpanAnchor,
                            suffix: String)
    case continuationDismiss(identity: AIIdentity, continuation_nonce: UInt64)
    case reset(identity: AIIdentity, reason: AIReason)
    case orderPublished(identity: AIIdentity, prepared_request_id: UInt64, publication_revision: UInt64,
                        frame_generation: UInt64, geometry_revision: UInt64)
    /// Task 6：V2 L2 配置（云 L2 上行授权、尾槽数等）。V2 envelope 走 `CloudL2EffectEncoder`，
    /// 顶层 tag=21 (ConfigChangedV2)；身份字段在 `AITransportEvent.identity`。
    case configChangedV2(identity: AIIdentity, config: L2ConfigV2)
    // Task 35：V2 Cloud L2 events 22/25/26。
    // - 22 CandidateChangedV2：change（V1 inline 记录） + ?witness。
    // - 25 DisplayPreviewV2：include_corrections + 完整 OrderInstallV2（host 不裁剪）。
    // - 26 DisplayFinalizeV2：preview_revision + prepared_* + geometry + P（44 bytes）。
    case candidateChangedV2(identity: AIIdentity, change: CandidateChangedV2)
    case displayPreviewV2(identity: AIIdentity, preview: DisplayPreviewV2)
    case displayFinalizeV2(identity: AIIdentity, finalize: DisplayFinalizeV2)
}

// MARK: - 请求、结果与 Track C 共用值（契约 §11.2）

public struct OwnedRankRequest: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let payload: AIRankProviderRequest
    public init(stamp: AIRequestStamp, payload: AIRankProviderRequest) {
        self.stamp = stamp
        self.payload = payload
    }
}

public struct OwnedContinuationRequest: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let payload: AIContinuationProviderRequest
    public init(stamp: AIRequestStamp, payload: AIContinuationProviderRequest) {
        self.stamp = stamp
        self.payload = payload
    }
}

public struct OwnedRewriteRequest: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let payload: AIRewriteSend
    public init(stamp: AIRequestStamp, payload: AIRewriteSend) {
        self.stamp = stamp
        self.payload = payload
    }
}

public struct OwnedPreparedOrder: Equatable, Sendable {
    public let prepared_stamp: AIRequestStamp
    public let order: AICandidateOrder
    public init(prepared_stamp: AIRequestStamp, order: AICandidateOrder) {
        self.prepared_stamp = prepared_stamp
        self.order = order
    }
}

public struct InstallResult: Sendable {
    public let receipt: AIInstallReceipt
    public let frame: FrameSnapshot
    public let batch: OwnedAIBatch
    public init(receipt: AIInstallReceipt, frame: FrameSnapshot, batch: OwnedAIBatch) {
        self.receipt = receipt
        self.frame = frame
        self.batch = batch
    }
}

public struct ContinuationAcceptResult: Sendable {
    public let stamp: AIRequestStamp
    public let publication: AIContinuationApply
    public let frame: FrameSnapshot
    public let batch: OwnedAIBatch
    public init(stamp: AIRequestStamp, publication: AIContinuationApply, frame: FrameSnapshot, batch: OwnedAIBatch) {
        self.stamp = stamp
        self.publication = publication
        self.frame = frame
        self.batch = batch
    }
}

/// Provider 输出：只有 §5.6 成功对应的 case 才可携带内容；失败/取消必须 `.none`。
public enum AIProviderOutput: Equatable, Sendable {
    case rank([UInt64])
    case continuation(String)
    case rewrite(String)
    case none
    /// Task 5：V2 Cloud L2 rank + ≤2 纠错提案（契约 §5.4 RankWithCorrections）。
    case rankWithCorrections(RankWithCorrections)
}

public struct AIProviderResult: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let status: AIProviderStatus
    public let kind: AIRequestKind
    public let error_code: UInt64
    public let output: AIProviderOutput
    public init(stamp: AIRequestStamp, status: AIProviderStatus, kind: AIRequestKind, error_code: UInt64,
                output: AIProviderOutput) {
        self.stamp = stamp
        self.status = status
        self.kind = kind
        self.error_code = error_code
        self.output = output
    }
}

public struct RewritePreview: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let target: AICPreviewTarget
    public init(stamp: AIRequestStamp, target: AICPreviewTarget) {
        self.stamp = stamp
        self.target = target
    }
}

public struct RewriteResult: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let preview: AIRewritePreviewResult
    public init(stamp: AIRequestStamp, preview: AIRewritePreviewResult) {
        self.stamp = stamp
        self.preview = preview
    }
}

public struct ApplyPermit: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let payload: AIApplyPermit
    public init(stamp: AIRequestStamp, payload: AIApplyPermit) {
        self.stamp = stamp
        self.payload = payload
    }
}

public struct ApplyResult: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let outcome: AICommitOutcome
    public let proof: AICommitProof?
    public init(stamp: AIRequestStamp, outcome: AICommitOutcome, proof: AICommitProof?) {
        self.stamp = stamp
        self.outcome = outcome
        self.proof = proof
    }
}

// MARK: - 协议（契约 §11.2，签名逐字）

@MainActor
public protocol AIHostBridgeProtocol: AnyObject {
    func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64,
                                geometryRevision: UInt64, stableID: UInt64,
                                selectionIntent: SelectionIntent) throws -> FrameSnapshot
    func process(_ event: AIEvent, now_ms: UInt64) throws -> OwnedAIBatch
    func deliver(_ result: AIProviderResult, now_ms: UInt64) throws -> OwnedAIBatch
    func manualL2(_ identity: AIIdentity, now_ms: UInt64) throws -> (action: UInt32, batch: OwnedAIBatch)
    func deliverL2(_ result: AIL2ResultDelivery, now_ms: UInt64) throws -> OwnedAIBatch
    func l2Timer(owner: AIRequestStamp, generation: UInt64, deadline: UInt64, now_ms: UInt64) throws -> OwnedAIBatch
    func snapshot() throws -> OwnedAIBatch
    func install(_ prepared: OwnedPreparedOrder) throws -> InstallResult
    func acceptContinuation(_ ready: AIContinuationRecord, stamp: AIRequestStamp) throws -> ContinuationAcceptResult

    // Task 35：V2 Display Preview / Finalize 边界（与 Rust `run_event` 中
    // event25/26 + effect18/20 一一对应）。旧 fake backend 未实现时，
    // 协议扩展的默认实现抛 `AIHostBridgeError.previewUnsupported`，由
    // `LegacyFake` 风格的 fake 直接走该路径，无需自带 fail-closed。
    //
    // `previewDisplay`：单次 backend transaction 内发 event25 → 解码 effect20 →
    // 校验 epoch / identity / prepared 字段。预览响应**绝不**导出可选择 correction
    // token / 占位 target / 选择授权。
    func previewDisplay(_ prepared: OwnedPreparedOrderV2,
                        firstPageCount: UInt32,
                        geometryRevision: UInt64,
                        includeCorrections: Bool) throws -> OwnedDisplayPreviewV2

    // `finalizeDisplay`：单次 backend transaction 内发 event26 → 解码 effect18
    // → 同事务以 `receipt.frame_generation` 调 setView(0,0,_)（**禁止**选择
    // 后再 setView），返回 OWNED installed order（不是 frame L1 文本）。
    func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2

    // Task38：同一 backend transaction 内 setView → UserNavigate → 完整 batch 校验。
    // 即使 tuple 未变也不可跳过；失败后调用方负责 reset，不发布中间帧。
    func navigateDisplay(stamp: AIRequestStamp, start: UInt32, highlight: UInt32,
                         stableID: UInt64, kind: AINavKind) throws -> OwnedDisplayNavigationV2

    // `selectDisplayCandidate`：V2 唯一 C 选择入口（kind=24 SelectionRecordV2）。
    // 旧协议未声明，这里提升为协议能力。
    @discardableResult
    func selectDisplayCandidate(stamp: AIRequestStamp,
                                displayRevision: UInt64,
                                geometryRevision: UInt64,
                                stableID: UInt64) throws -> FrameSnapshot
}

// MARK: - Task 35：fail-closed 默认实现

/// 旧 fake backend / 未实现 V2 路径的 adapter 一律走 fail-closed 抛错；
/// 既不假装成功，也不暴露任何 host side state。
public extension AIHostBridgeProtocol {
    func selectDisplayCandidate(stamp: AIRequestStamp, displayRevision: UInt64,
                                geometryRevision: UInt64, stableID: UInt64,
                                selectionIntent: SelectionIntent) throws -> FrameSnapshot {
        guard selectionIntent == .passive else { throw AIHostBridgeError.previewUnsupported }
        return try selectDisplayCandidate(stamp: stamp, displayRevision: displayRevision,
                                          geometryRevision: geometryRevision, stableID: stableID)
    }

    func l2Timer(owner: AIRequestStamp, generation: UInt64, deadline: UInt64, now_ms: UInt64) throws -> OwnedAIBatch {
        throw AIHostBridgeError.l2Unsupported
    }

    func manualL2(_ identity: AIIdentity, now_ms: UInt64) throws -> (action: UInt32, batch: OwnedAIBatch) {
        throw AIHostBridgeError.l2Unsupported
    }

    func deliverL2(_ result: AIL2ResultDelivery, now_ms: UInt64) throws -> OwnedAIBatch {
        throw AIHostBridgeError.l2Unsupported
    }

    func previewDisplay(_ prepared: OwnedPreparedOrderV2,
                        firstPageCount: UInt32,
                        geometryRevision: UInt64,
                        includeCorrections: Bool) throws -> OwnedDisplayPreviewV2 {
        _ = prepared; _ = firstPageCount; _ = geometryRevision; _ = includeCorrections
        throw AIHostBridgeError.previewUnsupported
    }

    func finalizeDisplay(_ preview: OwnedDisplayPreviewV2) throws -> DisplayInstallResultV2 {
        _ = preview
        throw AIHostBridgeError.previewUnsupported
    }

    func navigateDisplay(stamp: AIRequestStamp, start: UInt32, highlight: UInt32,
                         stableID: UInt64, kind: AINavKind) throws -> OwnedDisplayNavigationV2 {
        _ = stamp; _ = start; _ = highlight; _ = stableID; _ = kind
        throw AIHostBridgeError.previewUnsupported
    }

    @discardableResult
    func selectDisplayCandidate(stamp: AIRequestStamp,
                                displayRevision: UInt64,
                                geometryRevision: UInt64,
                                stableID: UInt64) throws -> FrameSnapshot {
        _ = stamp; _ = displayRevision; _ = geometryRevision; _ = stableID
        throw AIHostBridgeError.previewUnsupported
    }
}

public protocol LocalLanguageModelProvider: Sendable {
    func rank(_ request: OwnedRankRequest) async -> AIProviderResult
    func continueText(_ request: OwnedContinuationRequest) async -> AIProviderResult
    func cancel(_ stamp: AIRequestStamp) async
}
