import Foundation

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
    public let absoluteIndex: UInt32

    public init(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                candidateRevision: UInt64, layoutRevision: UInt64, absoluteIndex: UInt32) {
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.absoluteIndex = absoluteIndex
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
    }

    /// AI 可见快照必须非空、无重复、全覆盖、一对一，且来源与可见集一致。
    /// 调用方仍须把这些值与 owned publication/当前宿主身份核对，不能只凭本构造器授信。
    public init?(activation: UInt64, handleIdentity: UInt64, generation: UInt64,
                 candidateRevision: UInt64, layoutRevision: UInt64, displayRevision: UInt64,
                 absoluteIndices: [UInt32], highlight: UInt32, numberedRows: [[UInt32]]? = nil,
                 stableIDs: [UInt32: UInt64], correctionIndices: Set<UInt32> = []) {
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
    }

    public var isAIActive: Bool { displayRevision > 0 }
    public var containsCorrections: Bool { !correctionIndices.isEmpty }

    public func contains(absoluteIndex: UInt32) -> Bool { absoluteIndices.contains(absoluteIndex) }
    public func stableID(forAbsolute absoluteIndex: UInt32) -> UInt64? { stableIDs[absoluteIndex] }
    public func isCorrection(absoluteIndex: UInt32) -> Bool { correctionIndices.contains(absoluteIndex) }

    /// 所有选择来源都必须经本校验；旧 init 的载荷无法匹配 AI 帧。
    public func accepts(_ payload: CandidateSelectionPayload) -> Bool {
        self.payload(forAbsolute: payload.absoluteIndex) == payload
    }

    public func payload(forAbsolute absoluteIndex: UInt32) -> CandidateSelectionPayload? {
        guard contains(absoluteIndex: absoluteIndex) else { return nil }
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
