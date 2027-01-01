import Foundation

/// L2 补充候选的请求身份快照（不透明 token 之外的 freshness 证据）。
///
/// 值来自当次 `AIL2RequestStamp`；Rust 侧仍会用完整 stamp 校验，Swift 侧只用它
/// 拒绝陈旧的选择（换组合 / 换 generation / 换请求后旧槽位不再可提交）。
public struct L2SelectionStamp: Equatable, Sendable {
    /// L2 请求 id（`AIL2RequestStamp.request_id`）。
    public let requestID: UInt64
    /// 请求冻结时的组合 revision（`AIL2RequestStamp.composition_revision`）。
    public let compositionRevision: UInt64
    /// 请求冻结时的配置 revision。
    public let configRevision: UInt64
    /// 请求冻结时的隐私 consent revision。
    public let privacyRevision: UInt64

    public init(requestID: UInt64, compositionRevision: UInt64,
                configRevision: UInt64, privacyRevision: UInt64) {
        self.requestID = requestID
        self.compositionRevision = compositionRevision
        self.configRevision = configRevision
        self.privacyRevision = privacyRevision
    }
}

/// 选择目标的显式域：L1 是引擎候选下标，L2 是独立 token 域。
///
/// L2 **不得**借用 L1 的 base index 或按文字反查：唯一可用身份是 Rust 注册表签发的
/// `tokenID`（加上帧 generation 与请求 stamp 供本地 freshness 校验）。
public enum CandidateSelectionTarget: Equatable, Sendable {
    /// 引擎 L1 候选：按下标经既有 `Select` 管线。
    case l1
    /// L2 补充候选：`tokenID` 由 Rust L2 结果登记，`generation` 是发布时的帧 generation。
    case l2(tokenID: UInt64, generation: UInt64, stamp: L2SelectionStamp)
    /// 已安装 L2 promotion 统一投影的槽位：身份是
    /// `(displayRevision, stableID)`，由 Rust 在 selection 时重跑 stamp / 过期校验。
    ///
    /// 该域**只**来自投影快照（``VisibleCandidateSnapshot/isPromotionProjection``），
    /// 绝不与 legacy L1 / legacy AI stable id / L2 token 域互相折算。
    case promotion(displayRevision: UInt64, stableID: UInt64)
    /// 本地英文词表候选：身份是词形 + 触发它的完整组合。
    ///
    /// 完全在 Swift 侧：提交走 `commitGeneratedText`，**不**调用 Rust `Select`，
    /// 也不改 `FrameSnapshot.candidates` 或 `.lx`（英文永不进 `.lx` 键空间）。
    case english(text: String, composition: String)
}

/// 按下时的同帧选择身份；旧入口仅供无 AI 的 L1 路径。
/// stableID 是 FFI 注册表分配的不透明身份，不是 base index，也不是 correction token。
public struct CandidateSelectionPayload: Equatable, Sendable {
    public let activation: UInt64
    public let handleIdentity: UInt64
    public let generation: UInt64
    public let candidateRevision: UInt64
    public let layoutRevision: UInt64
    public let displayRevision: UInt64
    public let stableID: UInt64?
    /// 显示绝对下标；AI 路径只能通过 stableID 选择，禁止传给旧 Select。
    /// L2 载荷不使用该字段（固定为 `UInt32.max`），身份只在 ``target``。
    public let absoluteIndex: UInt32
    /// 选择目标域：L1（引擎下标）或 L2（独立 token）。
    public let target: CandidateSelectionTarget
    public private(set) var supplementRevision: UInt64 = 0

    public init(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                candidateRevision: UInt64, layoutRevision: UInt64, absoluteIndex: UInt32) {
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.absoluteIndex = absoluteIndex
        self.target = .l1
        displayRevision = 0
        stableID = nil
    }

