import AppKit
import Foundation
import HostSupport
import RustHostBridge

/// 候选点击的**跨隔离域**通知契约（§7.4）。
///
/// 面板在主线程 `mouseDown` 触发点击后，只发布一条携带**面板自身**（`object`）与
/// **绝对候选下标**（`userInfo`）的通知；``InputController`` 以 selector 观察者接收。
/// 这样闭包只需捕获 `@MainActor` 面板（隐式 `Sendable`），**不**捕获非 `Sendable`
/// 的 `InputController`——避免 Swift 6 region isolation 的 data-race 诊断，也无需
/// `@unchecked Sendable`。
///
/// 该类型为无隔离的纯命名空间，便于在非主线程的接线代码里引用常量。
public enum CandidatePanelSelection {
    /// 面板发布的选择通知名。
    public static let notificationName = Notification.Name("Lingxi.CandidatePanelSelection")
    /// `userInfo` 中绝对候选下标的键（值为 `NSNumber` 承载的 `UInt32`）。
    public static let absoluteIndexKey = "absoluteIndex"

    /// 从通知 `userInfo` 解出绝对候选下标。
    public static func absoluteIndex(from userInfo: [AnyHashable: Any]?) -> UInt32? {
        (userInfo?[absoluteIndexKey] as? NSNumber)?.uint32Value
    }
}

/// 候选窗口控制器（Task 4：真实现）。
///
/// ## 范围
/// - 自绘的非激活 `NSPanel`（`nonactivatingPanel`，不成为 key window；键盘焦点始终
///   留在 ``InputController``，§7.4）；
/// - 定位取自 ``CandidateGeometry``（光标下方优先，不足时上方，clamp 到
///   `NSScreen.visibleFrame`，支持多屏与 Space）；
/// - 点击候选归一化为绝对下标的 ``onSelect``；
/// - 以 AX element 暴露候选文字 / 序号 / 选中态，**不依赖** panel 是否为 key window（§8）。
///
/// ## 主线程
/// 所有 `NSPanel` / AppKit 操作必须在主线程；该类整体 `@MainActor`。
@MainActor
public final class CandidatePanelController {
    /// 面板点击某候选后回调其**绝对**下标（§7.4）。
    ///
    /// 类型标注为 `@MainActor`：回调在主线程（`mouseDown`）触发，宿主接线时
    /// 捕获的非 `Sendable` 控制器因此不会跨隔离域发送（Swift 6 严格并发）。
    public var onSelect: (@MainActor (UInt32) -> Void)? {
        didSet { listView.onSelect = onSelect }
    }

    private var panel: CandidatePanel?
    private let listView = CandidateListView()
    private var lastFrame: FrameSnapshot?
    private var theme: CandidateTheme
    /// 最近一次定位使用的锚点（光标矩形 + 目标屏），供展开/收起后重新定位复用。
    private var lastAnchor: (cursorRect: NSRect, targetScreen: NSScreen?)?
    /// 每次「新组合开始」时重新读取配置的来源（spec §3）。默认读 `.standard`；
    /// 测试可注入隔离 `UserDefaults`。绝不写入 `UserDefaults`，也不触及 Rust FFI。
    private let readPreferences: @MainActor () -> CandidateLayoutPreferences
    /// Swift 侧镜像：自上次 ``hide()`` 后面板是否仍处于同一组合。
    /// 用来判定「hidden → visible」边界（新组合开始），避免组合内重读配置。
    private var isComposing = false

    /// 横/竖排与横排固定宽度（§3）。改动即时重算已显示面板的布局。
    public var layoutPreferences: CandidateLayoutPreferences {
        didSet {
            listView.preferences = layoutPreferences
            refreshIfVisible()
        }
    }

    /// 横排是否处于展开状态（§4.1）。仅可由 ``collapseCandidates()`` /
    /// ``expandCandidates()`` / ``hide()`` 改变；``update(frame:)`` 保持不变。
    public private(set) var isExpanded = false {
        didSet {
            listView.expanded = isExpanded
            refreshIfVisible()
        }
    }

