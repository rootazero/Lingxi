import Foundation

/// 候选面板 → `CandidateNavigationCoordinator` 的选择确认契约（Task 8）。
///
/// 面板（mouse / AX / future sources）按下时把**当帧**的可见状态与本次按下
/// 的 `absoluteIndex` 一起打包给协调器；协调器据此判定：
///
/// 1. 该 payload 仍属于当前会话（``activation`` 与当前 ``ClientSession/activationToken`` 一致，重复 activate 即失效）；
/// 2. 该 payload 仍属于当前 Rust 句柄（``handleIdentity`` 与当前 bridge 一致）；
/// 3. 引擎 generation 与协调器基线一致（否则视为过期，丢弃）；
/// 4. candidate / layout revision 与协调器本地一致（否则 slice / 几何已失效）；
/// 5. ``absoluteIndex`` 确实来自按下时面板的可见 absoluteIndices（防御 race：
///    点下时可见、抬起前已被别的路径挪走的索引也按「不在可见集合」丢弃）。
///
/// 任意一条不满足都按 stale 拒绝：消费但不写文档、不重放。
/// T8 提供载荷与可见集合绑定；原子选择及完整客户端身份校验由 T9 收口。
///
/// 该类型**只在 Swift 内部**流转（不跨 FFI、不进 `LxEvent`）；`Sendable` 是为了让
/// 通知 → 协调器的跨隔离域跳转不需要额外的 `MainActor.assumeIsolated`。
public struct CandidateSelectionPayload: Equatable, Sendable {
    /// 当前会话序号（每次 `IMKInputController.activateServer` 递增）。
    public let activation: UInt64
    /// Rust 句柄稳定身份（`ObjectIdentifier(RustHostBridge).hashValue` 截断）；
    /// 桥被销毁并重建后变化，载荷自动失效。
    public let handleIdentity: UInt64
    /// 引擎 generation（按下瞬间的 `FrameSnapshot.generation`）。
    public let generation: UInt64
    /// 协调器本地 candidate revision（按下瞬间的最新一次写）。
    public let candidateRevision: UInt64
    /// 协调器本地 layout revision（按下瞬间的最新一次写）。
    public let layoutRevision: UInt64
    /// 选中的**绝对**候选下标（按下时面板可见集合中的某一项）。
    public let absoluteIndex: UInt32

    public init(
        activation: UInt64,
        handleIdentity: UInt64,
        generation: UInt64,
        candidateRevision: UInt64,
        layoutRevision: UInt64,
        absoluteIndex: UInt32
    ) {
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.absoluteIndex = absoluteIndex
    }
}

/// 一次面板**显示**时持有的可见快照（Task 8）。
///
/// 是 `mouseDown` / AX press / 键盘快捷键按下时共同读取的「同帧可见状态」；
/// 任何按下路径都必须从同一 `visible` 派生 ``CandidateSelectionPayload``，跨帧
/// 借用或事后构造均按 stale 拒绝。
///
/// 该快照由控制器构造，交给面板在主线程 `show(...)` 时存入
/// `visibleSnapshot`；之后所有按下路径从该字段读取——保证「键盘按 1 与面板
/// 点选看到的可见集完全一致」。
public struct VisibleCandidateSnapshot: Equatable, Sendable {
    public let activation: UInt64
    public let handleIdentity: UInt64
    public let generation: UInt64
    public let candidateRevision: UInt64
    public let layoutRevision: UInt64
    /// 当帧可见候选的**绝对**下标集合（已去重、保持显示顺序）。
    public let absoluteIndices: [UInt32]
    /// 当帧高亮候选的**绝对**下标（无候选或未高亮时为 0）。
    public let highlight: UInt32
    /// 横排按实际绘制行分组；竖排用一个组表示当前九项页。
    /// nil 仅供旧调用方使用单一可见页，正式面板会绑定实际布局。
    public let numberedRows: [[UInt32]]?

    public init(
        activation: UInt64,
        handleIdentity: UInt64,
        generation: UInt64,
        candidateRevision: UInt64,
        layoutRevision: UInt64,
        absoluteIndices: [UInt32],
        highlight: UInt32,
        numberedRows: [[UInt32]]? = nil
    ) {
        self.activation = activation
        self.handleIdentity = handleIdentity
        self.generation = generation
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.absoluteIndices = absoluteIndices
        self.highlight = highlight
        self.numberedRows = numberedRows
    }
}

extension VisibleCandidateSnapshot {
    /// 该下标是否属于本次可见集合（按下路径的合法性检查）。
    public func contains(absoluteIndex: UInt32) -> Bool {
        absoluteIndices.contains(absoluteIndex)
    }

    /// 从可见集合派生 ``CandidateSelectionPayload``（按下瞬间的固定快照）。
    ///
    /// 仅当 `absoluteIndex ∈ visible.absoluteIndices` 时才生成；不在可见集合
    /// 的下标（按下面板已挪走、跨帧延迟抬起、AX 越界）按 stale 拒绝，
    /// 返回 `nil`。Space 等「选中当前高亮」路径用 ``payload(forHighlight:)``，
    /// 等价于 `payload(forAbsolute: highlight)`。
    public func payload(forAbsolute absoluteIndex: UInt32) -> CandidateSelectionPayload? {
        guard contains(absoluteIndex: absoluteIndex) else { return nil }
        return CandidateSelectionPayload(
            activation: activation,
            handleIdentity: handleIdentity,
            generation: generation,
            candidateRevision: candidateRevision,
            layoutRevision: layoutRevision,
            absoluteIndex: absoluteIndex
        )
    }

    /// 用实际绘制行补齐数字键语义，保持原可见集合与身份不变。
    public func bindingNumberedRows(_ rows: [[UInt32]]) -> VisibleCandidateSnapshot {
        VisibleCandidateSnapshot(activation: activation, handleIdentity: handleIdentity,
            generation: generation, candidateRevision: candidateRevision, layoutRevision: layoutRevision,
            absoluteIndices: absoluteIndices, highlight: highlight, numberedRows: rows)
    }

    /// slot 0..<9 只选高亮所在横排行（竖排当前页）；不足 k 项返回 nil，绝不跨行。
    public func payload(forSlot slot: UInt8) -> CandidateSelectionPayload? {
        let rows = numberedRows ?? [absoluteIndices]
        guard slot < 9, rows.flatMap({ $0 }) == absoluteIndices,
              numberedRows == nil || rows.allSatisfy({ !$0.isEmpty && $0.count <= 9 }),
              let row = rows.first(where: { $0.contains(highlight) }), Int(slot) < row.count else { return nil }
        return payload(forAbsolute: row[Int(slot)])
    }

    /// 数字键不存在对应候选时仍消费，但不调用上屏管线。
    public func selectSlot(_ slot: UInt8, select: (CandidateSelectionPayload) -> Bool) -> Bool {
        guard let payload = payload(forSlot: slot) else { return true }
        return select(payload)
    }

    /// 高亮行（可见集合中等于 `highlight` 的项）派生的 payload；高亮不在可见集合
    /// （即本帧无可高亮项）⇒ `nil`。
    public func payload(forHighlight highlight: UInt32) -> CandidateSelectionPayload? {
        guard contains(absoluteIndex: highlight) else { return nil }
        return payload(forAbsolute: highlight)
    }
}