    /// L2 补充候选载荷：身份是 token + 发布 generation + 请求 stamp，不是任何 L1 下标。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 candidateRevision: UInt64, layoutRevision: UInt64,
                 tokenID: UInt64, tokenGeneration: UInt64, stamp: L2SelectionStamp, supplementRevision: UInt64 = 0) {
        self.supplementRevision = supplementRevision
        guard tokenID > 0, tokenGeneration > 0, stamp.requestID > 0, generation == tokenGeneration else {
            return nil
        }
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.absoluteIndex = .max
        self.target = .l2(tokenID: tokenID, generation: tokenGeneration, stamp: stamp)
        displayRevision = 0
        stableID = nil
    }

    /// AI 载荷必须带非零 publication 与不透明 stable identity；无效输入拒绝，不降级为 L1。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 candidateRevision: UInt64, layoutRevision: UInt64, displayRevision: UInt64,
                 stableID: UInt64, absoluteIndex: UInt32) {
        guard displayRevision > 0, stableID > 0 else { return nil }
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.displayRevision = displayRevision
        self.stableID = stableID
        self.absoluteIndex = absoluteIndex
        self.target = .l1
    }

    /// 已安装 promotion 投影槽位的载荷：唯一身份是 `(displayRevision, stableID)`。
    ///
    /// 无效输入拒绝；调用方必须把它交给 `selectL2PromotionTarget`，不得回落 L1 `Select`。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 candidateRevision: UInt64, layoutRevision: UInt64, absoluteIndex: UInt32,
                 promotionDisplayRevision: UInt64, promotionStableID: UInt64) {
        guard promotionDisplayRevision > 0, promotionStableID > 0 else { return nil }
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.displayRevision = promotionDisplayRevision
        self.stableID = promotionStableID
        self.absoluteIndex = absoluteIndex
        self.target = .promotion(displayRevision: promotionDisplayRevision, stableID: promotionStableID)
    }

    /// 本地英文词表补充槽载荷：词形与触发它的完整组合都必须非空。
    ///
    /// 英文不经过 Rust，没有 L1 可见快照（零中文候选时本来就没有 snapshot），
    /// 因此 revision 字段固定为 0：提交只读 `text` / `composition`。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 text: String, composition: String) {
        guard !text.isEmpty, !composition.isEmpty else { return nil }
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = 0
        self.layoutRevision = 0
        self.absoluteIndex = .max
        self.target = .english(text: text, composition: composition)
        displayRevision = 0
        stableID = nil
    }

    /// 该载荷是否属于 L2 独立 token 域。
    public var isL2: Bool {
        if case .l2 = target { return true }
        return false
    }

    /// 该载荷是否属于本地英文词表域。
    public var isEnglish: Bool {
        if case .english = target { return true }
        return false
    }

    /// 是否来自补充槽域（L2 独立 token 或本地英文词表）：两者都只在 supplement cells 命中。
    public var isSupplement: Bool { isL2 || isEnglish }

    /// 该载荷是否属于已安装 promotion 投影域。
    public var isPromotion: Bool {
        if case .promotion = target { return true }
        return false
    }

    /// promotion 域身份（`nil` = 非投影载荷）。
    public var promotionIdentity: (displayRevision: UInt64, stableID: UInt64)? {
        if case let .promotion(displayRevision, stableID) = target {
            return (displayRevision, stableID)
        }
        return nil
    }
}

/// 一次显示的可见集合、编号行与稳定身份，供数字、Space、mouse 与 AX 共用。
/// AI 构造入口失败返回 nil；绝不以缺失映射降级到旧 index 选择。
public struct VisibleCandidateSnapshot: Equatable, Sendable {
    public let activation: UInt64
    public let handleIdentity: UInt64
    public let generation: UInt64
    public let candidateRevision: UInt64
    public let layoutRevision: UInt64
    public let displayRevision: UInt64
    public let absoluteIndices: [UInt32]
    public let highlight: UInt32
    public private(set) var numberedRows: [[UInt32]]?
    public let stableIDs: [UInt32: UInt64]
    /// 来源由 RankInstalledV2.source 显式传入，不推测 stableID/token 位编码。
    public let correctionIndices: Set<UInt32>
    /// 本快照是否来自 Rust 已安装的 L2 promotion 投影表。
    ///
    /// `true` ⇒ 每个下标的选择身份只能是 `.promotion(displayRevision, stableID)`；
    /// 绝不回落到 legacy L1 `Select` 或 legacy AI stable id。
    public let promotionDomain: Bool
    /// promoted（AI 推荐）槽位的显示绝对下标集合；**只**用于绘制星标，
    /// 不进入 correction 注册表、不改变候选文本 / 编号 / 学习。
    public let aiPromotedIndices: Set<UInt32>