    /// 创建控制器。
    ///
    /// - Parameters:
    ///   - theme: 初始主题（否则用 ``CandidateTheme/system``）。
    ///   - preferences: 显式初始配置；`nil` 时立即从 `readPreferences` 读取。
    ///   - readPreferences: 组合边界重读配置的来源；`nil` 时读 `.standard`。
    public init(
        theme: CandidateTheme = .system,
        preferences: CandidateLayoutPreferences? = nil,
        readPreferences: (@MainActor () -> CandidateLayoutPreferences)? = nil
    ) {
        let provider = readPreferences ?? { CandidateLayoutPreferences() }
        self.readPreferences = provider
        self.theme = theme
        let initial = preferences ?? provider()
        self.layoutPreferences = initial
        self.listView.theme = theme
        self.listView.preferences = initial
    }

    /// 安装「点击 → 通知」桥：把 ``onSelect`` 设为只发布通知的闭包。
    ///
    /// 闭包仅捕获 `@MainActor` 面板自身（隐式 `Sendable`）与值类型下标，不捕获任何
    /// 非 `Sendable` 控制器，因此在本 `@MainActor` 方法内构造是数据竞争安全的。
    /// 宿主用 selector 观察者按 `object`（本面板）接收，再走各自的消费管线。
    public func installSelectNotificationBridge() {
        onSelect = { [weak self] index in
            guard let self else { return }
            NotificationCenter.default.post(
                name: CandidatePanelSelection.notificationName,
                object: self,
                userInfo: [CandidatePanelSelection.absoluteIndexKey: index]
            )
        }
    }

    /// 最近一次收到的帧；供渲染与测试观察。
    public var currentFrame: FrameSnapshot? { lastFrame }

    /// 当前候选 revision 的**真实**全表 total（spec §6）；未知时为 `nil`。
    ///
    /// `FrameSnapshot` 不携带 total；真实值由 T7 `CandidateSliceSnapshot.total`
    /// 经 T8 协调器按 candidate revision 写入（新 revision 先写 total 再 show/update）。
    /// 未知且 `hasMore` 时编号列不伪造上界，退回整批 L1 列（见 ``StableNumberMetrics/layoutTotal``）。
    public var candidateTotal: UInt32? {
        get { listView.candidateTotal }
        set {
            listView.candidateTotal = newValue
            refreshIfVisible()
        }
    }

