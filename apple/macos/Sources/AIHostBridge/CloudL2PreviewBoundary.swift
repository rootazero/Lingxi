import Foundation
import HostSupport
import RustHostBridge

// Task 35：V2 Cloud L2 Display Preview / Finalize 边界的 Swift owned 镜像。
//
// 这些 DTO 与 Rust `core/crates/ai/src/keyboard_records.rs` 中
// `RankPreparedV2` / `OrderInstallV2` / `DisplayPreviewV2` /
// `DisplayFinalizeV2` / `DisplayPreviewCandidateV2` / `DisplayPreviewReadyV2`
// / `CandidateChangedV2` / `RequestConfigV2` 一一对应；字段名采用 Swift 侧
// 既有 snake_case 风格（与 `OwnedPreparedOrder` 一致）。
//
// 设计原则（来自 Task 9 publication context）：
// - preview 响应**绝不**包含可选择 correction token / 占位 target / 选择
//   授权；只含本地 checked preview revision、display/geometry revision、P、
//   tail_slots，以及每项 stableID / text / source。
// - `DisplayPreviewCandidate` 单独定义（不含 `DisplayTarget`），编译期阻止
//   Swift 侧在 preview 响应里泄露 token / baseIndex。
// - `RankPreparedV2.corrections` ≤ 2（与 Rust `maxCorrections` 一致）。
// - `first_page_count` ≤ `order.ids.count + corrections.count`。
// - `DisplayPreviewReadyV2.candidates` 1..=514，每项 text >0 且 UTF-8 ≤1024，
//   source ∈ {0, 1}。
// - `RequestConfigV2` 与 `L2RequestConfigV2` 字段一一对应；Swift 端为了
//   wire 直读直接别名，避免跨模块耦合。
// - `CandidateChangedV2` 是 Swift 端 DTO；其 `.change` 字段复用既有
//   V1 inline `candidateChanged` record 的字段（candidate_revision /
//   total_count / snapshot? / anchor?），故作为 V2 envelope 内的 V1-inline
//   sub-record 编/解码。

// MARK: - DisplayPreviewCandidate（NO target；preview 专用）

/// V2 Display Preview 条目（**不含** `DisplayTarget`）。
/// 编译期防止 preview 响应泄露 correction token / baseIndex。
public struct DisplayPreviewCandidate: Equatable, Sendable {
    public let stable_id: UInt64
    public let source: DisplaySource
    public let text: String

    public init(stable_id: UInt64, source: DisplaySource, text: String) {
        self.stable_id = stable_id
        self.source = source
        self.text = text
    }
}

// MARK: - RankPreparedV2

/// V2 Rank Prepared（`order` + ≤2 纠错提案）。对应 Rust `RankPreparedV2`。
public struct RankPreparedV2: Equatable, Sendable {
    public let order: AICandidateOrder
    public let corrections: [KeyboardCorrectionProposal]

    public init(order: AICandidateOrder, corrections: [KeyboardCorrectionProposal]) {
        self.order = order
        self.corrections = corrections
    }
}

// MARK: - OrderInstallV2

/// V2 Order Install（preview 入口与 event23 共享 body；去掉 V1 8-byte prefix）。
/// 对应 Rust `OrderInstallV2`。
public struct OrderInstallV2: Equatable, Sendable {
    public let prepared_request_id: UInt64
    public let prepared_publication_revision: UInt64
    public let geometry_revision: UInt64
    public let first_page_count: UInt32
    public let prepared: RankPreparedV2

    public init(prepared_request_id: UInt64,
                prepared_publication_revision: UInt64,
                geometry_revision: UInt64,
                first_page_count: UInt32,
                prepared: RankPreparedV2) {
        self.prepared_request_id = prepared_request_id
        self.prepared_publication_revision = prepared_publication_revision
        self.geometry_revision = geometry_revision
        self.first_page_count = first_page_count
        self.prepared = prepared
    }
}

// MARK: - DisplayPreviewV2（event25 body）

/// V2 DisplayPreviewV2：preview 入口。`include_corrections=false` 时
/// `install.prepared.corrections` 仍必须等于 runtime registry（host 不裁剪）。
public struct DisplayPreviewV2: Equatable, Sendable {
    public let include_corrections: Bool
    public let install: OrderInstallV2

    public init(include_corrections: Bool, install: OrderInstallV2) {
        self.include_corrections = include_corrections
        self.install = install
    }
}

// MARK: - DisplayFinalizeV2（event26 body，44 bytes）

/// V2 DisplayFinalizeV2 事件体。固定 44 bytes：
/// `u32 schema=2, u32 tag=26, u64 preview_revision, u64 prepared_request_id,
///  u64 prepared_publication_revision, u64 geometry_revision, u32 first_page_count`。
public struct DisplayFinalizeV2: Equatable, Sendable {
    public let preview_revision: UInt64
    public let prepared_request_id: UInt64
    public let prepared_publication_revision: UInt64
    public let geometry_revision: UInt64
    public let first_page_count: UInt32

    public init(preview_revision: UInt64,
                prepared_request_id: UInt64,
                prepared_publication_revision: UInt64,
                geometry_revision: UInt64,
                first_page_count: UInt32) {
        self.preview_revision = preview_revision
        self.prepared_request_id = prepared_request_id
        self.prepared_publication_revision = prepared_publication_revision
        self.geometry_revision = geometry_revision
        self.first_page_count = first_page_count
    }
}

