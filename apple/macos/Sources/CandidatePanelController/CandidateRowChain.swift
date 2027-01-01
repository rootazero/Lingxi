import CoreGraphics

/// 候选行打包模式（Task 4）。
public enum CandidateRowPacking: Equatable, Sendable {
    /// 收起态贪心打包：从左到右累加，超宽则换行。
    case greedy
    /// 横排本地词。只有首行按实测宽度装箱，展开后其余各行复用它的列。
    case local(limit: Int, expanded: Bool, rows: Int = CandidateLayoutEngine.expandedRows, anchor: UInt32 = 0)
    /// 第零项为独立新增首选。其后的本地项仍按原上限和可用宽度装箱。
    case promoted(limit: Int)

    public var expandedRowLimit: Int {
        if case let .local(_, _, rows, _) = self { return min(max(rows, 1), CandidateLayoutEngine.expandedRows) }
        return CandidateLayoutEngine.expandedRows
    }

    /// 独立 span 网格：每项占据 ceil(width/columnWidth) 列，钳 1…columns。
    case spanGrid(columns: Int, columnWidth: Double)
}

/// 一次拥有型候选切片；批次边界不是行边界。
public struct RowBatch: Equatable, Sendable {
    public let start: UInt32
    public let total: UInt32
    public let items: [CandidateLayoutItem]
    public let hasMore: Bool

    public init(start: UInt32, total: UInt32, items: [CandidateLayoutItem], hasMore: Bool) {
        self.start = start
        self.total = total
        self.items = items
        self.hasMore = hasMore
    }
}

/// 前向确认的完整半开行区间，不持有历史候选文本。
public struct ConfirmedCandidateRow: Equatable, Sendable {
    public let start: UInt32
    public let end: UInt32

    public init(start: UInt32, end: UInt32) {
        self.start = start
        self.end = end
    }
}

/// 同一候选/布局 revision 的完整视口；只能由行链构造。
public struct CandidateViewport: Equatable, Sendable {
    public let start: UInt32
    public let highlight: UInt32
    public let rows: [ConfirmedCandidateRow]
    public let items: [CandidateLayoutItem]
    public let candidateRevision: UInt64
    public let layoutRevision: UInt64
    public let availableWidth: Double
    public let spacing: Double
    public let columnFrames: [CGRect]
    public let packing: CandidateRowPacking

    init(start: UInt32, highlight: UInt32, rows: [ConfirmedCandidateRow], items: [CandidateLayoutItem],
         candidateRevision: UInt64, layoutRevision: UInt64, availableWidth: Double, spacing: Double,
         packing: CandidateRowPacking = .greedy, columnFrames: [CGRect] = []) {
        self.columnFrames = columnFrames
        self.start = start
        self.highlight = highlight
        self.rows = rows
        self.items = items
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.availableWidth = availableWidth
        self.spacing = spacing
        self.packing = packing
    }

    public var hasAdditionalPromotion: Bool {
        if case .promoted = packing { return start == 0 }
        return false
    }

    public func withHighlight(_ highlight: UInt32) -> CandidateViewport? {
        guard rows.contains(where: { $0.start <= highlight && highlight < $0.end }) else { return nil }
        return CandidateViewport(start: start, highlight: highlight, rows: rows, items: items,
            candidateRevision: candidateRevision, layoutRevision: layoutRevision,
            availableWidth: availableWidth, spacing: spacing, packing: packing, columnFrames: columnFrames)
    }
}

public enum CandidateRowChainError: Error, Equatable, Sendable {
    case invalidBatch
    case invalidMetrics
}

/// 从零顺序消费切片的前向行链（导航 spec §5.1）。
///
/// 未完成行只在 lookahead、45 项容量或真实表尾时确认。lookahead 随即成为
/// 下一行首，已经读取的项永不再 query；历史只保存边界，文本最多保留最近
/// 45 项与未完成行。旧锚点的文本由调用方重新取得 exact slice 后提供。
public struct CandidateRowChain: Equatable, Sendable {
    public let candidateRevision: UInt64
    public let layoutRevision: UInt64
    public let availableWidth: Double
    public let spacing: Double
    public let packing: CandidateRowPacking
    public private(set) var nextUnread: UInt32 = 0

    private var columnFrames: [CGRect] = []
    private var rowCapacity: Int {
        switch packing {
        case let .local(limit, expanded, _, _):
            if expanded && !columnFrames.isEmpty { return columnFrames.count }
            return max(1, min(limit, CandidateLayoutEngine.maximumLocalColumns))
        case let .promoted(limit):
            return max(1, min(limit, CandidateLayoutEngine.maximumLocalColumns)) + promotionCount
        default: return CandidateLayoutEngine.maximumCandidatesPerRow
        }
    }
    private var promotionCount: Int {
        if case .promoted = packing, unfinished.first?.absoluteIndex == 0 { return 1 }
        return 0
    }
    private var total: UInt32?
    private var confirmed: [ConfirmedCandidateRow] = []
    private var unfinished: [CandidateLayoutItem] = []
    private var unfinishedWidth: Double = 0
    private var recentItems: [CandidateLayoutItem] = []