    /// 显示/更新候选面板。
    ///
    /// 首次展示（hidden → visible）标志新组合开始，此时按 spec §3 重新读取
    /// ``CandidateLayoutPreferences``；同一组合内的后续 `show` 不重读。
    public func show(frame: FrameSnapshot, cursorRect: NSRect, targetScreen: NSScreen?) {
        beginCompositionIfNeeded()
        lastFrame = frame
        listView.message = nil
        listView.snapshot = frame
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 用新帧更新已显示的面板内容；若面板尚未显示则不做任何事。
    public func update(frame: FrameSnapshot) {
        lastFrame = frame
        listView.message = nil
        listView.snapshot = frame
        guard let panel, panel.isVisible else { return }
        refresh(panel: panel)
    }

    /// 显示一条非敏感的宿主提示（例如「词库不可用」，§9.4）。
    /// 不写 marked text、不消费按键。
    public func showMessage(_ message: String, cursorRect: NSRect, targetScreen: NSScreen?) {
        listView.snapshot = nil
        listView.message = message
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 隐藏候选面板。展开状态与组合边界一并清除（§5：本次组合结束）。
    public func hide() {
        listView.message = nil
        isExpanded = false
        isComposing = false
        panel?.orderOut(nil)
    }

    // MARK: - 组合边界（§3）

    /// 组合边界：面板由**隐藏转可见**（新组合开始）时重新读取
    /// ``CandidateLayoutPreferences``；同一组合内的 frame 更新（`update(frame:)`
    /// 或重复 `show`）**不**重读，避免布局在组合中途突变。
    ///
    /// `show` 在展示前调用本方法；测试可直接调用以验证边界而不触发 AppKit。
    ///
    /// - Returns: 本次是否为新组合开始（并因此重读了配置）。
    @discardableResult
    public func beginCompositionIfNeeded() -> Bool {
        guard !isComposing else { return false }
        isComposing = true
        applyPreferences(readPreferences())
        return true
    }

    private func applyPreferences(_ preferences: CandidateLayoutPreferences) {
        // `layoutPreferences` 的 didSet 会刷新已显示面板；值不变时跳过避免重绘。
        guard preferences != layoutPreferences else { return }
        layoutPreferences = preferences
    }

    // MARK: - 展开 / 收起（§4.1）

    /// 该指令在当前布局/状态下是否可被面板消费（§5）。
    ///
    /// 竖排不消费任何方向键：`[` / `]` 交还给系统。横排仅在状态会改变时消费
    /// （收起仅在已展开时、展开仅在已收起时），因此重复按同一键不被吞掉。
    public func directiveIsConsumable(_ directive: CandidatePanelDirective) -> Bool {
        CandidatePanelDirectiveRouting.consumes(
            directive,
            orientation: layoutPreferences.orientation,
            isExpanded: isExpanded
        )
    }

    /// 收起横排候选面板。返回是否消费了对应指令（`false` 表示应把事件交还给系统）。
    @discardableResult
    public func collapseCandidates() -> Bool {
        guard directiveIsConsumable(.collapse) else { return false }
        isExpanded = false
        return true
    }

    /// 展开横排候选面板。返回是否消费了对应指令。
    @discardableResult
    public func expandCandidates() -> Bool {
        guard directiveIsConsumable(.expand) else { return false }
        isExpanded = true
        return true
    }

    // MARK: - 内部

    private func present(cursorRect: NSRect, targetScreen: NSScreen?) {
        // 外观随时间变化重算（浅 / 深色 + Reduce Motion）。
        theme = CandidateTheme.make(
            appearance: CandidateTheme.appearance(for: NSApp?.effectiveAppearance),
            reduceMotion: CandidateTheme.systemReducesMotion
        )
        listView.theme = theme
        lastAnchor = (cursorRect, targetScreen)
        let panel = panel ?? makePanel()
        self.panel = panel
        refresh(panel: panel, cursorRect: cursorRect, targetScreen: targetScreen)
        // 非激活面板：不抢焦点，直接前置。
        panel.orderFrontRegardless()
    }

    /// 在面板可见时按最新状态重算尺寸并重绘。
    ///
    /// 用于展开/收起（§4.1）：只改 Swift 展示层，**不**触碰 Rust 状态，也不请求
    /// 新帧。尺寸变化后用最近一次锚点重新定位，保证面板仍贴合光标。
    private func refreshIfVisible() {
        guard let panel, panel.isVisible else { return }
        refresh(panel: panel, cursorRect: lastAnchor?.cursorRect, targetScreen: lastAnchor?.targetScreen)
    }

    private func refresh(panel: NSPanel) {
        refresh(panel: panel, cursorRect: nil, targetScreen: nil)
    }

    private func refresh(panel: NSPanel, cursorRect: NSRect?, targetScreen: NSScreen?) {
        let size = listView.measuredSize()
        panel.setContentSize(size)
        listView.frame = NSRect(origin: .zero, size: size)
        listView.needsDisplay = true

        if let cursorRect, !cursorRect.isEmpty {
            let screen = targetScreen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? NSRect(x: cursorRect.minX, y: 0, width: 1, height: 1)
            let placement = CandidateGeometry.placement(
                anchor: cursorRect,
                panelSize: size,
                visibleFrame: visible,
                gap: 2
            )
            panel.setFrame(placement.frame, display: false)
        }
        // 无光标矩形时保持当前 frame（例如 update 路径）。
    }

    private func makePanel() -> CandidatePanel {
        let panel = CandidatePanel(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = listView
        return panel
    }
}

/// 非激活面板：永不成为 key / main window（§7.4 / §8）。
private final class CandidatePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 候选列表自绘视图。
///
/// 使用 `isFlipped` 让行布局从顶部向下推进；单元格几何全部来自
/// ``CandidatePanelLayoutEngine``（纯值，可测试）。命中测试与 AX 均直接给出
/// **绝对**候选下标，不再自行做相对行 → 绝对下标转换。
@MainActor
final class CandidateListView: NSView {
    /// 同一行内相邻候选的水平间距。
    static let horizontalSpacing: CGFloat = 16
    /// 序号标签与候选文本之间的间距（spec §4.1）。测量与绘制共用。
    static let numberLabelSpacing: CGFloat = 6

    var snapshot: FrameSnapshot? {
        didSet { needsDisplay = true }
    }
    var message: String? {
        didSet { needsDisplay = true }
    }
    var preferences = CandidateLayoutPreferences() {
        didSet { needsDisplay = true }
    }
    var expanded = false {
        didSet { needsDisplay = true }
    }
    var theme = CandidateTheme.system {
        didSet { needsDisplay = true }
    }
    /// 真实全表 total（由 ``CandidatePanelController/candidateTotal`` 注入）。
    var candidateTotal: UInt32? {
        didSet { needsDisplay = true }
    }
    var onSelect: (@MainActor (UInt32) -> Void)?

    override var isFlipped: Bool { true }

    // MARK: 尺寸

    /// 面板期望尺寸。
    func measuredSize() -> NSSize {
        let insets = theme.contentInsets
        let messageWidth = message?.isEmpty == false ? textWidth(message ?? "", font: theme.font) : 0
        let preeditWidth = preeditText.isEmpty ? 0 : textWidth(preeditText, font: theme.font)
        var width = max(messageWidth, preeditWidth) + insets.left + insets.right

        let height: CGFloat
        if let layout = currentLayout() {
            width = max(width, layout.size.width)
            height = layout.size.height
        } else {
            height = contentTop + insets.bottom
        }

        let minimumHeight = insets.top + theme.baseLine + insets.bottom
        return NSSize(width: max(width, 40), height: max(height, minimumHeight))
    }

    // MARK: 布局

    /// 当前帧的布局；无候选时为 `nil`。
    private func currentLayout() -> CandidatePanelLayout? {
        guard let snapshot, !snapshot.candidates.isEmpty else { return nil }
        return layout(for: snapshot, column: resolveNumberColumn(for: snapshot))
    }

    /// 以**一次**解析出的编号列生成布局；测量与绘制共用同一 ``NumberColumn``。
    func layout(for snapshot: FrameSnapshot, column: NumberColumn) -> CandidatePanelLayout {
        let insets = theme.contentInsets
        let metrics = CandidateLayoutMetrics(
            baseLine: Double(theme.baseLine),
            itemSpacing: Double(theme.itemSpacing),
            horizontalSpacing: Double(Self.horizontalSpacing),
            trailingInset: Double(insets.right),
            bottomInset: Double(insets.bottom)
        )
        return CandidatePanelLayoutEngine.layout(
            items: layoutItems(for: snapshot, column: column),
            highlight: snapshot.highlight,
            preferences: preferences,
            expanded: expanded,
            metrics: metrics,
            origin: CGPoint(x: insets.left, y: contentTop)
        )
    }

    /// 一次解析出的编号列：`width` 是测量 cellWidth 与绘制正文扣减共用的唯一 W；
    /// `metrics == nil` 表示走 L1 旧路径（整批标签列）。
    struct NumberColumn: Equatable {
        var width: Double
        var metrics: StableNumberMetrics?
    }

    /// 解析当前帧的编号列（spec §6）。
    ///
    /// 真实 total 可得（注入的 ``candidateTotal`` 或 `hasMore == false` 的尾批）且字体度量
    /// 可用时用全表稳定 metrics；否则退 L1：以**整批**标签、编号同一 attributes 测出
    /// 一次列宽，测量与绘制共用，缺字体度量时用同字体安全上界，不 NaN→0。
    func resolveNumberColumn(for snapshot: FrameSnapshot) -> NumberColumn {
        resolveNumberColumn(for: snapshot, metrics: stableNumberMetrics(for: snapshot))
    }

    /// 同上，但显式给定 metrics（测试可注入 `nil` 走 L1）。
    func resolveNumberColumn(for snapshot: FrameSnapshot, metrics: StableNumberMetrics?) -> NumberColumn {
        if let metrics {
            return NumberColumn(width: metrics.columnWidth, metrics: metrics)
        }
        let labels = snapshot.candidates.indices.map { offset in
            numberLabel(snapshot.windowStart &+ UInt32(offset))
        }
        let attributes = numberAttributes(color: theme.annotationColor)
        let width = StableNumberMetrics.legacyColumnWidth(
            labels: labels,
            spacing: Double(Self.numberLabelSpacing),
            safeGlyphBound: legacyGlyphBound,
            measure: { Double(($0 as NSString).size(withAttributes: attributes).width) }
        ) ?? CandidateNumberColumn.width(labelWidths: [], spacing: Double(Self.numberLabelSpacing))
        return NumberColumn(width: width, metrics: nil)
    }

    /// L1 旧路径单字符安全上界：同字体 bounding / 最大 advance / 字号中最大的有限正值。
    private var legacyGlyphBound: Double? {
        let font = theme.font
        return [
            Double(font.boundingRectForFont.width),
            Double(font.maximumAdvancement.width),
            Double(font.pointSize)
        ].filter { $0.isFinite && $0 > 0 }.max()
    }

    /// 把帧内候选映射为布局项。
    ///
    /// **全表稳定序号列宽（2026-10-07 spec §6，Task 5）**：列宽只由真实全表
    /// `total`、字体与 scale 决定（`StableNumberMetrics`），同 revision 内不随
    /// batch / slice 变化。L1 旧路径时单元格 = 整批同一列宽 + 正文，与绘制扣减一致。
    func layoutItems(for snapshot: FrameSnapshot, column: NumberColumn) -> [CandidateLayoutItem] {
        if let metrics = column.metrics {
            let fontName = theme.font.fontName
            let fontSize = Double(theme.font.pointSize)
            return snapshot.candidates.enumerated().map { offset, candidate in
                let absolute = snapshot.windowStart &+ UInt32(offset)
                let width = StableNumberMetrics.cellWidth(
                    text: candidate.text,
                    fontPostScriptName: fontName,
                    fontSize: fontSize,
                    numberMetrics: metrics
                ) ?? (metrics.columnWidth + Double(textWidth(candidate.text, font: theme.font)))
                return CandidateLayoutItem(absoluteIndex: absolute, text: candidate.text, width: width)
            }
        }
        // 旧路径（L1 兜底）：整批同一列宽（resolveNumberColumn 已一次算好）。
        return snapshot.candidates.enumerated().map { offset, candidate in
            let absolute = snapshot.windowStart &+ UInt32(offset)
            let textWidth = Double(textWidth(candidate.text, font: theme.font))
            let width = CandidateNumberColumn.cellWidth(textWidth: textWidth, numberColumn: column.width)
            return CandidateLayoutItem(absoluteIndex: absolute, text: candidate.text, width: width)
        }
    }

    /// 当前帧的全表稳定编号度量；真实 total 未知或字体度量不可用时为 `nil`（回退 L1）。
    ///
    /// total 只取真实值（``StableNumberMetrics/layoutTotal``），**不以 `UInt32.max`
    /// 或 batch 推断伪造**。scale 取窗口 backing 因子，未挂载时退主屏、再退 1。
    func stableNumberMetrics(for snapshot: FrameSnapshot) -> StableNumberMetrics? {
        guard let total = StableNumberMetrics.layoutTotal(
            knownTotal: candidateTotal,
            windowStart: snapshot.windowStart,
            count: snapshot.candidates.count,
            hasMore: snapshot.hasMore
        ) else { return nil }
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        return StableNumberMetrics.measure(total: total, font: theme.font, scale: scale)
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        let path = NSBezierPath(roundedRect: bounds, xRadius: theme.cornerRadius, yRadius: theme.cornerRadius)
        NSColor.windowBackgroundColor.setFill()
        path.fill()

        let insets = theme.contentInsets
        var y = insets.top

        if let message, !message.isEmpty {
            drawText(
                message,
                at: NSPoint(x: insets.left, y: y),
                color: theme.annotationColor,
                font: theme.font
            )
            y += theme.baseLine
        }

        let preedit = preeditText
        if !preedit.isEmpty {
            drawText(
                preedit,
                at: NSPoint(x: insets.left, y: y),
                color: theme.annotationColor,
                font: theme.font
            )
            y += theme.baseLine
        }

        guard let snapshot, !snapshot.candidates.isEmpty else { return }
        let column = resolveNumberColumn(for: snapshot)
        let layout = layout(for: snapshot, column: column)
        let numberColumn = CGFloat(column.width)
        for cell in layout.cells {
            if cell.absoluteIndex == snapshot.highlight {
                theme.highlightColor.setFill()
                NSBezierPath(roundedRect: cell.frame.insetBy(dx: -2, dy: 0), xRadius: 4, yRadius: 4).fill()
            }
            drawNumberLabel(
                numberLabel(cell.absoluteIndex),
                at: NSPoint(x: cell.frame.minX, y: cell.frame.minY),
                color: theme.annotationColor
            )
            // 超出单元格宽度的文本尾部截断（§4）；点击命中仍以整格为准。
            let textRect = NSRect(
                x: cell.frame.minX + numberColumn,
                y: cell.frame.minY,
                width: max(cell.frame.width - numberColumn, 0),
                height: cell.frame.height
            )
            drawTruncated(text(for: cell.absoluteIndex), in: textRect, color: theme.textColor)
        }
    }

    // MARK: 命中测试

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // 命中结果已是**绝对**下标（含换行后的换算），无需再次转换。
        guard let layout = currentLayout(), let cell = layout.cell(at: point) else { return }
        onSelect?(cell.absoluteIndex)
    }

    // MARK: 辅助

    /// 预编辑回显文本：把全部段（含 committed）拼接，仅用于面板内联展示。
    private var preeditText: String {
        snapshot?.panelEchoText ?? ""
    }

    /// 单元格区域左上角的 y（消息 / 预编辑之下）。
    private var contentTop: CGFloat {
        let insets = theme.contentInsets
        var top = insets.top
        if message?.isEmpty == false { top += theme.baseLine }
        if !preeditText.isEmpty { top += theme.baseLine }
        return top
    }

    private func numberLabel(_ absolute: UInt32) -> String {
        StableNumberMetrics.label(absolute: absolute)
    }

    /// 把绝对下标映射回候选文本（`windowStart` 之后的偏移）。
    private func text(for absolute: UInt32) -> String {
        guard let snapshot, absolute >= snapshot.windowStart else { return "" }
        let offset = absolute &- snapshot.windowStart
        guard offset < UInt32(snapshot.candidates.count) else { return "" }
        return snapshot.candidates[Int(offset)].text
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// 绘制序号标签：kern = 0、ligature = 0 只作用编号（正文保现设置），
    /// 与 ``StableNumberMetrics.measure`` 的未整形 advance 求和口径一致。
    private func drawNumberLabel(_ text: String, at point: NSPoint, color: NSColor) {
        (text as NSString).draw(at: point, withAttributes: numberAttributes(color: color))
    }

    /// 编号测量与绘制共用的 attributes（同字体，kern = 0、ligature = 0）。
    private func numberAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: theme.font, .foregroundColor: color, .kern: 0, .ligature: 0]
    }

    private func drawText(_ text: String, at point: NSPoint, color: NSColor, font: NSFont) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        (text as NSString).draw(at: point, withAttributes: attributes)
    }

    /// 在给定矩形内尾部截断绘制（§4：超宽候选保留绝对下标与命中区域）。
    private func drawTruncated(_ text: String, in rect: NSRect, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: theme.font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        (text as NSString).draw(in: rect, withAttributes: attributes)
    }

    // MARK: 辅助功能（AX）

    override func accessibilityChildren() -> [Any]? {
        guard let snapshot, let layout = currentLayout() else { return [] }
        return layout.cells.map { cell in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel("\(numberLabel(cell.absoluteIndex)) \(text(for: cell.absoluteIndex))")
            element.setAccessibilitySelected(cell.absoluteIndex == snapshot.highlight)
            element.setAccessibilityFrame(screenRect(for: cell.frame))
            element.setAccessibilityParent(self)
            return element
        }
    }

    private func screenRect(for rect: CGRect) -> CGRect {
        let windowRect = convert(rect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }
}
