import CoreGraphics
import Foundation
import HostSupport

/// 候选面板的**纯值**定位几何（不依赖 AppKit / NSScreen）。
///
/// 定位规则（spec §8）：
/// 1. 优先放在光标**下方**；下方空间不足时改放**上方**；
/// 2. 水平方向以光标左缘为锚，随后 clamp 到 `visibleFrame` 内；
/// 3. 垂直方向在上下都不足时也 clamp 回 `visibleFrame`，保证面板始终可见。
///
/// 坐标系：macOS 屏幕坐标（原点左下、y 向上）。该类型无副作用、可在任意线程使用，
/// 因此可以在不需要 AppKit 的纯测试里验证。
public struct CandidateGeometry: Equatable, Sendable {
    /// 一次定位的结果。
    public struct Placement: Equatable, Sendable {
        /// 面板应在的屏幕坐标矩形（已 clamp）。
        public let frame: CGRect
        /// 是否放置在光标上方（`false` 表示下方）。
        public let placedAbove: Bool

        public init(frame: CGRect, placedAbove: Bool) {
            self.frame = frame
            self.placedAbove = placedAbove
        }
    }

    /// 计算面板矩形。
    ///
    /// - Parameters:
    ///   - anchor: 光标锚点矩形（屏幕坐标，通常取自 client 的 `firstRect`）。
    ///   - panelSize: 面板期望尺寸。
    ///   - visibleFrame: 目标屏幕的可见区域。
    ///   - gap: 面板与光标之间的间距。
    public static func placement(
        anchor: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat
    ) -> Placement {
        let width = max(panelSize.width, 0)
        let height = max(panelSize.height, 0)

        // 水平：以光标左缘对齐，clamp 进可见区域。
        let x = clamp(
            anchor.minX,
            lower: visibleFrame.minX,
            upper: max(visibleFrame.minX, visibleFrame.maxX - width)
        )

        // 垂直：先下方，再上方。
        let below = anchor.minY - gap - height
        let above = anchor.maxY + gap

        if below >= visibleFrame.minY {
            return Placement(
                frame: CGRect(x: x, y: below, width: width, height: height),
                placedAbove: false
            )
        }
        if above + height <= visibleFrame.maxY {
            return Placement(
                frame: CGRect(x: x, y: above, width: width, height: height),
                placedAbove: true
            )
        }
        // 上下都不足：贴上方并 clamp。
        let y = clamp(
            above,
            lower: visibleFrame.minY,
            upper: max(visibleFrame.minY, visibleFrame.maxY - height)
        )
        return Placement(
            frame: CGRect(x: x, y: y, width: width, height: height),
            placedAbove: true
        )
    }

