import AppKit

/// 主线程提取的测量输入；不持有 NSFont / NSScreen / 面板。
public struct CandidateNavigationMeasurement: Equatable, Sendable {
    public let fontName: String
    public let fontSize: Double
    public let numberMetrics: StableNumberMetrics
    public let availableWidth: Double
    public let spacing: Double
    public let scale: Double
    /// 当前收展对应的行边界打包；变化时宿主必须重配协调器并重建视口。
    public let packing: CandidateRowPacking
    /// 每个 cell 在编号列与正文之间统一预留的星光区域；加在 cellWidth 上，非行间 spacing。
    /// 导航协调器测宽时必须使用同值；默认 0 保持无纠错调用兼容。
    public let textLeading: Double

    public init(fontName: String, fontSize: Double, numberMetrics: StableNumberMetrics,
                availableWidth: Double, spacing: Double, scale: Double,
                packing: CandidateRowPacking, textLeading: Double = 0) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.numberMetrics = numberMetrics
        self.availableWidth = availableWidth
        self.spacing = spacing
        self.scale = scale
        self.packing = packing
        self.textLeading = textLeading
    }
}

extension CandidatePanelController {
    /// 测量 Rust 有界 preview 的真实首页容量，不发布 UI、不登记选择身份、不推进组合。
    ///
    /// 调用方须先在组合入口准备配置，并在 preview 收敛期间冻结布局 revision、配置与收展状态。
    /// 本方法只读取当前几何；`hasCorrections` 来自待测 preview，不借用旧可见帧的 provenance。
    /// 横排只取首行（收展使用同一本地装箱规则）；竖排取生产页窗口。失败返回 nil，不能用表长兜底。
    public func measureV2FirstPage(texts: [String], hasCorrections: Bool) -> UInt32? {
        // DisplayPreviewCandidate 的 wire 边界；必须校验整表，不能让首页以外的非法文本漏过。
        guard !texts.isEmpty, texts.count <= 514,
              texts.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) && $0.utf8.count <= 1024 }),
              let measurement = makeNavigationMeasurement(hasCorrections: hasCorrections) else { return nil }

        // 首页最多 8 项 L1 候选；45 项仅作为 lookahead，不能把总表塞进单个有界 RowBatch。
        var items: [CandidateLayoutItem] = []
        for (index, text) in texts.prefix(CandidateLayoutEngine.maximumCandidateWindow).enumerated() {
            guard let width = StableNumberMetrics.cellWidth(text: text,
                fontPostScriptName: measurement.fontName, fontSize: measurement.fontSize,
                numberMetrics: measurement.numberMetrics) else { return nil }
            let cellWidth = width + measurement.textLeading
            guard cellWidth.isFinite, cellWidth >= 0 else { return nil }
            items.append(CandidateLayoutItem(absoluteIndex: UInt32(index), text: text, width: cellWidth))
        }

        if (effectiveLayoutPreferences?.orientation ?? layoutPreferences.orientation) == .vertical {
            return UInt32(CandidateLayoutEngine.verticalWindow(items: items, start: 0,
                limit: CandidateLayoutEngine.verticalVisibleRows).count)
        }

        var chain = CandidateRowChain(candidateRevision: 1, layoutRevision: 1,
            availableWidth: measurement.availableWidth, spacing: measurement.spacing, packing: measurement.packing)
        do {
            try chain.append(RowBatch(start: 0, total: UInt32(texts.count), items: items,
                hasMore: items.count < texts.count))
        } catch {
            return nil
        }
        guard let first = chain.confirmedRows.first else { return nil }
        return first.end - first.start
    }

    /// 与 navigationMeasurement 共用的只读度量提取；不得调用 beginCompositionIfNeeded / show。
    /// 导航视口宽度与真实绘制宽度必须同源：两者都走 ``effectiveLayoutPreferences``
    /// （用户宽度在光标所在屏幕宽度内钳制后的值），否则 hit / 绘制 / AX 会分叉。
    func makeNavigationMeasurement(hasCorrections: Bool) -> CandidateNavigationMeasurement? {
        guard let preferences = effectiveLayoutPreferences else { return nil }
        let theme = listView.theme
        let scale = navigationScale
        guard let metrics = StableNumberMetrics.measureCandidateNumbers(font: theme.numberFont, scale: scale) else { return nil }
        let control = preferences.orientation == .horizontal ? Double(CandidateListView.controlWidth) : 0
        let localLimit = min(max(localPageSize, 5), CandidateLayoutEngine.maximumLocalColumns)
        let packing: CandidateRowPacking
        if preferences.orientation != .horizontal {
            packing = .greedy
        } else if additionalPromotion && !isExpanded {
            packing = .promoted(limit: localLimit)
        } else {
            packing = .local(limit: localLimit, expanded: isExpanded,
                             rows: isExpanded ? expandedRowLimit : CandidateLayoutEngine.expandedRows,
                             anchor: expansionAnchor)
        }
        let leading = hasCorrections ? Double(CorrectionAccent.textLeadingOffset(for: theme.candidateFont.pointSize)) : 0
        return CandidateNavigationMeasurement(fontName: theme.candidateFont.fontName,
            fontSize: Double(theme.candidateFont.pointSize), numberMetrics: metrics,
            availableWidth: preferences.horizontalWidth - Double(theme.contentInsets.left + theme.contentInsets.right) - control,
            spacing: Double(CandidateListView.horizontalSpacing), scale: scale, packing: packing, textLeading: leading)
    }
}