    public init(candidateRevision: UInt64, layoutRevision: UInt64, availableWidth: Double, spacing: Double, packing: CandidateRowPacking = .greedy) {
        self.candidateRevision = candidateRevision
        self.layoutRevision = layoutRevision
        self.availableWidth = availableWidth
        self.spacing = spacing
        self.packing = packing
    }

    /// 文本保留量的保守计数（含 recent 与 unfinished 的重叠）。
    public var retainedItemCount: Int { recentItems.count + unfinished.count }

    /// 校验全部完成后才修改状态，任何拒绝都保留原行链。
    public mutating func append(_ batch: RowBatch) throws {
        guard availableWidth.isFinite, availableWidth > 0, spacing.isFinite, spacing >= 0 else {
            throw CandidateRowChainError.invalidMetrics
        }
        let end = UInt64(batch.start) + UInt64(batch.items.count)
        guard batch.start == nextUnread,
              total == nil || total == batch.total,
              batch.items.count <= CandidateLayoutEngine.maximumCandidateWindow,
              end <= UInt64(batch.total),
              batch.hasMore == (end < UInt64(batch.total)),
              !batch.items.isEmpty || end == UInt64(batch.total),
              batch.items.enumerated().allSatisfy({ offset, item in
                  UInt64(item.absoluteIndex) == UInt64(batch.start) + UInt64(offset)
                      && item.width.isFinite && item.width >= 0
              }) else {
            throw CandidateRowChainError.invalidBatch
        }

        total = batch.total
        for item in batch.items {
            let shouldStartNewRow: Bool
            switch packing {
            case .local(_, true, _, _) where !columnFrames.isEmpty:
                shouldStartNewRow = false
            case .greedy, .local, .promoted:
                shouldStartNewRow = CandidateLayoutEngine.startsNewHorizontalRow(
                    count: unfinished.count - promotionCount, width: unfinishedWidth, itemWidth: item.width,
                    availableWidth: availableWidth, spacing: spacing
                )
            case .spanGrid(let columns, let columnWidth):
                let currentSpan = unfinished.reduce(0) { total, item in
                    total + CandidateGridPacking.span(itemWidth: item.width, columnWidth: columnWidth, columns: columns)
                }
                let itemSpan = CandidateGridPacking.span(itemWidth: item.width, columnWidth: columnWidth, columns: columns)
                shouldStartNewRow = !unfinished.isEmpty && (currentSpan + itemSpan > columns)
            }

            if shouldStartNewRow {
                // 此项是 lookahead，确认前一行后保留为新行首，不丢弃/不重复读取。
                confirmUnfinished(end: item.absoluteIndex)
            }
            unfinishedWidth = unfinished.count == promotionCount ? item.width : unfinishedWidth + spacing + item.width
            unfinished.append(item)
            nextUnread = item.absoluteIndex + 1 // 已证明 index < total <= UInt32.max。
            if unfinished.count == rowCapacity {
                confirmUnfinished(end: nextUnread)
            }
        }
        if !batch.hasMore { confirmUnfinished(end: nextUnread) }
        recentItems = Array((recentItems + batch.items).suffix(CandidateLayoutEngine.maximumCandidateWindow))
    }

    public func row(containing index: UInt32) -> ConfirmedCandidateRow? {
        guard let position = rowPosition(containing: index) else { return nil }
        return confirmed[position]
    }

    /// 确认行集合（Task 8）：按构造顺序返回所有已确认的行区间。供协调器计算
    /// 当前行下标、目标行下标，**不**用于绘制（绘制走 `viewport`）。
    public var confirmedRows: [ConfirmedCandidateRow] { confirmed }

    public func viewport(start: UInt32, highlight: UInt32, expanded: Bool) -> CandidateViewport? {
        guard let offset = recentItems.firstIndex(where: { $0.absoluteIndex == start }) else { return nil }
        return viewport(start: start, highlight: highlight, expanded: expanded, items: Array(recentItems[offset...]))
    }

