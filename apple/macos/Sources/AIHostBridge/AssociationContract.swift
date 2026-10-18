import Foundation
import HostSupport

// Task 4 切片（2026-10-19）：联想（Association）的宿主侧值类型。
//
// 这是 `core/crates/ai/src/l2_contract.rs::AssociationIdentity` 与
// `core/crates/format/src/ai_contract.rs::CommitSource` 在 Swift 侧的唯一镜像；
// 数值不参与语义，只作为不透明 token 持有。**面板文本不是 proof**——proof 必须由
// `preview_association_commit` 返回的 `AssociationAcceptProof` 持有，UI 不能跳过 host
// bridge 自行构造。

// MARK: - 枚举镜像

/// `core/crates/format/src/ai_contract.rs::CommitSource` 的 Swift 镜像。
///
/// 与已冻结的 `AIProofSource`（只 `case ownCommit`）正交：L1 / L2Candidate / Association
/// 三种 commit source；FFI 边界按 raw UInt32 编码，未列出值解码即拒绝。
public enum AICommitSource: UInt32, Sendable, Equatable {
    case l1 = 1
    case l2Candidate = 2
    case association = 3
}

/// `core/crates/ai/src/l2_contract.rs::AssociationKind` 的 Swift 镜像。
///
/// 当前只 `case association`；其它 wire 值在解码处拒绝。
public enum AIAssociationKind: UInt32, Sendable, Equatable {
    case association = 1
}

// MARK: - 核心 wire 镜像

/// `core/crates/ai/src/l2_contract.rs::AssociationIdentity` 的 Swift 镜像。
///
/// 不透明 identity：UI 文本只是 display，proof / 接受权威必须由 host bridge 给出。
/// `frameId` 在 Rust 内部 == request_id；`anchorDigest` 是 32 字节 SHA-256 风格 digest。
public struct AssociationIdentity: Equatable, Sendable {
    public let frameId: UInt64
    public let associationId: UInt64
    public let source: AICommitSource
    public let text: String
    public let anchorDigest: [UInt8]

    public init(frameId: UInt64, associationId: UInt64, source: AICommitSource,
                text: String, anchorDigest: [UInt8]) {
        precondition(anchorDigest.count == 32, "AssociationIdentity.anchorDigest must be 32 bytes")
        self.frameId = frameId
        self.associationId = associationId
        self.source = source
        self.text = text
        self.anchorDigest = anchorDigest
    }

    /// source 必须是 `association`（spec §10：联想单独 source，不与 L1 / L2 混算）。
    public var isValidForAccept: Bool {
        source == .association
            && frameId != 0
            && associationId != 0
            && !text.isEmpty
            && anchorDigest.count == 32
    }
}

/// `core/crates/ai/src/l2_contract.rs::AssociationAcceptToken` 的 Swift 镜像。
///
/// 接受 owner 必须**原子消费** (request, frame, association) 三元组；克隆不授予另一次接受。
/// `requestId == frameId` 在 Rust 内部保证；Swift 端不二次校验，留给 host bridge 验证。
public struct AssociationAcceptToken: Equatable, Sendable {
    public let requestId: UInt64
    public let frameId: UInt64
    public let associationId: UInt64

    public init(requestId: UInt64, frameId: UInt64, associationId: UInt64) {
        self.requestId = requestId
        self.frameId = frameId
        self.associationId = associationId
    }
}

/// `core/crates/ai/src/l2_contract.rs::AssociationAnchor` 在 Swift 侧的影子。
///
/// 仅作为 identity 绑定 digest 的来源描述；宿主不参与构造。
public struct AssociationAnchor: Equatable, Sendable {
    public let compositionRevision: UInt64
    public let remainingKeyDigest: [UInt8]
    public let contextRevision: UInt64
    public let contextDigest: [UInt8]

    public init(compositionRevision: UInt64, remainingKeyDigest: [UInt8],
                contextRevision: UInt64, contextDigest: [UInt8]) {
        precondition(remainingKeyDigest.count == 32, "remainingKeyDigest must be 32 bytes")
        precondition(contextDigest.count == 32, "contextDigest must be 32 bytes")
        self.compositionRevision = compositionRevision
        self.remainingKeyDigest = remainingKeyDigest
        self.contextRevision = contextRevision
        self.contextDigest = contextDigest
    }
}

// MARK: - UI 投影

/// UI 投影：面板上展示的字符 + accept token + 当前 frame generation。
///
/// 三个字段绑定同一展示 token；`frameGeneration` 防止跨帧复用，host 接受时再次校验。
/// 文本只是 display，不构成接受权威。
public struct AssociationDisplay: Equatable, Sendable {
    public let text: String
    public let token: AssociationAcceptToken
    public let frameGeneration: UInt64
    public let anchorDigest: [UInt8]

    public init(text: String, token: AssociationAcceptToken, frameGeneration: UInt64,
                anchorDigest: [UInt8]) {
        precondition(anchorDigest.count == 32, "AssociationDisplay.anchorDigest must be 32 bytes")
        self.text = text
        self.token = token
        self.frameGeneration = frameGeneration
        self.anchorDigest = anchorDigest
    }
}

// MARK: - 提交契约