// MARK: - DisplayPreviewReadyV2（effect20 body）

/// V2 DisplayPreviewReadyV2：preview 响应（不含 token / target）。
/// 字段顺序与 Rust `DisplayPreviewReadyV2` 严格一致。
public struct DisplayPreviewReadyV2: Equatable, Sendable {
    public let preview_revision: UInt64
    public let prepared_request_id: UInt64
    public let prepared_publication_revision: UInt64
    public let display_revision: UInt64
    public let geometry_revision: UInt64
    public let first_page_count: UInt32
    public let tail_slots: UInt32
    public let include_corrections: Bool
    public let candidates: [DisplayPreviewCandidate]

    public init(preview_revision: UInt64,
                prepared_request_id: UInt64,
                prepared_publication_revision: UInt64,
                display_revision: UInt64,
                geometry_revision: UInt64,
                first_page_count: UInt32,
                tail_slots: UInt32,
                include_corrections: Bool,
                candidates: [DisplayPreviewCandidate]) {
        self.preview_revision = preview_revision
        self.prepared_request_id = prepared_request_id
        self.prepared_publication_revision = prepared_publication_revision
        self.display_revision = display_revision
        self.geometry_revision = geometry_revision
        self.first_page_count = first_page_count
        self.tail_slots = tail_slots
        self.include_corrections = include_corrections
        self.candidates = candidates
    }
}

// MARK: - RankInstalledV2（effect18 body：full order WITH DisplayTarget）

/// V2 Rank Installed：receipt + 完整 DisplayOrderV2（含 DisplayTarget）。
/// `receipt.publication_revision == order.display_revision`。
public struct RankInstalledV2: Equatable, Sendable {
    public let receipt: AIInstallReceipt
    public let order: DisplayOrderV2

    public init(receipt: AIInstallReceipt, order: DisplayOrderV2) {
        self.receipt = receipt
        self.order = order
    }
}

// MARK: - CandidateChangedV2（event22 body）

/// V2 CandidateChanged：change 复用 V1 inline `candidateChanged` 记录
/// （candidate_revision / total_count / snapshot? / anchor?），witness 为 V2
/// `KeyboardWitness?`（若 Some，`witness.originalKeys == snapshot.phonetic`）。
public struct CandidateChangedV2: Equatable, Sendable {
    public let candidate_revision: UInt64
    public let total_count: UInt32
    public let snapshot: AIFullSnapshot?
    public let anchor: AIFullSpanAnchor?
    public let witness: KeyboardWitness?

    public init(candidate_revision: UInt64,
                total_count: UInt32,
                snapshot: AIFullSnapshot?,
                anchor: AIFullSpanAnchor?,
                witness: KeyboardWitness?) {
        self.candidate_revision = candidate_revision
        self.total_count = total_count
        self.snapshot = snapshot
        self.anchor = anchor
        self.witness = witness
    }
}

// MARK: - RequestConfigV2

/// V2 RequestConfigV2：`mode` + `configRevision`（非零） + `capabilityRevision`
/// （非零） + `localModelIdentity?`。字段顺序与 Rust `RequestConfigV2` 一致。
public typealias RequestConfigV2 = L2RequestConfigV2

// MARK: - 桥接输入/输出 owned DTO

/// `previewDisplay` 的 owned 入参：`prepared_stamp`（用于校验 handle epoch）
/// + `prepared`（RankPreparedV2）。Swift 端不再重组 prepared；frozen 字段
/// 全部由 prepared 携带。
public struct OwnedPreparedOrderV2: Equatable, Sendable {
    public let prepared_stamp: AIRequestStamp
    public let prepared: RankPreparedV2

    public init(prepared_stamp: AIRequestStamp, prepared: RankPreparedV2) {
        self.prepared_stamp = prepared_stamp
        self.prepared = prepared
    }
}

/// `previewDisplay` 的 owned 出参：stamp + preview-ready DTO（**不含** token /
/// target）。display_revision / geometry_revision 由 effect20 内部回传，但不
/// 暴露给 UI；UI 只拿 stableID / text / source。
public struct OwnedDisplayPreviewV2: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let preview: DisplayPreviewReadyV2

    public init(stamp: AIRequestStamp, preview: DisplayPreviewReadyV2) {
        self.stamp = stamp
        self.preview = preview
    }
}

/// `finalizeDisplay` 的 owned 出参：receipt + 完整 installed DisplayOrderV2
/// （含 DisplayTarget）+ frame + batch。`order` 必须来自 effect18（owned
/// 全量），**不可**从 `frame` 的 L1 candidate 文本重建。
public struct DisplayInstallResultV2: Equatable, Sendable {
    public let receipt: AIInstallReceipt
    public let order: DisplayOrderV2
    public let frame: FrameSnapshot
    public let batch: OwnedAIBatch

    public init(receipt: AIInstallReceipt, order: DisplayOrderV2, frame: FrameSnapshot, batch: OwnedAIBatch) {
        self.receipt = receipt
        self.order = order
        self.frame = frame
        self.batch = batch
    }
}
