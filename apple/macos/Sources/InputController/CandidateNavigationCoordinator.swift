import CandidatePanelController
import Foundation
import HostSupport
import RustHostBridge

/// 协调器错误（Task 8）。
///
/// 抛出后调用方按边界 stale 处理：**消费按键、不写文档、不重放**。
public enum CandidateNavigationError: Error, Equatable, Sendable {
    /// 传入的 `VisibleCandidateSnapshot` 与协调器本地 revision 不一致：
    /// 切片已重新生成、布局已改变、引擎 generation 已推进、激活句柄已切换。
    case staleSnapshot
    /// 协调器未先 ``CandidateNavigationCoordinator/configure(availableWidth:spacing:)``
    /// 配置几何就接受导航调用。
    case unavailableLayout
    /// Rust 切片返回值非法（批次边界越界、items 空但 hasMore、metrics 失效等）。
    /// 内部按 `CandidateRowChainError` / `CandidateSliceSnapshot` 校验推导。
    case invalidSlice
}

/// 一次导航 / reconcile 的最终输出（Task 8）。
///
/// `frame` 是 Rust 在 `setView` 时返回的视图帧（含 `windowStart` / `highlight` /
/// 可见 candidates）——T9 接收这一帧做一次完整显示接受；它**不是**协调器内部
/// `query` / `navigate` 的中间帧。
///
/// `viewport` 是 `CandidateRowChain` 推出的横排几何快照（行区间 + 行内
/// `CandidateLayoutItem`），与 `frame` 共用同一 candidate / layout revision；
/// 横排绘制用它，**不**再自行重排 prefix。
public struct CandidateNavigationResult: Equatable, Sendable {
    public let frame: FrameSnapshot
    public let viewport: CandidateViewport

    public init(frame: FrameSnapshot, viewport: CandidateViewport) {
        self.frame = frame
        self.viewport = viewport
    }
}

/// 不修改宿主的导航计划；typed V2 事务在 MainActor 消费此纯值。
public struct CandidateNavigationPlan: Equatable, Sendable {
    public let start: UInt32
    public let highlight: UInt32

    public init(start: UInt32, highlight: UInt32) {
        self.start = start
        self.highlight = highlight
    }
}

/// 横排候选导航协调器（Task 8）。
///
/// ## 职责
/// - 维护本地 `candidateRevision` / `layoutRevision`：调用方负责在切片失效
///   （Rust 重新生成候选）与布局失效（字体 / 字号 / 面板宽度 / 方向变化）时
///   分别 ``invalidateCandidates()`` / ``invalidateLayout()``；协调器**只**递增
///   与清链，不主动探测 Rust。
/// - 维护 ``CandidateRowChain``（T6）：用 Rust T7 切片喂入链，链自行按行边界
///   确认；协调器不重做横向分行。
/// - 提供 ``navigate(delta:snapshot:expanded:measure:)`` 与
///   ``reconcile(highlight:snapshot:expanded:measure:)`` 两个公开入口；
///   顶 / 底边界返回 nil，stale 抛错；调用方均按「消费但无客户端写入」处理。
/// - `setView(start:rowStart,highlight:rowStart)` 严格**不做 45 对齐**：Rust
///   按窗口语义返回帧；面板绘制使用 Rust 返回的 `windowStart`，不再额外拉回 45。
///
/// ## 队列
/// 全部方法在 ``RustHostBridge`` 的 D1 队列上串行执行；不在队上的调用者须经
/// `hostContext.sync` 包裹。`measure` 闭包 `@Sendable`，**禁止**捕获 `@MainActor`
/// 的面板 / 主题 / `NSFont`（spec §4）；按 CoreText 纯值函数（如
/// ``StableNumberMetrics/cellWidth(text:fontPostScriptName:fontSize:numberMetrics:)``）
/// 现场构造。
///
/// ## 边界处理
/// - 顶行 / 底行返回 nil，调用方消费按键；`lastResult` 不变、不写文档。
/// - `reconcile` 收起且高亮在当前视口首项 → 重用最终帧，不调 `setView`。
/// - 配置前调用 → 抛 ``CandidateNavigationError/unavailableLayout``。
/// - 任何 revision / generation 不匹配 → 抛 ``CandidateNavigationError/staleSnapshot``。
public final class CandidateNavigationCoordinator: @unchecked Sendable {
    /// Rust 句柄稳定身份（`ObjectIdentifier(bridge).hashValue` 截断为 `UInt64`）。
    public let handleIdentity: UInt64
    /// 当前激活令牌（`ClientSession.activationToken`；`InputController` 在每次 `activateServer` 后 ``setActivation``）。
    private var activation: UInt64 = 0