    /// 把矩形 clamp 进边界（分别对 x / y 轴）。
    public static func clamped(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let x = clamp(rect.minX, lower: bounds.minX, upper: max(bounds.minX, bounds.maxX - rect.width))
        let y = clamp(rect.minY, lower: bounds.minY, upper: max(bounds.minY, bounds.maxY - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

/// 屏幕可用宽度对候选面板几何的约束（2026-10-20 越界修复）。
///
/// 面板宽度永远以**光标所在屏幕**的 `visibleFrame.width` 为上限：用户配置的
/// `horizontalWidth` 只在屏幕足够宽时原样生效，屏幕变窄时只在本次几何内钳制，
/// 绝不写回用户配置。
public enum CandidateScreenConstraint {
    /// 面板能被有效布局的最小宽度（左右内边距 + chevron 控制区）。
    ///
    /// 与用户配置的最小横排宽度同值：小于它连一次有效布局都不成立。
    public static let minimumUsableWidth: Double = CandidateLayoutPreferences.minimumHorizontalWidth

    /// 用户横排宽度在屏幕可用宽度内的有效值。
    ///
    /// - `availableWidth` 为 `nil` / 非有限 / 非正 ⇒ 不约束，返回用户宽度；
    /// - 屏幕宽于用户宽度 ⇒ 用户宽度；
    /// - 屏幕窄于用户宽度但 ≥ ``minimumUsableWidth`` ⇒ 屏幕宽度；
    /// - 屏幕窄于 ``minimumUsableWidth`` ⇒ `nil`：无法有效布局，调用方必须
    ///   fail-closed（隐藏面板），绝不产生负宽或越界几何。
    public static func effectiveHorizontalWidth(userWidth: Double, availableWidth: Double?) -> Double? {
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else { return userWidth }
        guard availableWidth >= minimumUsableWidth else { return nil }
        return min(userWidth, availableWidth)
    }
}

public extension CandidateLayoutPreferences {
    /// 屏幕约束后的有效配置；`nil` 表示该屏幕过窄、无法有效布局（fail-closed）。
    ///
    /// 只替换 `horizontalWidth`，方向与拼音行等语义保持不变；不写回配置。
    func constrained(toAvailableWidth availableWidth: Double?) -> CandidateLayoutPreferences? {
        guard let width = CandidateScreenConstraint.effectiveHorizontalWidth(
            userWidth: horizontalWidth, availableWidth: availableWidth
        ) else { return nil }
        guard width != horizontalWidth else { return self }
        return CandidateLayoutPreferences(orientation: orientation, horizontalWidth: width,
                                          showPinyinInPanel: showPinyinInPanel)
    }
}

/// 候选点击 → 选择事件的**纯值**映射（不依赖 AppKit，可纯测试）。
///
/// 面板内命中的是**窗口内相对行**，而 Rust 引擎消费的是**绝对**候选下标；
/// 该类型是这一转换的唯一来源，供面板命中测试与测试用例共用。
public enum CandidateClick {
    /// 窗口内相对行 + 窗口起点 → 绝对候选下标。
    ///
    /// 行号非正时返回窗口起点本身；全程使用 `&+`，即使极端输入也**不触发**
    /// 算术溢出陷阱（与渲染路径对无符号下溢的防护一致）。
    public static func absoluteIndex(row: Int, windowStart: UInt32) -> UInt32 {
        guard row > 0 else { return windowStart }
        return windowStart &+ UInt32(row)
    }

    /// 面板点击（相对行）→ 供宿主消费的绝对 `.select` 事件（`nowMs` 由宿主注入）。
    public static func selectionEvent(row: Int, windowStart: UInt32, nowMs: UInt64) -> SemanticEvent {
        .select(index: absoluteIndex(row: row, windowStart: windowStart), nowMs: nowMs)
    }
}

// MARK: - 单元格布局（Task 4）

/// 面板布局所需的**纯值**度量（logical point，不依赖 AppKit）。
///
/// 横排的可用宽度由 ``CandidateLayoutPreferences/horizontalWidth`` 减去
/// `origin.x` 与 `trailingInset` 得到；竖排的宽度由可见候选的最长测量宽度决定。
public struct CandidateLayoutMetrics: Equatable, Sendable {
    /// 单行高度。
    public var baseLine: Double
    /// 行与行之间的垂直间距。
    public var itemSpacing: Double
    /// 同一行内相邻单元格的水平间距。
    public var horizontalSpacing: Double
    /// 内容区右侧内边距（参与面板宽度计算）。
    public var trailingInset: Double
    /// 内容区底部内边距（参与面板高度计算）。
    public var bottomInset: Double

    public init(
        baseLine: Double,
        itemSpacing: Double,
        horizontalSpacing: Double,
        trailingInset: Double,
        bottomInset: Double
    ) {
        self.baseLine = baseLine
        self.itemSpacing = itemSpacing
        self.horizontalSpacing = horizontalSpacing
        self.trailingInset = trailingInset
        self.bottomInset = bottomInset
    }
}

/// 已定位的候选单元格：携带**绝对**下标与其在视图中的矩形（坐标系由调用方约定）。
public struct CandidateCell: Equatable, Sendable {
    public let absoluteIndex: UInt32
    /// 可见窗口内的相对行（0 为最顶可见行）。
    public let row: Int
    public let frame: CGRect

    /// 独立首选沿用投影绝对下标和数字序列，但不计入本地首行容量。
    public let isAdditionalPromotion: Bool

    public init(absoluteIndex: UInt32, row: Int, frame: CGRect, isAdditionalPromotion: Bool = false) {
        self.isAdditionalPromotion = isAdditionalPromotion
        self.absoluteIndex = absoluteIndex
        self.row = row
        self.frame = frame
    }
}

/// L2 补充候选项的绘制几何（append-only）。
///
/// 与 ``CandidateCell`` 分离：补充候选没有绝对下标，但会进入统一的可见编号序列；
/// 选中时仍落在独立 L2 域，不借用任何 L1 下标。
public struct CandidateSupplementCell: Equatable, Sendable {
    public enum CellType: String, Equatable, Sendable {
        case exact
        case correction
        case association
    }

    /// 补充候选在本次投影内的序号（仅用于绘制顺序与测试断言）。
    public let index: Int
    /// 面板展示文本。
    public let text: String
    /// 与 L1 首行同高的绘制帧。
    public let frame: CGRect
    /// 是否本地英语词库候选；英语不显示 AI 星标。
    public let isEnglish: Bool
    /// 候选类型：exact（完全匹配）、correction（纠错）、association（联想）。
    public let type: CellType

    public init(index: Int, text: String, frame: CGRect, isEnglish: Bool = false, type: CellType = .exact) {
        self.index = index
        self.text = text
        self.frame = frame
        self.isEnglish = isEnglish
        self.type = type
    }
}

/// 一次布局的结果：面板尺寸 + 可见单元格 + 高亮可见性。
/// 2026-10-11：增加 controlFrame（右侧 chevron 区）与 hit 测试（spec §10.2）。
public struct CandidatePanelLayout: Equatable, Sendable {
    public let orientation: CandidateOrientation
    public let expanded: Bool
    /// 当前高亮的**绝对**候选下标。
    public let highlight: UInt32
    /// 面板期望尺寸。
    public let size: CGSize
    public let cells: [CandidateCell]
    /// 控制区几何；候选不得与此相交。收起态为可见 chevron（鼠标 + AX），展开态仅作
    /// 无视觉的 AX「收起候选」按钮帧（2026-10-13，spec §11.3）。// approx-2026-10-11
    public let controlFrame: CGRect?
    /// 展开态水平分隔线的 y（每行下缘一条，末行后 4pt 再一条）；收起态为空。
    public let dividers: [CGFloat]
    /// 展开态底栏；收起态为 nil。
    public let footer: CandidateFooterLayout?
    /// L2 补充候选：收起横排追加在首行 L1 右侧；竖排 / 展开态绘制在 L1 之下的
    /// 独立补充行。它们**永不进入** `cells` / 编号 / L1 payload；选中时生成独立 L2 payload。
    public let supplementCells: [CandidateSupplementCell]
    /// 当前高亮的 L2 补充槽下标（`supplementCells.index`）；`nil` 表示 L1 高亮。
    /// 只影响补充槽的选中胶囊，不改变 L1 的 `highlight` / cell / 编号。
    public let supplementHighlight: Int?
    /// 首格英文（lead）槽：整词精确命中的 raw 输入（`app` / `intel` …）。
    ///
    /// 它永远画在 L1 第一格**之前**，并占据展示序号 1（L1 与补充槽依次后移）；
    /// 但**不进入** `cells` / `numberedRows` / `firstRowCount` / 绝对下标，也不改变 L1 身份。
    public let leadCell: CandidateSupplementCell?
    /// lead 英文槽是否处于焦点（选中胶囊）；`leadCell == nil` 时无意义。
    public let leadHighlight: Bool

    public init(
        orientation: CandidateOrientation,
        expanded: Bool,
        highlight: UInt32,
        size: CGSize,
        cells: [CandidateCell],
        controlFrame: CGRect? = nil,
        dividers: [CGFloat] = [],
        footer: CandidateFooterLayout? = nil,
        supplementCells: [CandidateSupplementCell] = [],
        supplementHighlight: Int? = nil,
        leadCell: CandidateSupplementCell? = nil,
        leadHighlight: Bool = false
    ) {
        self.orientation = orientation
        self.expanded = expanded
        self.highlight = highlight
        self.size = size
        self.cells = cells
        self.controlFrame = controlFrame
        self.dividers = dividers
        self.footer = footer
        self.supplementCells = supplementCells
        self.supplementHighlight = supplementHighlight
        self.leadCell = leadCell
        self.leadHighlight = leadCell == nil ? false : leadHighlight
    }

    /// 真实绘制 / AX 的 L1 高亮。lead 获得焦点时，L1 不能再同时显示选中态。
    public var l1Highlight: UInt32? {
        leadCell != nil && leadHighlight ? nil : highlight
    }

    /// lead 英文槽占用的展示序号偏移：有 lead 时 L1 / 补充槽的编号整体后移一位。
    public var leadSlotOffset: Int { leadCell == nil ? 0 : 1 }

    /// lead 英文槽展示的数字标签（固定 1；无 lead 时为 `nil`）。
    public var leadNumberLabel: String? { leadCell == nil ? nil : "1" }

    /// 统一的展示顺序：lead → 当前 L1 行 → 追加的补充槽（按 `index` 升序）。
    ///
    /// 绘制数字标签与 `visibleSelectionPayload(forSlot:)` 必须共用本属性，否则
    /// 「画出来的数字」与「按下去选中谁」会分叉（与 `numberedSlotRow` 同一原则）。
    public var presentationOrder: [CandidatePresentationTarget] {
        var order: [CandidatePresentationTarget] = []
        order.reserveCapacity(leadSlotOffset + numberedSlotRow.count + supplementCells.count)
        if leadCell != nil { order.append(.lead) }
        for absolute in numberedSlotRow { order.append(.candidate(absolute)) }
        for cell in supplementCells.sorted(by: { $0.index < $1.index }) {
            order.append(.supplement(cell.index))
        }
        return order
    }

    /// 数字键槽位 → 展示目标（`0` 即第十个位置）；越界 / 未绘制时 `nil`。
    public func presentationTarget(forSlot slot: UInt8) -> CandidatePresentationTarget? {
        let order = presentationOrder
        guard Int(slot) < order.count else { return nil }
        return order[Int(slot)]
    }

    /// 编号与数字键共同消费实际绘制的分组；竖排九项视口视作一页。
    public var numberedRows: [[UInt32]] {
        if orientation == .vertical { return cells.isEmpty ? [] : [cells.map(\.absoluteIndex)] }
        var rows: [[UInt32]] = []
        var previousRow: Int?
        for cell in cells {
            if previousRow != cell.row { rows.append([]); previousRow = cell.row }
            rows[rows.count - 1].append(cell.absoluteIndex)
        }
        return rows
    }

    /// 真实绘制的**首行 L1 条数**（2026-10-20 Track B 度量上报）。
    ///
    /// 口径（与 Rust `lx_host_set_first_row_count` 的「首行去重 / promotion 定位」一致）：
    /// - 只数 L1：`cells` 本身不含 L2 补充槽与 chevron 控制区，二者永不参与；
    /// - 横排：`frame.minY` 最小的那一行（即 `row` 最小的一行）；展开态同样是当前
    ///   最顶可见行，不是全部网格；
    /// - 竖排：单列即第一展示组，返回当前可见窗口内的 L1 cell 数。
    public var firstRowCount: UInt32 {
        guard let topRow = cells.map(\.row).min() else { return 0 }
        switch orientation {
        case .horizontal:
            // 顶行即 `frame.minY` 最小的一行；展开态同样只看当前最顶可见行。
            return UInt32(cells.lazy.filter { $0.row == topRow && !$0.isAdditionalPromotion }.count)
        case .vertical:
            return UInt32(cells.count)
        }
    }

    /// 标签按当前高亮所在行内（竖排按当前页内）位置生成，绝对下标仅用于候选身份。
    /// 展开横排时数字列随当前可见行移动，保持数字键与屏幕上的行一致。
    public func numberLabel(forAbsolute absoluteIndex: UInt32) -> String? {
        let row: [UInt32]?
        if orientation == .horizontal, expanded {
            row = numberedRows.first { $0.contains(highlight) }
        } else {
            row = numberedRows.first(where: { $0.contains(absoluteIndex) })
        }
        guard let row, let slot = row.firstIndex(of: absoluteIndex) else { return nil }
        // lead 英文槽占 1 号：L1 / 补充槽的原编号整体后移一位（第十个位置为 `0`）。
        let displaySlot = slot + leadSlotOffset
        guard displaySlot < 10 else { return nil }
        return displaySlot == 9 ? "0" : "\(displaySlot + 1)"
    }

    /// 数字键口径的「当前行」：与 ``numberedRows`` / 面板 `visibleSelectionPayload(forSlot:)` 共用一套口径。
    ///
    /// - 展开横排：数字列跟随**高亮所在行**（与 ``numberLabel(forAbsolute:)`` 一致）；
    ///   高亮不在任何可见行时返回空集（此时 L1 本身也没有编号）；
    /// - 折叠横排 / 竖排：只有一组，即 ``numberedRows`` 首项；
    /// - 零 L1（supplement-only）：`numberedRows` 为空，返回空集，补充槽从 1 起编号。
    ///
    /// 补充槽编号与 `visibleSelectionPayload(forSlot:)` 必须共用本属性，否则「画出来的
    /// 数字」与「按下去能选中谁」会在展开态多行时分叉（重复编号 / 死编号）。
    public var numberedSlotRow: [UInt32] {
        if orientation == .horizontal, expanded {
            return numberedRows.first { $0.contains(highlight) } ?? []
        }
        return numberedRows.first ?? []
    }

    /// 当前高亮是否落在可见单元格中（用于断言局部视口确实把高亮带入可见区域）。
    public var highlightVisible: Bool {
        cells.contains { $0.absoluteIndex == highlight }
    }

    /// L2 补充候选在统一首行序列中的数字标签；`0` 表示第十个位置。
    public func numberLabel(forSupplementIndex index: Int) -> String? {
        guard let position = supplementCells.sorted(by: { $0.index < $1.index }).firstIndex(where: { $0.index == index })
        else { return nil }
        let slot = leadSlotOffset + numberedSlotRow.count + position
        guard slot < 10 else { return nil }
        return slot == 9 ? "0" : "\(slot + 1)"
    }

    /// 命中测试：返回点 `point` 命中的单元格（行高上加 1pt 容差）。
    ///
    /// 命中结果是**绝对**下标，调用方不再自行做相对行 → 绝对下标的转换。
    public func cell(at point: CGPoint) -> CandidateCell? {
        cells.first { $0.frame.contains(point) }
            ?? cells.first { $0.frame.insetBy(dx: 0, dy: -1).contains(point) }
    }

    /// 命中测试（2026-10-11，spec §10.4；2026-10-13 §11.3）：区分候选、toggle、footer、none。
    /// 展开态没有可见 chevron，control 帧只服务 AX，鼠标点击不收起；disabled 底栏段惰性。
    public func hit(at point: CGPoint) -> CandidatePanelHit {
        if !expanded, let controlFrame, controlFrame.contains(point) {
            return .toggle
        }
        if let footer, let index = footer.segments.firstIndex(where: { $0.contains(point) }) {
            return footer.isEnabled(index) ? .footer(index) : .none
        }
        if leadCell(at: point) != nil {
            return .lead
        }
        if let cell = cell(at: point) {
            return .candidate(cell)
        }
        if let index = supplementCellIndex(at: point) {
            return .supplement(index)
        }
        return .none
    }

    /// 命中 L2 补充槽（行高上同样加 1pt 容差）。
    public func supplementCellIndex(at point: CGPoint) -> Int? {
        supplementCells.first { $0.frame.insetBy(dx: 0, dy: -1).contains(point) }?.index
    }

    /// 命中 lead 英文槽（行高上同样加 1pt 容差）。
    public func leadCell(at point: CGPoint) -> CandidateSupplementCell? {
        guard let leadCell, leadCell.frame.insetBy(dx: 0, dy: -1).contains(point) else { return nil }
        return leadCell
    }

    /// 替换 / 清除 lead 英文槽并同步焦点（纯值，供面板重排后重建布局）。
    public func withLeadEnglish(_ cell: CandidateSupplementCell?, highlight: Bool = false) -> CandidatePanelLayout {
        CandidatePanelLayout(
            orientation: orientation,
            expanded: expanded,
            highlight: self.highlight,
            size: size,
            cells: cells,
            controlFrame: controlFrame,
            dividers: dividers,
            footer: footer,
            supplementCells: supplementCells,
            supplementHighlight: supplementHighlight,
            leadCell: cell,
            leadHighlight: cell == nil ? false : (self.leadHighlight || highlight)
        )
    }
}

/// 统一展示顺序中的一项：lead 英文槽 / 当前行 L1 绝对下标 / 补充槽下标。
public enum CandidatePresentationTarget: Equatable, Sendable {
    case lead
    case candidate(UInt32)
    case supplement(Int)
}

/// 候选面板命中结果（2026-10-11，spec §10.4）。
public enum CandidatePanelHit: Equatable, Sendable {
    case candidate(CandidateCell)
    case toggle
    case footer(Int)
    /// L2 补充槽：参数是补充槽下标（`CandidateSupplementCell.index`），不是 L1 下标。
    case supplement(Int)
    /// lead 英文槽（L1 第一格之前的整词精确命中）。
    case lead
    case none
}

/// 候选单元格布局引擎（Task 4，spec §4）。
///
/// 把 ``CandidateLayoutItem`` 列表（绝对下标 + 测量宽度）按偏好落到具体单元格：
/// - 横排：固定 `horizontalWidth`，折叠 1 行 / 展开 5 行，超出换行并滚动到高亮行；
/// - 竖排：固定 9 行局部视口，宽度跟随可见候选最长文本，滚动到高亮；
/// - 任何方向都最多渲染 ``CandidateLayoutEngine/maximumCandidateWindow``（45）个候选；
/// - 非有限（NaN / ±∞）测量值、内边距一律安全化为 0，绝不产生 NaN 几何。
public enum CandidatePanelLayoutEngine {
    /// 渲染行链已经确认的完整视口；不再从局部切片贴底/反向重排。
    /// 宽度与间距必须匹配建立行链时的参数，否则旧边界不可使用。
    public static func layout(
        viewport: CandidateViewport,
        preferences: CandidateLayoutPreferences,
        expanded: Bool,
        metrics: CandidateLayoutMetrics,
        origin: CGPoint = .zero,
        screenWidth: CGFloat? = nil,
        promotionReserve: CGFloat = 0
    ) -> CandidatePanelLayout {
        // 竖排继续使用原有局部窗口契约；行链只改变横排。
        if preferences.orientation == .vertical {
            return layout(items: viewport.items, highlight: viewport.highlight, preferences: preferences,
                          expanded: expanded, metrics: metrics, origin: origin)
        }
        if expanded, case let .spanGrid(columns, width) = viewport.packing {
            let expected = CandidateExpandedGrid.columnWidth(panelWidth: preferences.horizontalWidth, columns: columns)
            guard (1...CandidateLayoutEngine.maximumCandidatesPerRow).contains(columns), width > 0,
                  CandidateLayoutEngine.widthsMatch(width, expected) else {
                return CandidatePanelLayout(orientation: .horizontal, expanded: true, highlight: viewport.highlight,
                                            size: .zero, cells: [])
            }
            let frames = (0..<columns).map { CGRect(x: Double($0) * width, y: 0, width: width, height: 0) }
            return CandidateExpandedGrid.layout(viewport: viewport, columnFrames: frames,
                panelWidth: preferences.horizontalWidth, rowHeight: metrics.baseLine, origin: origin
            ) ?? CandidatePanelLayout(orientation: .horizontal, expanded: true, highlight: viewport.highlight,
                                      size: .zero, cells: [])
        }
        let empty = CandidatePanelLayout(orientation: .horizontal, expanded: expanded,
                                         highlight: viewport.highlight, size: .zero, cells: [])
        let values = [metrics.baseLine, metrics.itemSpacing, metrics.horizontalSpacing,
                      metrics.trailingInset, metrics.bottomInset, Double(origin.x), Double(origin.y)]
        let contentWidth = preferences.horizontalWidth - Double(origin.x) - metrics.trailingInset
        let rowLimit = expanded ? CandidateLayoutEngine.expandedRows : CandidateLayoutEngine.collapsedRows
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 }), metrics.baseLine > 0,
              contentWidth > 0, CandidateLayoutEngine.widthsMatch(contentWidth, viewport.availableWidth),
              metrics.horizontalSpacing == viewport.spacing,
              !viewport.rows.isEmpty, viewport.rows.count <= rowLimit,
              viewport.items.count <= CandidateLayoutEngine.maximumCandidateWindow,
              viewport.rows.first?.start == viewport.start,
              viewport.items.contains(where: { $0.absoluteIndex == viewport.highlight }) else { return empty }

        var cells: [CandidateCell] = []
        if !viewport.columnFrames.isEmpty || viewport.hasAdditionalPromotion {
            if expanded {
                return CandidateExpandedGrid.layout(viewport: viewport, columnFrames: viewport.columnFrames,
                    panelWidth: preferences.horizontalWidth, rowHeight: metrics.baseLine, origin: origin) ?? empty
            }
            let locals = viewport.items.dropFirst(viewport.hasAdditionalPromotion ? 1 : 0)
            guard viewport.columnFrames.count >= locals.count else { return empty }
            var width = preferences.horizontalWidth
            var localOrigin = origin
            var rowCount = 1
            if viewport.hasAdditionalPromotion, let first = viewport.items.first {
                let measured = first.width + Double(promotionReserve)
                let increment = measured + metrics.horizontalSpacing
                let wraps = !locals.isEmpty && width + increment > Double(screenWidth ?? .infinity)
                if wraps {
                    localOrigin.y += metrics.baseLine + metrics.itemSpacing
                    rowCount = 2
                } else if !locals.isEmpty {
                    localOrigin.x += increment
                    width += increment
                }
                // 换行只改变物理位置，首选和本地行仍共用一个数字序列和原投影身份。
                cells.append(CandidateCell(absoluteIndex: first.absoluteIndex, row: 0,
                    frame: CGRect(origin: origin, size: CGSize(width: wraps || locals.isEmpty ? min(measured, contentWidth) : measured,
                                                              height: metrics.baseLine)), isAdditionalPromotion: true))
            }
            for (item, column) in zip(locals, viewport.columnFrames) {
                cells.append(CandidateCell(absoluteIndex: item.absoluteIndex, row: 0,
                    frame: CGRect(x: localOrigin.x + column.minX, y: localOrigin.y, width: column.width, height: metrics.baseLine)))
            }
            let height = panelHeight(originY: Double(origin.y), rowCount: rowCount, baseLine: metrics.baseLine,
                                     itemSpacing: metrics.itemSpacing, bottomInset: metrics.bottomInset)
            return CandidatePanelLayout(orientation: .horizontal, expanded: false, highlight: viewport.highlight,
                size: CGSize(width: width, height: height), cells: cells)
        }
        var offset = 0
        let rightEdge = Double(origin.x) + contentWidth
        let tolerance = CandidateLayoutEngine.widthTolerance(max(contentWidth, viewport.availableWidth))
        for (localRow, row) in viewport.rows.enumerated() {
            guard row.end > row.start,
                  row.end - row.start <= UInt32(CandidateLayoutEngine.maximumCandidatesPerRow) else { return empty }
            // 与行链同序累加 `(used + spacing) + width`，不另起一套求和次序。
            var used = 0.0
            let y = Double(origin.y) + Double(localRow) * (metrics.baseLine + metrics.itemSpacing)
            for absoluteIndex in row.start..<row.end {
                guard offset < viewport.items.count else { return empty }
                let item = viewport.items[offset]
                guard item.absoluteIndex == absoluteIndex, item.width.isFinite, item.width >= 0 else { return empty }
                let first = absoluteIndex == row.start
                let lead = first ? 0 : used + metrics.horizontalSpacing
                used = lead + item.width
                // 多项行必须整体装入；容差只吸收舍入，可测量的超宽仍返回空布局。
                guard first || used <= contentWidth + tolerance else { return empty }
                let x = Double(origin.x) + lead
                // 超宽单项整格 clip；舍入级越界收回到右边界内，绝不拆出部分候选。
                var width = min(item.width, max(rightEdge - x, 0))
                while width > 0, x + width > rightEdge { width = width.nextDown }
                guard x + width <= rightEdge else { return empty }
                cells.append(CandidateCell(absoluteIndex: absoluteIndex, row: localRow,
                                           frame: CGRect(x: x, y: y, width: width, height: metrics.baseLine)))
                offset += 1
            }
        }
        guard offset == viewport.items.count else { return empty }
        let height = panelHeight(originY: Double(origin.y), rowCount: viewport.rows.count,
                                 baseLine: metrics.baseLine, itemSpacing: metrics.itemSpacing,
                                 bottomInset: metrics.bottomInset)
        guard height.isFinite else { return empty }
        return CandidatePanelLayout(orientation: .horizontal, expanded: expanded, highlight: viewport.highlight,
                                    size: CGSize(width: preferences.horizontalWidth, height: height), cells: cells)
    }

    /// 计算一次布局。
    ///
    /// - Parameters:
    ///   - items: 候选（绝对下标 + 测量宽度）。超过 45 的部分直接丢弃。
    ///   - highlight: 当前高亮的绝对下标；视口滚动以它为准。
    ///   - preferences: 横/竖排与横排固定宽度。
    ///   - expanded: 横排是否展开（竖排忽略，恒为 9 行视口）。
    ///   - metrics: 行高、间距与内边距。
    ///   - origin: 单元格区域左上角在视图内的位置（默认原点）。
    public static func layout(
        items: [CandidateLayoutItem],
        highlight: UInt32,
        preferences: CandidateLayoutPreferences,
        expanded: Bool,
        metrics: CandidateLayoutMetrics,
        origin: CGPoint = .zero
    ) -> CandidatePanelLayout {
        let baseLine = sanitized(metrics.baseLine)
        let itemSpacing = sanitized(metrics.itemSpacing)
        let horizontalSpacing = sanitized(metrics.horizontalSpacing)
        let trailingInset = sanitized(metrics.trailingInset)
        let bottomInset = sanitized(metrics.bottomInset)
        let originX = origin.x.isFinite ? Double(origin.x) : 0
        let originY = origin.y.isFinite ? Double(origin.y) : 0

        // 实际消费 45 常量：任何方向都不渲染超过一个 FFI 窗口的候选。
        let windowed = Array(items.prefix(CandidateLayoutEngine.maximumCandidateWindow))
        var byIndex: [UInt32: CandidateLayoutItem] = [:]
        for item in windowed { byIndex[item.absoluteIndex] = item }

        let orientation = preferences.orientation
        var cells: [CandidateCell] = []
        var size: CGSize

        switch orientation {
        case .horizontal:
            let panelWidth = Double(preferences.horizontalWidth)
            let contentWidth = max(panelWidth - originX - trailingInset, 0)
            let rows = CandidateLayoutEngine.horizontalRows(
                items: windowed,
                availableWidth: contentWidth,
                rowLimit: Int.max,
                spacing: horizontalSpacing
            )
            let rowLimit = expanded ? CandidateLayoutEngine.expandedRows : CandidateLayoutEngine.collapsedRows
            let highlightRow = rows.firstIndex { $0.contains(highlight) }
                ?? fallbackRow(rows, highlight: highlight)
            let window = rowWindow(count: rows.count, position: highlightRow, limit: rowLimit)

            for localRow in 0..<window.length {
                let row = rows[window.offset + localRow]
                var x = originX
                let y = originY + Double(localRow) * (baseLine + itemSpacing)
                for absoluteIndex in row {
                    guard let item = byIndex[absoluteIndex] else { continue }
                    let cellWidth = min(sanitized(item.width), contentWidth)
                    cells.append(
                        CandidateCell(
                            absoluteIndex: absoluteIndex,
                            row: localRow,
                            frame: CGRect(x: x, y: y, width: cellWidth, height: baseLine)
                        )
                    )
                    x += cellWidth + horizontalSpacing
                }
            }
            size = CGSize(
                width: panelWidth,
                height: panelHeight(
                    originY: originY,
                    rowCount: window.length,
                    baseLine: baseLine,
                    itemSpacing: itemSpacing,
                    bottomInset: bottomInset
                )
            )

        case .vertical:
            let visible = CandidateLayoutEngine.verticalWindow(
                items: windowed,
                start: highlight,
                limit: CandidateLayoutEngine.verticalVisibleRows
            )
            let contentWidth = visible
                .compactMap { byIndex[$0] }
                .map { sanitized($0.width) }
                .max() ?? 0
            for (localRow, absoluteIndex) in visible.enumerated() {
                let y = originY + Double(localRow) * (baseLine + itemSpacing)
                cells.append(
                    CandidateCell(
                        absoluteIndex: absoluteIndex,
                        row: localRow,
                        frame: CGRect(x: originX, y: y, width: contentWidth, height: baseLine)
                    )
                )
            }
            size = CGSize(
                width: originX + contentWidth + trailingInset,
                height: panelHeight(
                    originY: originY,
                    rowCount: cells.count,
                    baseLine: baseLine,
                    itemSpacing: itemSpacing,
                    bottomInset: bottomInset
                )
            )
        }

        return CandidatePanelLayout(
            orientation: orientation,
            expanded: expanded,
            highlight: highlight,
            size: size,
            cells: cells
        )
    }

    /// 非有限值（NaN / ±∞）安全化为 0；负值截断为 0。
    private static func sanitized(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return max(value, 0)
    }

    /// 面板高度 = 起点 + 行块高度 + 底部内边距。
    private static func panelHeight(
        originY: Double,
        rowCount: Int,
        baseLine: Double,
        itemSpacing: Double,
        bottomInset: Double
    ) -> Double {
        guard rowCount > 0 else { return originY + bottomInset }
        return originY
            + Double(rowCount) * baseLine
            + Double(rowCount - 1) * itemSpacing
            + bottomInset
    }

    /// 把 `position` 滚动到 `limit` 大小的窗口内（底部锚定，与 ``CandidateLayoutEngine/verticalWindow`` 同规则）。
    private static func rowWindow(count: Int, position: Int, limit: Int) -> (offset: Int, length: Int) {
        guard count > 0, limit > 0 else { return (0, 0) }
        let effective = min(limit, count)
        let clamped = min(max(position, 0), count - 1)
        let maxOffset = count - effective
        let offset = min(max(clamped - effective + 1, 0), maxOffset)
        return (offset, effective)
    }

    /// 高亮不在任何行内（越界 / 下溢）时的兜底行号：小于窗口首下标则回顶部，否则贴底部。
    private static func fallbackRow(_ rows: [[UInt32]], highlight: UInt32) -> Int {
        guard let firstIndex = rows.first?.first else { return 0 }
        return highlight < firstIndex ? 0 : max(rows.count - 1, 0)
    }
}

/// 候选序号列的**全局**统一宽度（spec §4.1，reviewer M1）。
///
/// **legacy（2026-10-07 spec §6，Task 5）**：主路径已由 ``StableNumberMetrics``
/// 的全表稳定列宽取代；本类型仅保留为 L1 兜底——字体度量不可得时
/// `CandidateListView` 回退到这里的 batch 局部列宽，测绘/绘制仍共用同一来源。
///
/// 测量与绘制必须共用同一序号列宽：若按各候选自身标签宽度测量、再按全局列宽
/// 扣减文本区，宽标签候选会把窄标签候选的文本提前截断。这里的纯函数是这一
/// 不变量的唯一来源。
public enum CandidateNumberColumn {
    /// 序号列宽 = 最宽序号标签宽度 + 标签与文本间距。
    ///
    /// 非有限 / 负标签宽度按 0 处理；`spacing` 非有限 / 负按 0 处理。
    /// 空输入返回 `spacing`（即只保留标签与文本的间距）。
    public static func width(labelWidths: [Double], spacing: Double) -> Double {
        let gap = spacing.isFinite ? max(spacing, 0) : 0
        let widest = labelWidths.reduce(0.0) { partial, value in
            let sanitized = value.isFinite ? max(value, 0) : 0
            return max(partial, sanitized)
        }
        return widest + gap
    }

    /// 单元格宽度 = 统一序号列宽 + 该候选文本宽度（各自非有限 / 负均安全化为 0）。
    public static func cellWidth(textWidth: Double, numberColumn: Double) -> Double {
        let text = textWidth.isFinite ? max(textWidth, 0) : 0
        let column = numberColumn.isFinite ? max(numberColumn, 0) : 0
        return column + text
    }
}

public extension CandidatePanelLayout {
    /// 把布局整体裁到 `maximumWidth` 内：只截右缘，不重排、不重编号、不丢弃任何 L1 cell。
    ///
    /// 横排宽度已由 ``CandidateLayoutPreferences`` 钳制；竖排 / 展开网格的宽度来自
    /// 候选文本长度，屏幕窄于用户配置时必须再裁一次，保证 cell / hit / AX 帧都不越出
    /// 可见区域。裁切只改变右缘，编号与绝对下标完全保持。
    func clampedToMaximumWidth(_ maximumWidth: Double) -> CandidatePanelLayout {
        guard maximumWidth.isFinite, maximumWidth > 0,
              Double(size.width) > maximumWidth else { return self }
        let limit = CGFloat(maximumWidth)
        func fit(_ rect: CGRect) -> CGRect {
            var next = rect
            next.size.width = max(min(next.width, limit - rect.minX), 0)
            return next
        }
        var control = controlFrame
        if let frame = control, frame.maxX > limit {
            control = CGRect(x: max(limit - frame.width, 0), y: frame.minY,
                             width: frame.width, height: frame.height)
        }
        return CandidatePanelLayout(
            orientation: orientation,
            expanded: expanded,
            highlight: highlight,
            size: CGSize(width: limit, height: size.height),
            cells: cells.map { CandidateCell(absoluteIndex: $0.absoluteIndex, row: $0.row, frame: fit($0.frame), isAdditionalPromotion: $0.isAdditionalPromotion) },
            controlFrame: control,
            dividers: dividers,
            footer: footer,
            supplementCells: supplementCells.map {
                CandidateSupplementCell(index: $0.index, text: $0.text,
                                        frame: fit($0.frame), isEnglish: $0.isEnglish)
            },
            supplementHighlight: supplementHighlight,
            leadCell: leadCell.map {
                CandidateSupplementCell(index: $0.index, text: $0.text,
                                        frame: fit($0.frame), isEnglish: $0.isEnglish)
            },
            leadHighlight: leadHighlight
        )
    }
}

/// 候选面板私有指令的**消费决策**（spec §5，reviewer I1）——纯函数。
///
/// 由 ``CandidatePanelController/directiveIsConsumable(_:)`` 与测试共用：竖排
/// 恒不消费（`[` / `]` 交还目标应用）；横排仅在状态确实改变时消费。决策不触碰
/// `RustHostBridge`，消费与否只影响 Swift 展示层。
public enum CandidatePanelDirectiveRouting {
    /// 该指令在给定方向 / 展开状态下是否应被面板消费。
    public static func consumes(
        _ directive: CandidatePanelDirective,
        orientation: CandidateOrientation,
        isExpanded: Bool,
        hasCandidates: Bool
    ) -> Bool {
        guard hasCandidates else { return false }
        guard orientation == .horizontal else { return true }
        // 消费与可执行状态变化分离：控制器仍决定是否实际展开/收起。
        _ = isExpanded
        _ = directive
        return true
    }

    /// 纯决策 helper：返回是否消费及是否可执行状态变化（ghost-key 契约）。
    ///
    /// - Parameters:
    ///   - hasCandidates: 是否有候选。
    ///   - orientation: 当前布局方向。
    ///   - visibleIsCurrent: 可见快照是否与当前帧的 generation / revision 匹配。
    /// - Returns:
    ///   - consumed: 是否消费该按键（无候选时为 `false`）。
    ///   - mayAct: 是否可执行状态变化或导航（横排 + 有候选 + 可见快照当前时为 `true`）。
    public static func decision(
        hasCandidates: Bool,
        orientation: CandidateOrientation,
        visibleIsCurrent: Bool
    ) -> (consumed: Bool, mayAct: Bool) {
        let consumed = hasCandidates
        let mayAct = hasCandidates && orientation == .horizontal && visibleIsCurrent
        return (consumed, mayAct)
    }
}