    /// 历史锚点可通过重新拥有的 exact 切片恢复；不反向装箱、不回拉尾部。
    public func viewport(start: UInt32, highlight: UInt32, expanded: Bool,
                         items: [CandidateLayoutItem]) -> CandidateViewport? {
        guard let position = rowPosition(containing: start), confirmed[position].start == start,
              !items.isEmpty, items.count <= CandidateLayoutEngine.maximumCandidateWindow,
              items.enumerated().allSatisfy({ offset, item in
                  UInt64(item.absoluteIndex) == UInt64(start) + UInt64(offset)
                      && item.width.isFinite && item.width >= 0
              }) else { return nil }

        let rowLimit = expanded ? packing.expandedRowLimit : CandidateLayoutEngine.collapsedRows
        var rows: [ConfirmedCandidateRow] = []
        var count = 0
        for row in confirmed[position...].prefix(rowLimit) {
            let width = Int(row.end - row.start)
            let nextCount = count + width
            guard nextCount <= CandidateLayoutEngine.maximumCandidateWindow else { break }
            if nextCount > items.count {
                // 已发布帧可能短于一整行：`set_view` 同 tuple 不激活精确 view 时，
                // FFI 只发布 `min(page_size, 45)` 项，而链的行边界是在 45 项批次上
                // 测出来的。此时按已发布条数裁短末行，保持「帧内容 = 可见集合」；
                // 直接整体失败会让候选多于 page_size 的输入（如单字母前缀）丢面板。
                let clipped = items.count - count
                guard clipped > 0 else { break }
                rows.append(ConfirmedCandidateRow(start: row.start, end: row.start + UInt32(clipped)))
                count = items.count
                break
            }
            rows.append(row)
            count = nextCount
        }
        guard let last = rows.last, highlight >= start, highlight < last.end else { return nil }
        let visible = Array(items.prefix(count))
        // 重取文本也必须遵守同一测绘输入，不能用旧边界隐藏一次新的换行。
        let packed: [[UInt32]]
        switch packing {
        case .local(_, true, _, _):
            guard !columnFrames.isEmpty else { return nil }
            // 锚点之前的第零行可能不足整行，之后每行都从本列界的第一列开始。
            var offset = 0
            packed = rows.map { row in
                let count = min(Int(row.end - row.start), columnFrames.count)
                defer { offset += count }
                return visible.dropFirst(offset).prefix(count).map(\.absoluteIndex)
            }
        case .promoted where start == 0:
            let local = CandidateLayoutEngine.horizontalRows(items: Array(visible.dropFirst()),
                availableWidth: availableWidth, rowLimit: 1, spacing: spacing)
            packed = [[0] + (local.first ?? [])]
        case .greedy, .local, .promoted:
            packed = CandidateLayoutEngine.horizontalRows(
                items: visible, availableWidth: availableWidth, rowLimit: rowLimit, spacing: spacing
            )
        case .spanGrid(let columns, let columnWidth):
            let spanRows = CandidateGridPacking.rows(visible, columns: columns, columnWidth: columnWidth)
            packed = spanRows.map { row in row.map { $0.absoluteIndex } }
        }
        guard packed == rows.map({ Array($0.start..<$0.end) }) else { return nil }
        let frames: [CGRect]
        if case .promoted = packing, start == 0 {
            frames = CandidateLayoutEngine.columnFrames(items: Array(visible.dropFirst()), availableWidth: availableWidth, spacing: spacing)
        } else if case .local(_, false, _, _) = packing {
            frames = CandidateLayoutEngine.columnFrames(items: visible, availableWidth: availableWidth, spacing: spacing)
        } else {
            frames = columnFrames
        }
        return CandidateViewport(start: start, highlight: highlight, rows: rows, items: visible,
                                 candidateRevision: candidateRevision, layoutRevision: layoutRevision,
                                 availableWidth: availableWidth, spacing: spacing, packing: packing, columnFrames: frames)
    }

    private mutating func confirmUnfinished(end: UInt32) {
        guard let first = unfinished.first else { return }
        if columnFrames.isEmpty, case let .local(_, true, _, requested) = packing {
            let anchor = requested < (total ?? 0) ? requested : 0
            if first.absoluteIndex <= anchor && anchor < end {
                columnFrames = CandidateLayoutEngine.columnFrames(items: unfinished, availableWidth: availableWidth, spacing: spacing)
                // 从当前纯本地行向前反推边界，无需保留历史文本；首个不满行留在表头。
                let columns = UInt32(columnFrames.count)
                confirmed.removeAll(keepingCapacity: true)
                var start: UInt32 = 0
                while start < first.absoluteIndex {
                    let remainder = (first.absoluteIndex - start) % columns
                    let next = start + (remainder == 0 ? columns : remainder)
                    confirmed.append(ConfirmedCandidateRow(start: start, end: next))
                    start = next
                }
            }
        }
        confirmed.append(ConfirmedCandidateRow(start: first.absoluteIndex, end: end))
        unfinished.removeAll(keepingCapacity: true)
        unfinishedWidth = 0
    }

    /// 元数据二分查询：旧行查询不需要重扫候选文本。
    private func rowPosition(containing index: UInt32) -> Int? {
        var lower = 0
        var upper = confirmed.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            let row = confirmed[middle]
            if index < row.start { upper = middle }
            else if index >= row.end { lower = middle + 1 }
            else { return middle }
        }
        return nil
    }
}
