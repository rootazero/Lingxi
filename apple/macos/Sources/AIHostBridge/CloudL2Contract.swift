import Foundation
import HostSupport

// Task 5：V2 Cloud L2 Swift 域类型与 Provider 协议。
//
// 字节布局与 Rust `core/crates/ai/src/keyboard_correction.rs` 1:1 对齐；
// wire 编码经 `CloudL2WireCodec` / `CloudL2Transport` 完成（与 Task 3 黄金 bytes 一致）。
// 全部类型为不可变 Sendable 值；Provider 协议见 `L2LanguageModelProvider`。

// MARK: - 字段上限（与 Rust `core/crates/ai/src/constants.rs` 一致）

public enum CloudL2WireLimit {
    public static let maxCorrectionSyllables: UInt32 = 32
    public static let maxCorrections: UInt32 = 2
    public static let maxDisplayItems: UInt32 = 514
    public static let maxKeyBytes: UInt32 = 4_096
    public static let maxKeyboardCorrectionTextBytes: UInt32 = 1_024
    public static let maxModelIdentityBytes: UInt32 = 128
    /// V2 schema 标识；所有 V2 载荷前缀 = `u32(2)`。
    public static let v2Schema: UInt32 = 2
}

// MARK: - 模型身份

public struct L2ModelIdentity: Equatable, Sendable {
    public let providerRevision: String
    public let modelRevision: String
    public let promptRevision: String

    public init(providerRevision: String, modelRevision: String, promptRevision: String) {
        self.providerRevision = providerRevision
        self.modelRevision = modelRevision
        self.promptRevision = promptRevision
    }
}

// MARK: - L2ConfigV2（ConfigChangedV2 wire payload）

public struct L2ConfigV2: Equatable, Sendable {
    public let configRevision: UInt64
    public let capabilityRevision: UInt64
    public let aiEnabled: Bool
    public let mode: L2ProviderMode
    public let continuationEnabled: Bool
    public let tailSlots: UInt32
    public let cloudPolicy: L2CloudPolicy
    public let consentRevision: UInt64
    public let cloudReady: Bool
    public let localModelIdentity: L2ModelIdentity?

    public init(
        configRevision: UInt64,
        capabilityRevision: UInt64,
        aiEnabled: Bool,
        mode: L2ProviderMode,
        continuationEnabled: Bool,
        tailSlots: UInt32,
        cloudPolicy: L2CloudPolicy,
        consentRevision: UInt64,
        cloudReady: Bool,
        localModelIdentity: L2ModelIdentity?
    ) {
        self.configRevision = configRevision
        self.capabilityRevision = capabilityRevision
        self.aiEnabled = aiEnabled
        self.mode = mode
        self.continuationEnabled = continuationEnabled
        self.tailSlots = tailSlots
        self.cloudPolicy = cloudPolicy
        self.consentRevision = consentRevision
        self.cloudReady = cloudReady
        self.localModelIdentity = localModelIdentity
    }
}

// MARK: - RequestConfigV2（RankRequestV2 / ContinuationRequestV2 内部 config 子记录）

public struct L2RequestConfigV2: Equatable, Sendable {
    public let mode: L2ProviderMode
    public let configRevision: UInt64
    public let capabilityRevision: UInt64
    public let localModelIdentity: L2ModelIdentity?

    public init(
        mode: L2ProviderMode,
        configRevision: UInt64,
        capabilityRevision: UInt64,
        localModelIdentity: L2ModelIdentity?
    ) {
        self.mode = mode
        self.configRevision = configRevision
        self.capabilityRevision = capabilityRevision
        self.localModelIdentity = localModelIdentity
    }
}

// MARK: - KeyboardWitness

public enum KeyboardScheme: UInt32, Sendable, Equatable {
    case quanpin = 0
    case shuangpin = 1
}

public struct KeyboardWitness: Equatable, Sendable {
    public let originalKeys: String
    public let scheme: KeyboardScheme
    public let selectedPrefix: String

    public init(originalKeys: String, scheme: KeyboardScheme, selectedPrefix: String) {
        self.originalKeys = originalKeys
        self.scheme = scheme
        self.selectedPrefix = selectedPrefix
    }
}

// MARK: - KeyboardEditV2

public struct KeyboardEditV2: Equatable, Sendable {
    public let at: UInt32
    public let from: UInt32?
    public let to: UInt32?

    public init(at: UInt32, from: UInt32?, to: UInt32?) {
        self.at = at
        self.from = from
        self.to = to
    }
}

// MARK: - KeyboardCorrectionProposal

public struct KeyboardSyllable: Equatable, Sendable {
    public let value: UInt16

    public init(value: UInt16) {
        self.value = value
    }
}

public struct KeyboardCorrectionProposal: Equatable, Sendable {
    public let originalKeys: String
    public let correctedKeys: String
    public let text: String
    public let syllables: [KeyboardSyllable]
    public let edits: [KeyboardEditV2]
    public let confidenceBps: UInt32

    public init(
        originalKeys: String,
        correctedKeys: String,
        text: String,
        syllables: [KeyboardSyllable],
        edits: [KeyboardEditV2],
        confidenceBps: UInt32
    ) {
        self.originalKeys = originalKeys
        self.correctedKeys = correctedKeys
        self.text = text
        self.syllables = syllables
        self.edits = edits
        self.confidenceBps = confidenceBps
    }
}