/// spec §10.1 `PreparedCommit` 的最小 Swift 投影。
///
/// 仅携带宿主在联想接受前**已核对**的最小集：composition 文本、规范化拼音、源。
/// `selectedText` 是 L1 默认结果；`l2TokenId` 非 nil 时表示 L2 overlay 接受路径。
/// 不持有 Engine opaque token；token 仍由 Engine 内部按 id 索引（spec §10.1）。
public struct PreparedCommit: Equatable, Sendable {
    public let selectedText: String
    public let composedText: String
    public let normalizedReading: String
    public let source: AICommitSource
    public let l2TokenId: UInt64?
    public let compositionRevision: UInt64
    public let preflightDigest: [UInt8]

    public init(selectedText: String, composedText: String, normalizedReading: String,
                source: AICommitSource, l2TokenId: UInt64?,
                compositionRevision: UInt64, preflightDigest: [UInt8]) {
        precondition(preflightDigest.count == 32, "preflightDigest must be 32 bytes")
        self.selectedText = selectedText
        self.composedText = composedText
        self.normalizedReading = normalizedReading
        self.source = source
        self.l2TokenId = l2TokenId
        self.compositionRevision = compositionRevision
        self.preflightDigest = preflightDigest
    }

    /// spec §10.1：`source == association` 在 L1/L2 提交路径上不合法。
    public var isValidForRegularCommit: Bool {
        source == .l1 || source == .l2Candidate
    }
}

/// spec §10.1 `AssociationAcceptProof` 的 Swift 投影。
///
/// host bridge 接受 owner 用此 proof 发起原子提交；原子提交失败时**整次**丢弃，
/// 宿主可重试 Tab。`acceptedComposition` / `acceptedAssociation` 是接受 owner
/// 承诺的「已核对的实际」文本，宿主写入时再次校验，失败不写。
public struct AssociationAcceptProof: Equatable, Sendable {
    public let token: AssociationAcceptToken
    public let identity: AssociationIdentity
    public let frameGeneration: UInt64
    public let compositionRevision: UInt64
    public let preflightDigest: [UInt8]
    public let acceptedComposition: String
    public let acceptedAssociation: String
    public let anchorDigest: [UInt8]

    public init(token: AssociationAcceptToken, identity: AssociationIdentity,
                frameGeneration: UInt64, compositionRevision: UInt64,
                preflightDigest: [UInt8], acceptedComposition: String,
                acceptedAssociation: String, anchorDigest: [UInt8]) {
        precondition(preflightDigest.count == 32, "preflightDigest must be 32 bytes")
        precondition(anchorDigest.count == 32, "anchorDigest must be 32 bytes")
        self.token = token
        self.identity = identity
        self.frameGeneration = frameGeneration
        self.compositionRevision = compositionRevision
        self.preflightDigest = preflightDigest
        self.acceptedComposition = acceptedComposition
        self.acceptedAssociation = acceptedAssociation
        self.anchorDigest = anchorDigest
    }

    /// 在联想接受 owner 给出的承诺与 host 期望写入的文本完全一致时返回 `true`。
    /// host 原子写入前必须用本方法校验；不一致时**整次**拒绝并保留 Tab 键。
    public func matches(writeComposition: String, writeAssociation: String) -> Bool {
        writeComposition == acceptedComposition && writeAssociation == acceptedAssociation
    }
}

/// spec §10.1 `CommitPreviewError` 的 Swift 投影（仅本切片需要的闭集）。
///
/// 真实 host bridge 可能映射 Rust `TrackBCError` 子集；本切片先固定最小可观测集合，
/// 后续 follow-up 不增加新 case（避免 shape 漂移；如需新增须重新审 spec §10.1）。
public enum CommitPreviewError: Error, Equatable, Sendable {
    /// 宿主未连接（Task 4 切片下的生产实际状态：FFI 未落地）。
    case notConnected
    /// 没有 composition（spec §10.0：空 composition 不接受联想）。
    case noComposition
    /// 没有 L1 默认结果可提交。
    case noDefaultCandidate
    /// 提供的 identity 文本/anchor 与 L1 不一致（pinyin proof 失败或被伪造）。
    case invalidParseProof
    /// 提交时刻 composition 已推进（generation / revision 颠倒）。
    case staleComposition
    /// host bridge 主动拒绝（provider 失效 / 鉴权失败 / 限流等统一归并）。
    case rejected
}

// MARK: - 原子提交回执

/// spec §10.1 `AtomicCommitReceipt` 在 Swift 侧的最窄投影（仅写文档所需字段）。
///
/// host bridge 实现（生产路径为 `InputController`）在原子写入成功后返回；UI 拿到
/// receipt 后可记录 `OwnCommitReceipt` 供后续 rollback / 句账本对齐。
/// 完整 receipt（document_anchor / cursor_anchor / commit_sequence / segment_range…）
/// 待 host bridge 真接线后再扩字段；本切片只给 UI 必要子集。
public struct AtomicCommitReceipt: Equatable, Sendable {
    public let text: String
    public let range: AIUtf16Span
    public let frameGeneration: UInt64
    public let compositionRevision: UInt64
    public let associationSegmentRange: AIUtf16Span?

    public init(text: String, range: AIUtf16Span, frameGeneration: UInt64,
                compositionRevision: UInt64, associationSegmentRange: AIUtf16Span?) {
        self.text = text
        self.range = range
        self.frameGeneration = frameGeneration
        self.compositionRevision = compositionRevision
        self.associationSegmentRange = associationSegmentRange
    }
}