    private let bridge: RustHostBridge

    /// 最近一次 `setView` 之后的 revision 快照（用于 reconcile 比对）。
    private var currentGeneration: UInt64?

    /// candidate / layout revision：分别经 ``invalidateCandidates()`` /
    /// ``invalidateLayout()`` 递增；初始 0，与本协调器生命周期相同。
    public private(set) var candidateRevision: UInt64 = 0
    public private(set) var layoutRevision: UInt64 = 0

    /// 最近一次导航 / reconcile 的结果；``hide()`` 清空。
    public private(set) var lastResult: CandidateNavigationResult?

    /// 是否已经配置过几何（首次 ``configure(availableWidth:spacing:)`` 之前不可导航）。
    private var configured = false
    private var availableWidth: Double = 0
    private var spacing: Double = 0
    /// 行边界打包模式：收起贪心、展开 span 网格（2026-10-13）；变化即布局失效。
    private var packing: CandidateRowPacking = .greedy
    /// 已观察到的 Rust 全表 total（由 query bootstrap 注入）；`nil` 表示尚未
    /// bootstrap；mutation 一律清空（hide / invalidateCandidates / invalidateLayout）。
    private var observedTotal: UInt32?
    public var total: UInt32? { observedTotal }
    /// 同 ``CandidateRowChain``：从 `nextUnread` 起追加 batch，链自行确认行边界。
    private var chain: CandidateRowChain

    /// 创建协调器；**必须**在首次导航前 ``configure(availableWidth:spacing:)``。
    public init(bridge: RustHostBridge) {
        self.bridge = bridge
        self.handleIdentity = Self.computeHandleIdentity(for: bridge)
        self.chain = CandidateRowChain(
            candidateRevision: 0,
            layoutRevision: 0,
            availableWidth: 0,
            spacing: 0
        )
    }

    /// `InputController` 在 `activateServer` 时调用，更新会话序号。
    /// `activation` 改变后所有 `VisibleCandidateSnapshot` 一律 stale。
    public func setActivation(_ value: UInt64) {
        if activation != value { invalidateCandidates() }
        activation = value
    }

    /// 当前会话序号（用于 `VisibleCandidateSnapshot` 一致性比对）。
    public var currentActivation: UInt64 { activation }

    /// 配置或重配横排几何。
    ///
    /// 首次调用必须先发生于任何 `navigate` / `reconcile`；后续调用表示布局输入
    /// 改变（字体 / 字号 / 面板宽度 / 方向 / 收展 packing 变化），内部
    /// ``invalidateLayout()`` 清链 + 递增 revision + 用新几何重建。
    public func configure(availableWidth: Double, spacing: Double, packing: CandidateRowPacking = .greedy) throws {
        guard availableWidth.isFinite, availableWidth > 0,
              spacing.isFinite, spacing >= 0 else {
            throw CandidateNavigationError.unavailableLayout
        }
        if case let .spanGrid(columns, columnWidth) = packing {
            guard columns > 0, columnWidth.isFinite, columnWidth > 0 else {
                throw CandidateNavigationError.unavailableLayout
            }
        }
        if configured
            && availableWidth == self.availableWidth
            && spacing == self.spacing
            && packing == self.packing {
            return
        }
        let wasConfigured = configured
        self.availableWidth = availableWidth
        self.spacing = spacing
        self.packing = packing
        if wasConfigured {
            invalidateLayout()
        } else {
            // 首次：保留 revision 0/0；chain 仅装入几何（仍空）。
            chain = CandidateRowChain(
                candidateRevision: candidateRevision,
                layoutRevision: layoutRevision,
                availableWidth: availableWidth,
                spacing: spacing,
                packing: packing
            )
            configured = true
        }
    }