// MARK: - RankWithCorrections

public struct RankWithCorrections: Equatable, Sendable {
    /// `nil` 表示使用冻结的原始顺序；`Some` 必须完整覆盖 `frozenRank`。
    public let rank: [UInt64]?
    public let corrections: [KeyboardCorrectionProposal]
    public let frozenRank: [UInt64]

    public init(rank: [UInt64]?, corrections: [KeyboardCorrectionProposal], frozenRank: [UInt64]) {
        self.rank = rank
        self.corrections = corrections
        self.frozenRank = frozenRank
    }
}

// MARK: - DisplaySource / DisplayTarget / DisplayCandidate / DisplayOrderV2

public enum DisplaySource: UInt32, Sendable, Equatable {
    case l1 = 0
    case correction = 1
}

public enum DisplayTarget: Equatable, Sendable {
    case l1(baseIndex: UInt32)
    case correction(token: UInt64)
}

public struct DisplayCandidate: Equatable, Sendable {
    public let stableID: UInt64
    public let text: String
    public let source: DisplaySource
    public let target: DisplayTarget

    public init(stableID: UInt64, text: String, source: DisplaySource, target: DisplayTarget) {
        self.stableID = stableID
        self.text = text
        self.source = source
        self.target = target
    }
}

public struct DisplayOrderV2: Equatable, Sendable {
    public let displayRevision: UInt64
    public let geometryRevision: UInt64
    public let firstPageCount: UInt32
    public let tailSlots: UInt32
    public let candidates: [DisplayCandidate]

    public init(
        displayRevision: UInt64,
        geometryRevision: UInt64,
        firstPageCount: UInt32,
        tailSlots: UInt32,
        candidates: [DisplayCandidate]
    ) {
        self.displayRevision = displayRevision
        self.geometryRevision = geometryRevision
        self.firstPageCount = firstPageCount
        self.tailSlots = tailSlots
        self.candidates = candidates
    }
}

// MARK: - SelectionRecordV2

public struct SelectionRecordV2: Equatable, Sendable {
    public let displayRevision: UInt64
    public let geometryRevision: UInt64
    public let stableID: UInt64

    public init(displayRevision: UInt64, geometryRevision: UInt64, stableID: UInt64) {
        self.displayRevision = displayRevision
        self.geometryRevision = geometryRevision
        self.stableID = stableID
    }
}

// MARK: - Provider 请求（owned DTO：AIRequestStamp 不由网络回显覆盖）

public struct OwnedRankRequestV2: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let snapshot: AIFullSnapshot
    public let context: AIContextRecord
    public let requestConfig: L2RequestConfigV2
    public let witness: KeyboardWitness?

    public init(
        stamp: AIRequestStamp,
        snapshot: AIFullSnapshot,
        context: AIContextRecord,
        requestConfig: L2RequestConfigV2,
        witness: KeyboardWitness?
    ) {
        self.stamp = stamp
        self.snapshot = snapshot
        self.context = context
        self.requestConfig = requestConfig
        self.witness = witness
    }
}

public struct OwnedContinuationRequestV2: Equatable, Sendable {
    public let stamp: AIRequestStamp
    public let anchor: AIFullSpanAnchor
    public let context: AIContextRecord
    public let requestConfig: L2RequestConfigV2

    public init(
        stamp: AIRequestStamp,
        anchor: AIFullSpanAnchor,
        context: AIContextRecord,
        requestConfig: L2RequestConfigV2
    ) {
        self.stamp = stamp
        self.anchor = anchor
        self.context = context
        self.requestConfig = requestConfig
    }
}

// MARK: - Provider 协议

/// L2 Provider 协议（Task 5）：替换旧 `LocalLanguageModelProvider` 的云端路由。
///
/// 旧 `LocalLanguageModelProvider` 保留作为本地 adapter 转接。
/// 返回 `AIProviderResult`（契约 §5.6），V2 rank 用 `.rankWithCorrections` 携带纠错。
public protocol L2LanguageModelProvider: Sendable {
    func rank(_ request: OwnedRankRequestV2) async -> AIProviderResult
    func continueText(_ request: OwnedContinuationRequestV2) async -> AIProviderResult
    func cancel(_ stamp: AIRequestStamp) async
}

// MARK: - Wire Tag 常量（与 Rust `core/crates/ai/src/keyboard_correction.rs` 1:1）

/// V2 wire tag 数值常量。`struct` + `static let` 避免空 enum 不能声明 raw type 的限制。
public enum CloudL2WireTag: Sendable {
    // Events 21–24
    public static let configChangedV2: UInt32 = 21
    public static let candidateChangedV2: UInt32 = 22
    public static let orderInstallV2: UInt32 = 23
    public static let selectionRecordV2: UInt32 = 24
    // Effects 16–19
    public static let rankRequestV2: UInt32 = 16
    public static let rankPreparedV2: UInt32 = 17
    public static let rankInstalledV2: UInt32 = 18
    public static let continuationRequestV2: UInt32 = 19
    // Result kind 4
    public static let rankWithCorrections: UInt32 = 4
}