    /// 无 AI 的兼容入口。
    public init(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                candidateRevision: UInt64, layoutRevision: UInt64, absoluteIndices: [UInt32],
                highlight: UInt32, numberedRows: [[UInt32]]? = nil) {
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.absoluteIndices = absoluteIndices
        self.highlight = highlight
        self.numberedRows = numberedRows
        displayRevision = 0
        stableIDs = [:]
        correctionIndices = []
        promotionDomain = false
        aiPromotedIndices = []
    }

    /// AI 可见快照必须非空、无重复、全覆盖、一对一，且来源与可见集一致。
    /// 调用方仍须把这些值与 owned publication/当前宿主身份核对，不能只凭本构造器授信。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 candidateRevision: UInt64, layoutRevision: UInt64, displayRevision: UInt64,
                 absoluteIndices: [UInt32], highlight: UInt32, numberedRows: [[UInt32]]? = nil,
                 stableIDs: [UInt32: UInt64], correctionIndices: Set<UInt32> = []) {
        self.init(activation: activation, handleIdentity: handleIdentity, generation: generation,
                  candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                  displayRevision: displayRevision, absoluteIndices: absoluteIndices,
                  highlight: highlight, numberedRows: numberedRows, stableIDs: stableIDs,
                  correctionIndices: correctionIndices, promotionDomain: false, aiPromotedIndices: [])
    }

    /// 投影快照专用工厂：`stableIDs` 由 `L2PromotionSnapshot.slots` 按下标签发。
    ///
    /// 与 legacy AI 入口**分开**：投影域不能被伪造成 legacy stable id 混排，也不能
    /// 按 base index 交给旧 Select。校验与 AI 入口一致，另要求 promoted 集合是可见子集。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 candidateRevision: UInt64, layoutRevision: UInt64, displayRevision: UInt64,
                 absoluteIndices: [UInt32], highlight: UInt32, numberedRows: [[UInt32]]? = nil,
                 promotionStableIDs: [UInt32: UInt64], aiPromotedIndices: Set<UInt32> = []) {
        self.init(activation: activation, handleIdentity: handleIdentity, generation: generation,
                  candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                  displayRevision: displayRevision, absoluteIndices: absoluteIndices,
                  highlight: highlight, numberedRows: numberedRows, stableIDs: promotionStableIDs,
                  correctionIndices: [], promotionDomain: true,
                  aiPromotedIndices: aiPromotedIndices.intersection(Set(absoluteIndices)))
        // promoted 标记若不是可见子集，说明调用方把别帧的标记混进来了：拒绝而不是裁剪。
        guard aiPromotedIndices.isSubset(of: Set(absoluteIndices)), promotionDomain else { return nil }
    }

    /// 私有统一校验：所有入口最终都经过这里，保证不可能构造出部分授信的 AI 快照。
    private init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                  candidateRevision: UInt64, layoutRevision: UInt64, displayRevision: UInt64,
                  absoluteIndices: [UInt32], highlight: UInt32, numberedRows: [[UInt32]]?,
                  stableIDs: [UInt32: UInt64], correctionIndices: Set<UInt32>,
                  promotionDomain: Bool, aiPromotedIndices: Set<UInt32>) {
        let indices = Set(absoluteIndices)
        guard displayRevision > 0, !absoluteIndices.isEmpty,
              indices.count == absoluteIndices.count, indices.contains(highlight),
              Set(stableIDs.keys) == indices,
              Set(stableIDs.values).count == stableIDs.count,
              stableIDs.values.allSatisfy({ $0 > 0 }),
              correctionIndices.isSubset(of: indices) else { return nil }
        if let rows = numberedRows {
            guard rows.flatMap({ $0 }) == absoluteIndices,
                  rows.allSatisfy({ !$0.isEmpty && $0.count <= 9 }) else { return nil }
        }
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.displayRevision = displayRevision
        self.absoluteIndices = absoluteIndices
        self.highlight = highlight
        self.numberedRows = numberedRows
        self.stableIDs = stableIDs
        self.correctionIndices = correctionIndices
        self.promotionDomain = promotionDomain
        self.aiPromotedIndices = aiPromotedIndices
    }

    public var isAIActive: Bool { displayRevision > 0 }
    /// 是否来自已安装 promotion 投影（payload 域为 `.promotion`）。
    public var isPromotionProjection: Bool { promotionDomain }
    /// 该显示下标是否为 promoted（AI 推荐）槽位；仅用于绘制星标。
    public func isAIPromoted(absoluteIndex: UInt32) -> Bool { aiPromotedIndices.contains(absoluteIndex) }
    public var containsCorrections: Bool { !correctionIndices.isEmpty }

    public func contains(absoluteIndex: UInt32) -> Bool { absoluteIndices.contains(absoluteIndex) }
    public func stableID(forAbsolute absoluteIndex: UInt32) -> UInt64? { stableIDs[absoluteIndex] }
    public func isCorrection(absoluteIndex: UInt32) -> Bool { correctionIndices.contains(absoluteIndex) }

    /// 所有 L1 选择来源都必须经本校验；L2 载荷与旧 init 的载荷无法匹配 AI 帧。
    public func accepts(_ payload: CandidateSelectionPayload) -> Bool {
        guard !payload.isSupplement else { return false }
        return self.payload(forAbsolute: payload.absoluteIndex) == payload
    }

    public func payload(forAbsolute absoluteIndex: UInt32) -> CandidateSelectionPayload? {
        guard contains(absoluteIndex: absoluteIndex) else { return nil }
        if promotionDomain {
            guard let id = stableIDs[absoluteIndex] else { return nil }
            return CandidateSelectionPayload(activation: activation, handleIdentity: handleIdentity,
                generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                absoluteIndex: absoluteIndex, promotionDisplayRevision: displayRevision, promotionStableID: id)
        }
        if isAIActive {
            guard let id = stableIDs[absoluteIndex] else { return nil }
            return CandidateSelectionPayload(activation: activation, handleIdentity: handleIdentity,
                generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                displayRevision: displayRevision, stableID: id, absoluteIndex: absoluteIndex)
        }
        return CandidateSelectionPayload(activation: activation, handleIdentity: handleIdentity,
            generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
            absoluteIndex: absoluteIndex)
    }

    /// 收起视口时保留 display revision、来源与不透明身份，绝不重建为 L1 快照。
    public func narrowed(to indices: [UInt32], highlight: UInt32) -> VisibleCandidateSnapshot? {
        guard !indices.isEmpty, Set(indices).isSubset(of: Set(absoluteIndices)), indices.contains(highlight) else { return nil }
        if promotionDomain {
            return VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
                generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                displayRevision: displayRevision, absoluteIndices: indices, highlight: highlight,
                promotionStableIDs: stableIDs.filter { indices.contains($0.key) },
                aiPromotedIndices: aiPromotedIndices.intersection(indices))
        }
        if isAIActive {
            return VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
                generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                displayRevision: displayRevision, absoluteIndices: indices, highlight: highlight,
                stableIDs: stableIDs.filter { indices.contains($0.key) },
                correctionIndices: correctionIndices.intersection(indices))
        }
        return VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
            generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
            absoluteIndices: indices, highlight: highlight)
    }

    /// 保持身份不变；非法编号行保留为不可选择状态，不能回退到另一行。
    public func bindingNumberedRows(_ rows: [[UInt32]]) -> VisibleCandidateSnapshot {
        var copy = self
        copy.numberedRows = rows
        return copy
    }

    public func payload(forSlot slot: UInt8) -> CandidateSelectionPayload? {
        let rows = numberedRows ?? [absoluteIndices]
        guard slot < 9, rows.flatMap({ $0 }) == absoluteIndices,
              numberedRows == nil || rows.allSatisfy({ !$0.isEmpty && $0.count <= 9 }),
              let row = rows.first(where: { $0.contains(highlight) }), Int(slot) < row.count else { return nil }
        return payload(forAbsolute: row[Int(slot)])
    }

    public func selectSlot(_ slot: UInt8, select: (CandidateSelectionPayload) -> Bool) -> Bool {
        guard let payload = payload(forSlot: slot) else { return true }
        return select(payload)
    }

    public func payload(forHighlight highlight: UInt32) -> CandidateSelectionPayload? {
        payload(forAbsolute: highlight)
    }
}