    /// 宿主侧展开 / 收起只改变行打包，不改变候选身份。
    ///
    /// 这种变化必须清掉按旧 packing 建立的行链，否则第一次展开 reconcile
    /// 仍可能复用收起态的单行 viewport。候选 / 布局 revision 保持不变，
    /// 让同一 publication 的既有选择 payload 继续有效。
    public func reconfigureHostPacking(
        availableWidth: Double,
        spacing: Double,
        packing: CandidateRowPacking
    ) throws {
        guard availableWidth.isFinite, availableWidth > 0,
              spacing.isFinite, spacing >= 0 else {
            throw CandidateNavigationError.unavailableLayout
        }
        if case let .spanGrid(columns, columnWidth) = packing {
            guard columns > 0, columnWidth.isFinite, columnWidth > 0 else {
                throw CandidateNavigationError.unavailableLayout
            }
        }
        guard configured else {
            try configure(availableWidth: availableWidth, spacing: spacing, packing: packing)
            return
        }
        guard availableWidth == self.availableWidth, spacing == self.spacing else {
            try configure(availableWidth: availableWidth, spacing: spacing, packing: packing)
            return
        }
        guard packing != self.packing else { return }
        self.packing = packing
        lastResult = nil
        currentGeneration = nil
        observedTotal = nil
        chain = CandidateRowChain(
            candidateRevision: candidateRevision,
            layoutRevision: layoutRevision,
            availableWidth: availableWidth,
            spacing: spacing,
            packing: packing
        )
    }

    /// 候选切片失效（Rust 重新生成了候选）→ 递增 `candidateRevision` 并清链。
    /// 旧可见结果同时失效，不能跨 revision 复用。
    public func invalidateCandidates() {
        candidateRevision &+= 1
        lastResult = nil
        currentGeneration = nil
        observedTotal = nil
        chain = CandidateRowChain(
            candidateRevision: candidateRevision,
            layoutRevision: layoutRevision,
            availableWidth: availableWidth,
            spacing: spacing,
            packing: packing
        )
    }

    /// 布局失效（font / size / panel width / 方向变化）→ 递增 `layoutRevision` 并清链。
    public func invalidateLayout() {
        layoutRevision &+= 1
        lastResult = nil
        currentGeneration = nil
        observedTotal = nil
        chain = CandidateRowChain(
            candidateRevision: candidateRevision,
            layoutRevision: layoutRevision,
            availableWidth: availableWidth,
            spacing: spacing,
            packing: packing
        )
    }

    /// 面板隐藏使选择快照与行链同时失效。
    public func hide() {
        invalidateCandidates()
    }

    /// 逐项/旧页导航推进 Rust generation，候选未变，保留行链。
    public func rebase(generation: UInt64) {
        currentGeneration = generation
        lastResult = nil
    }

    /// 横排导航：`delta == +1` 推进到下一行首，`-1` 回退到上一行首。
    ///
    /// 顶 / 底边界返回 nil，过期快照抛 staleSnapshot；调用方消费但不写客户端。
    ///
    /// - Returns: 新一行首对应的 `setView` 结果 + 派生的 viewport；顶/底边界 ⇒ `nil`。
    /// - Throws: ``CandidateNavigationError`` 任一子类。
    public func navigate(
        delta: Int16,
        snapshot: VisibleCandidateSnapshot,
        expanded: Bool,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> CandidateNavigationResult? {
        guard let plan = try planNavigation(delta: delta, snapshot: snapshot, expanded: expanded, measure: measure) else { return nil }
        return try setViewAndBuild(start: plan.start, highlight: plan.highlight,
            generation: snapshot.generation, expanded: expanded, measure: measure)
    }

    public func planNavigation(
        delta: Int16,
        snapshot: VisibleCandidateSnapshot,
        expanded: Bool,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> CandidateNavigationPlan? {
        try validateConfigured()
        try validateSnapshot(snapshot)

        let generation = snapshot.generation

        // bootstrap total：从未观测过 → query nextUnread 处一片拿 total。
        if observedTotal == nil {
            try bootstrapTotal(generation: generation, measure: measure)
        }

        // 把链喂到能覆盖当前 highlight 所在的行；并计算当前行索引。
        let currentRowIndex = try ensureChainCovers(
            highlight: snapshot.highlight,
            generation: generation,
            measure: measure
        )
        guard currentRowIndex >= 0 else { return nil }

        guard delta != 0 else {
            // delta == 0 不会由键盘产生，但作为防御：等价 reconcile。
            return try planReconcile(
                highlight: snapshot.highlight,
                snapshot: snapshot,
                expanded: expanded,
                measure: measure
            )
        }

        let targetIndex = currentRowIndex &+ Int(delta)
        // 顶界：delta == -1 且已在第一行 → 边界消费，不调 setView。
        if targetIndex < 0 {
            return nil
        }

        // 底界：尝试把链喂到包含 target 的行；链已无更多数据（batch hasMore == false 且
        // nextUnread == total）⇒ 边界消费，不调 setView。
        let confirmedCount = chain.confirmedRows.count
        if targetIndex >= confirmedCount {
            let extended = try extendChainForward(generation: generation, measure: measure)
            if !extended {
                // 链已无更多 batch 可读，确实在最后一行 ⇒ 边界消费。
                return nil
            }
        }
        // 再次检查：链扩展后若仍不足 ⇒ 边界消费。
        guard targetIndex < chain.confirmedRows.count else { return nil }

        let targetRow = chain.confirmedRows[targetIndex]
        var startRowIndex = targetIndex
        if expanded,
           let current = lastResult,
           current.frame.generation == snapshot.generation,
           current.frame.highlight == snapshot.highlight,
           current.viewport.items.first?.absoluteIndex == snapshot.absoluteIndices.first,
           let currentFirst = current.viewport.rows.first,
           let currentStartIndex = chain.confirmedRows.firstIndex(where: { $0.start == currentFirst.start }) {
            let currentEndIndex = currentStartIndex + current.viewport.rows.count
            if targetIndex >= currentStartIndex && targetIndex < currentEndIndex {
                // The target remains inside the visible five-row window. Move only
                // the highlight so the existing rows keep their screen positions.
                startRowIndex = currentStartIndex
            } else if delta > 0 {
                // Once the target passes the last visible row, keep it on the
                // bottom row and advance the window by one row. The max also
                // preserves the current row as the first expanded navigation
                // step after a collapsed viewport was opened.
                startRowIndex = max(currentStartIndex,
                                    targetIndex - CandidateLayoutEngine.expandedRows + 1)
            } else {
                // Moving above the first visible row keeps the target on the
                // top row until the first candidate row is reached.
                startRowIndex = targetIndex
            }
        }
        let startRow = chain.confirmedRows[startRowIndex]
        try prepareRows(start: startRow.start, generation: generation, expanded: expanded, measure: measure)
        return CandidateNavigationPlan(start: startRow.start, highlight: targetRow.start)
    }

    /// 确保指定高亮可见。展开时保留仍包含高亮的视口；否则以高亮所在行起始。
    /// 收起且高亮已是视口首项时，可以复用上一帧而不调 `setView`。
    ///
    /// - Returns: 含 highlight 的 viewport；highlight 不在已知链中但也无更多可读 ⇒ `nil`。
    /// - Throws: ``CandidateNavigationError`` 任一子类。
    public func reconcile(
        highlight: UInt32,
        snapshot: VisibleCandidateSnapshot,
        expanded: Bool,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> CandidateNavigationResult? {
        try validateConfigured()
        try validateSnapshot(snapshot)
        let generation = snapshot.generation

        if observedTotal == nil {
            // A row is confirmed at nine items even if no earlier width break occurs.
            let limit = !expanded && highlight == 0
                ? CandidateLayoutEngine.maximumCandidatesPerRow
                : CandidateLayoutEngine.maximumCandidateWindow
            try bootstrapTotal(generation: generation, limit: limit, measure: measure)
        }

        // 收起且高亮已在首行首项时重用最终帧；展开要先补齐所需整行。
        if !expanded, let last = lastResult,
           last.viewport.start == highlight,
           last.viewport.rows.contains(where: { $0.start <= highlight && highlight < $0.end }) {
            // 同 view，无需 setView；用 last.frame 重建 viewport（保证 frame 与 viewport
            // 在同一 generation / revision 下同步）。
            let frame = last.frame
            let items = try buildLayoutItems(items: frame.candidates, start: frame.windowStart,
                                             limit: CandidateLayoutEngine.maximumCandidatesPerRow, measure: measure)
            guard let viewport = chain.viewport(
                start: frame.windowStart,
                highlight: frame.highlight,
                expanded: expanded,
                items: items
            ) else {
                throw CandidateNavigationError.invalidSlice
            }
            let result = CandidateNavigationResult(frame: frame, viewport: viewport)
            lastResult = result
            return result
        }

        guard let plan = try planReconcile(highlight: highlight, snapshot: snapshot, expanded: expanded, measure: measure) else { return nil }
        return try setViewAndBuild(start: plan.start, highlight: plan.highlight,
            generation: generation, expanded: expanded, measure: measure)
    }

    public func planReconcile(
        highlight: UInt32,
        snapshot: VisibleCandidateSnapshot,
        expanded: Bool,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> CandidateNavigationPlan? {
        try validateConfigured()
        try validateSnapshot(snapshot)
        let generation = snapshot.generation
        if observedTotal == nil { try bootstrapTotal(generation: generation, measure: measure) }
        let currentRowIndex = try ensureChainCovers(highlight: highlight, generation: generation, measure: measure)

        guard chain.confirmedRows.indices.contains(currentRowIndex) else { return nil }
        let start: UInt32
        if expanded, let current = lastResult, current.frame.generation == generation,
           current.viewport.rows.contains(where: { $0.start <= highlight && highlight < $0.end }) {
            // A redisplay must not undo the stable viewport chosen by row navigation.
            start = current.viewport.start
        } else {
            start = chain.confirmedRows[currentRowIndex].start
        }

        try prepareRows(start: start, generation: generation, expanded: expanded, measure: measure)
        return CandidateNavigationPlan(start: start, highlight: highlight)
    }

    // MARK: - 内部

    private func validateConfigured() throws {
        guard configured else { throw CandidateNavigationError.unavailableLayout }
    }

    private func validateSnapshot(_ snapshot: VisibleCandidateSnapshot) throws {
        guard snapshot.candidateRevision == candidateRevision,
              snapshot.layoutRevision == layoutRevision,
              snapshot.activation == activation,
              snapshot.handleIdentity == handleIdentity,
              currentGeneration == nil || snapshot.generation == currentGeneration else {
            throw CandidateNavigationError.staleSnapshot
        }
    }

    /// 首批同时确认全表 total 与真实测量的行边界。
    private func bootstrapTotal(
        generation: UInt64,
        limit: Int = CandidateLayoutEngine.maximumCandidateWindow,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws {
        try extendChainForward(generation: generation, limit: limit, measure: measure)
        currentGeneration = generation
    }

    /// 把链喂到能覆盖 `highlight` 所在的行。返回 highlight 所在行在 `confirmed`
    /// 中的下标；highlight 不在已知行内且链已耗尽时返回 -1（调用方按边界处理）。
    private func ensureChainCovers(
        highlight: UInt32,
        generation: UInt64,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> Int {
        // 先用已有链快查；命中且 highlight 严格属于该行 ⇒ 直接返回下标。
        if let row = chain.row(containing: highlight),
           let index = chain.confirmedRows.firstIndex(where: { $0.start == row.start && $0.end == row.end }) {
            return index
        }

        // 链尚未到 highlight：逐步 query 并 append，直到 highlight 落进某行或耗尽。
        // 每次非空批次严格推进 nextUnread，不人为截断合法大表。
        while true {
            if let total = observedTotal, chain.nextUnread >= total {
                break
            }
            let extended = try extendChainForward(generation: generation, measure: measure)
            if !extended { break }
            if let row = chain.row(containing: highlight),
               let index = chain.confirmedRows.firstIndex(where: { $0.start == row.start && $0.end == row.end }) {
                return index
            }
        }
        return -1
    }

    /// 从 `nextUnread` 处 query 一片并 append 到链。返回是否实际扩展（hasMore 时
    /// 通常为 true；hasMore == false 且 nextUnread == total 时不应再调用）。
    @discardableResult
    private func extendChainForward(
        generation: UInt64,
        limit: Int = CandidateLayoutEngine.maximumCandidateWindow,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> Bool {
        let start = chain.nextUnread
        if let total = observedTotal, start >= total { return false }
        let slice = try bridge.querySlice(expectedGeneration: generation, start: start, limit: UInt32(limit))
        guard slice.generation == generation else { throw CandidateNavigationError.staleSnapshot }
        guard slice.actualStart == start,
              observedTotal == nil || observedTotal == slice.total else {
            throw CandidateNavigationError.invalidSlice
        }
        // 批次与最终视口使用同一纯值测量，绝不以零宽占位确认行边界。
        let items = try buildLayoutItems(items: slice.items, start: start, measure: measure)
        do {
            try chain.append(RowBatch(start: start, total: slice.total, items: items, hasMore: slice.hasMore))
        } catch {
            throw CandidateNavigationError.invalidSlice
        }
        observedTotal = slice.total
        return chain.nextUnread > start
    }

    /// 调 `setView` 并构建 viewport。链在调 setView 前可能尚未覆盖 start 行——
    /// 这时再扩一次链；如果仍然不够，按 stale 处理（throw）。
    private func setViewAndBuild(
        start: UInt32,
        highlight: UInt32,
        generation: UInt64,
        expanded: Bool,
        measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> CandidateNavigationResult {
        try prepareRows(start: start, generation: generation, expanded: expanded, measure: measure)
        let frame = try bridge.setView(expectedGeneration: generation, start: start, highlight: highlight)
        return try accept(frame: frame, plan: CandidateNavigationPlan(start: start, highlight: highlight),
            expanded: expanded, measure: measure)
    }

    private func prepareRows(start: UInt32, generation: UInt64, expanded: Bool,
                             measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem) throws {
        let position = try ensureChainCovers(highlight: start, generation: generation, measure: measure)
        guard position >= 0 else { throw CandidateNavigationError.invalidSlice }
        let rowLimit = expanded ? CandidateLayoutEngine.expandedRows : 1
        while chain.confirmedRows.count - position < rowLimit,
              Int(chain.nextUnread - start) < CandidateLayoutEngine.maximumCandidateWindow,
              try extendChainForward(generation: generation, measure: measure) {}
    }

    /// 接受 finalize / typed 导航实际返回的帧。只构建视口，永不再次 setView。
    public func accept(frame: FrameSnapshot, plan: CandidateNavigationPlan, expanded: Bool,
                       measure: @Sendable (CandidateItem, UInt32) throws -> CandidateLayoutItem) throws -> CandidateNavigationResult {
        try validateConfigured()
        guard frame.error == nil, frame.windowStart == plan.start, frame.highlight == plan.highlight else {
            throw CandidateNavigationError.invalidSlice
        }
        // A navigation still uses the authoritative Rust frame. Reuse only rows fully
        // covered by the unchanged frame prefix; short ABI frames still need the slice.
        if expanded, let previous = lastResult, previous.viewport.start == plan.start,
           (previous.viewport.rows.count == CandidateLayoutEngine.expandedRows || previous.viewport.rows.last?.end == observedTotal),
           previous.frame.hasMore == frame.hasMore,
           let viewport = previous.viewport.withHighlight(plan.highlight),
           frame.candidates.count >= viewport.items.count,
           previous.frame.candidates.count >= viewport.items.count,
           frame.candidates.prefix(viewport.items.count).elementsEqual(previous.frame.candidates.prefix(viewport.items.count)) {
            let result = CandidateNavigationResult(frame: frame, viewport: viewport)
            currentGeneration = frame.generation
            lastResult = result
            return result
        }
        try prepareRows(start: plan.start, generation: frame.generation, expanded: expanded, measure: measure)
        let sourceItems: [CandidateItem]
        if expanded, frame.hasMore {
            let slice = try bridge.querySlice(
                expectedGeneration: frame.generation,
                start: frame.windowStart,
                limit: UInt32(CandidateLayoutEngine.maximumCandidateWindow))
            guard slice.generation == frame.generation,
                  slice.actualStart == frame.windowStart,
                  !slice.items.isEmpty else {
                throw CandidateNavigationError.invalidSlice
            }
            sourceItems = slice.items
            CandidatePanelDebugTrace.write("[accept.expandedSlice] frameItems=\(frame.candidates.count) queriedItems=\(slice.items.count) total=\(slice.total) start=\(slice.actualStart)")
        } else {
            sourceItems = frame.candidates
        }
        let items = try buildLayoutItems(
            items: sourceItems,
            start: frame.windowStart,
            limit: expanded ? CandidateLayoutEngine.maximumCandidateWindow : CandidateLayoutEngine.maximumCandidatesPerRow,
            measure: measure
        )
        guard let viewport = chain.viewport(
            start: frame.windowStart,
            highlight: frame.highlight,
            expanded: expanded,
            items: items
        ) else {
            throw CandidateNavigationError.invalidSlice
        }
        let result = CandidateNavigationResult(frame: frame, viewport: viewport)
        currentGeneration = frame.generation
        lastResult = result
        return result
    }

    /// 把 Rust 切片 / frame 中的 `CandidateItem` 列表按 `start..<start+count` 派生
    /// `CandidateLayoutItem`。`measure` 闭包用于得到真实 width；闭包注入
    /// absoluteIndex（=start+offset）。
    private func buildLayoutItems(
        items: [CandidateItem],
        start: UInt32,
        limit: Int = CandidateLayoutEngine.maximumCandidateWindow,
        measure: (CandidateItem, UInt32) throws -> CandidateLayoutItem
    ) throws -> [CandidateLayoutItem] {
        guard items.count <= CandidateLayoutEngine.maximumCandidateWindow,
              UInt64(start) + UInt64(items.count) <= UInt64(UInt32.max) else {
            throw CandidateNavigationError.invalidSlice
        }
        return try items.prefix(limit).enumerated().map { offset, item in
            let absolute = start + UInt32(offset)
            let measured = try measure(item, absolute)
            guard measured.width.isFinite, measured.width > 0 else {
                throw CandidateNavigationError.unavailableLayout
            }
            guard measured.absoluteIndex == absolute, measured.text == item.displayText else {
                throw CandidateNavigationError.invalidSlice
            }
            return CandidateLayoutItem(absoluteIndex: absolute, text: measured.text,
                                       width: measured.width, keySpan: item.keySpan)
        }
    }

    /// bridge 身份只在本协调器生命周期内使用，不保证跨进程稳定。
    /// 新控制器 / 句柄的身份与 activation 联合校验由 T9 收口。
    private static func computeHandleIdentity(for bridge: RustHostBridge) -> UInt64 {
        let raw = UInt64(bitPattern: Int64(ObjectIdentifier(bridge).hashValue))
        return raw == 0 ? 1 : raw
    }
}
