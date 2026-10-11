import AppKit
import Foundation
import HostSupport
import RustHostBridge

/// 候选点击的**跨隔离域**通知契约（§7.4 / Task 8）。
///
/// 面板在主线程 `mouseDown` 触发点击后，只发布一条携带**面板自身**（`object`）与
/// ``CandidateSelectionPayload``（`userInfo`）的通知；``InputController`` 以
/// selector 观察者接收。这样闭包只需捕获 `@MainActor` 面板（隐式 `Sendable`），
/// **不**捕获非 `Sendable` 的 `InputController`——避免 Swift 6 region isolation
/// 的 data-race 诊断，也无需 `@unchecked Sendable`。
///
/// 该类型为无隔离的纯命名空间，便于在非主线程的接线代码里引用常量。
public enum CandidatePanelSelection {
    /// 面板发布的选择通知名。
    public static let notificationName = Notification.Name("Lingxi.CandidatePanelSelection")
    /// `userInfo` 中选择负载的键（值为 ``CandidateSelectionPayload``）。
    public static let payloadKey = "payload"

    /// 从通知 `userInfo` 解出选择负载。
    public static func payload(from userInfo: [AnyHashable: Any]?) -> CandidateSelectionPayload? {
        userInfo?[payloadKey] as? CandidateSelectionPayload
    }
}

/// 候选窗口控制器（Task 4：真实现；Task 8：可见快照 + payload 派发）。
///
/// ## 范围
/// - 自绘的非激活 `NSPanel`（`nonactivatingPanel`，不成为 key window；键盘焦点始终
///   留在 ``InputController``，§7.4）；
/// - 定位取自 ``CandidateGeometry``（光标下方优先，不足时上方，clamp 到
///   `NSScreen.visibleFrame`，支持多屏与 Space）；
/// - 点击候选归一化为 ``CandidateSelectionPayload`` 的 ``onSelect``；
/// - 以 AX element 暴露候选文字 / 序号 / 选中态，**不依赖** panel 是否为 key window（§8）。
///
/// ## 主线程
/// 所有 `NSPanel` / AppKit 操作必须在主线程；该类整体 `@MainActor`。
@MainActor
public final class CandidatePanelController {
    /// 面板点击某候选后回调 ``CandidateSelectionPayload``（§7.4 / Task 8）。
    ///
    /// 回调在主线程（`mouseDown` / AX press）触发；payload 已绑定当帧的可见集合与
    /// session / handle identity，调用方据此判定 stale 与可见性。类型标注为
    /// `@MainActor`：宿主接线时捕获的非 `Sendable` 控制器因此不会跨隔离域发送
    /// （Swift 6 严格并发）。
    public var onSelect: (@MainActor (CandidateSelectionPayload) -> Void)? {
        didSet { listView.onSelect = onSelect }
    }

    private var panel: CandidatePanel?
    private let listViewStorage = CandidateListView()
    private var lastFrame: FrameSnapshot?
    /// 最近一次 ``show(frame:viewport:visible:numberMetrics:cursorRect:targetScreen:)``
    /// 留下的视口几何（Task 8）；隐藏或布局输入改变立即清空。
    private var lastViewport: CandidateViewport?
    /// 当帧可见快照（Task 8）：所有按下路径（mouse / AX / future sources）
    /// 都从此读取并派生 payload；构造时锁定 activation / handleIdentity /
    /// generation / candidateRevision / layoutRevision，避免跨帧借用。
    private var lastVisible: VisibleCandidateSnapshot?
    /// 当帧已注入的 T5 全表稳定编号度量（Task 8）。
    private var lastNumberMetrics: StableNumberMetrics?
    /// 会话上下文（Task 8）：activation / handleIdentity，构造 ``VisibleCandidateSnapshot``
    /// 时写入。
    private var sessionContext: CandidatePanelContext?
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
            if oldValue != layoutPreferences { clearVisibleLayout() }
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
        self.listView.panel = self
    }

    /// 安装「点击 → 通知」桥：把 ``onSelect`` 设为只发布通知的闭包。
    ///
    /// 闭包仅捕获 `@MainActor` 面板自身（隐式 `Sendable`）与值类型 payload，不捕获任何
    /// 非 `Sendable` 控制器，因此在本 `@MainActor` 方法内构造是数据竞争安全的。
    /// 宿主用 selector 观察者按 `object`（本面板）接收，再走各自的消费管线。
    public func installSelectNotificationBridge() {
        onSelect = { [weak self] payload in
            guard let self else { return }
            NotificationCenter.default.post(
                name: CandidatePanelSelection.notificationName,
                object: self,
                userInfo: [CandidatePanelSelection.payloadKey: payload]
            )
        }
    }

    /// 注入会话上下文（Task 8）：包含 `activation` 与 `handleIdentity`，供 `show(...)`
    /// 时构造 ``VisibleCandidateSnapshot``。
    public func setSessionContext(_ context: CandidatePanelContext) {
        sessionContext = context
    }

    /// 当前可见快照（Task 8）；隐藏后为 nil，旧 mouse / AX payload 不再可派发。
    public var visibleSnapshot: VisibleCandidateSnapshot? {
        guard let visible = lastVisible, let layout = listView.currentLayout() else { return nil }
        return visible.bindingNumberedRows(layout.numberedRows)
    }

    /// 只把字体与几何的纯值送到宿主队列；AppKit 对象不进入测量闭包。
    public func navigationMeasurement(total: UInt32) -> CandidateNavigationMeasurement? {
        beginCompositionIfNeeded()
        let scale = Double(lastAnchor?.targetScreen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        guard let metrics = StableNumberMetrics.measureCandidateNumbers(font: theme.font, scale: scale) else { return nil }
        return CandidateNavigationMeasurement(fontName: theme.font.fontName, fontSize: Double(theme.font.pointSize),
            numberMetrics: metrics, availableWidth: layoutPreferences.horizontalWidth - Double(theme.contentInsets.left + theme.contentInsets.right),
            spacing: Double(CandidateListView.horizontalSpacing), scale: scale)
    }

    public var visibleAbsoluteIndices: [UInt32] { listView.currentLayout()?.cells.map(\.absoluteIndex) ?? [] }

    /// 当前已注入的视口（Task 8）。
    public var currentViewport: CandidateViewport? { lastViewport }

    /// 当前已注入的全表稳定编号度量（Task 8）。
    public var currentNumberMetrics: StableNumberMetrics? { lastNumberMetrics }

    /// 最近一次收到的帧；供渲染与测试观察。
    public var currentFrame: FrameSnapshot? { lastFrame }

    /// 反查入口（Task 8）：AX element 通过此获取列表视图作为 parent。
    /// Swift 6 严格并发下候选面板整体 `@MainActor`，`listView` 内部访问也限主线程。
    var listView: CandidateListView { self.listViewStorage }

    /// 当前候选 revision 的**真实**全表 total（spec §6）；未知时为 `nil`。
    public var candidateTotal: UInt32? {
        get { listView.candidateTotal }
        set {
            listView.candidateTotal = newValue
            refreshIfVisible()
        }
    }

    /// 显示/更新候选面板（Task 8 完整版本）。
    ///
    /// `viewport` / `visible` / `numberMetrics` 由 ``CandidateNavigationCoordinator``
    /// 提供：调用方一次性传入当帧的视口几何与可见集合与 T5 度量，面板不再自行重排
    /// prefix；横排绘制只走 `viewport.rows` 与 `viewport.items`。
    ///
    /// 首次展示（hidden → visible）标志新组合开始，此时按 spec §3 重新读取
    /// ``CandidateLayoutPreferences``；同一组合内的后续 `show` 不重读。
    ///
    /// 调用方负责保证 `visible.activation / handleIdentity / candidateRevision /
    /// layoutRevision` 与本面板上下文一致，否则按下路径将派生 stale payload。
    public func show(
        frame: FrameSnapshot,
        viewport: CandidateViewport,
        visible: VisibleCandidateSnapshot,
        numberMetrics: StableNumberMetrics?,
        cursorRect: NSRect,
        targetScreen: NSScreen?
    ) {
        beginCompositionIfNeeded()
        lastFrame = frame
        lastViewport = viewport
        lastVisible = visible
        lastNumberMetrics = numberMetrics
        listView.message = nil
        listView.snapshot = frame
        listView.viewport = viewport
        listView.visibleSnapshot = visible
        listView.numberMetrics = numberMetrics
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 显示/更新候选面板（Task 8 之前的兼容入口）。
    ///
    /// 竖排与旧测试入口；未显式提供 visible 时清除旧选择快照。
    public func show(frame: FrameSnapshot, cursorRect: NSRect, targetScreen: NSScreen?, visible: VisibleCandidateSnapshot? = nil) {
        beginCompositionIfNeeded()
        lastFrame = frame
        listView.message = nil
        listView.snapshot = frame
        // 竖排保留旧布局，但仍绑定其实际可见集合。
        lastViewport = nil
        lastVisible = visible
        lastNumberMetrics = nil
        listView.viewport = nil
        listView.visibleSnapshot = visible
        listView.numberMetrics = nil
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 用新帧更新已显示的面板内容；若面板尚未显示则不做任何事。
    public func update(frame: FrameSnapshot) {
        clearVisibleLayout()
        lastFrame = frame
        listView.message = nil
        listView.snapshot = frame
        guard let panel, panel.isVisible else { return }
        refresh(panel: panel)
    }

    /// 显示一条非敏感的宿主提示（例如「词库不可用」，§9.4）。
    /// 不写 marked text、不消费按键。
    public func showMessage(_ message: String, cursorRect: NSRect, targetScreen: NSScreen?) {
        clearVisibleLayout()
        listView.snapshot = nil
        listView.message = message
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 隐藏候选面板并清除可选择集合；仅保留 lastFrame 供调试观察。
    ///
    /// 默认结束组合；偏好窗口暂时夺取焦点时传 `preserveComposition: true`，
    /// 仍使旧 click/AX 失效，但不提前读取下一组合的偏好。
    public func hide(preserveComposition: Bool = false) {
        clearVisibleLayout()
        listView.snapshot = nil
        listView.message = nil
        isExpanded = false
        if !preserveComposition { isComposing = false }
        panel?.orderOut(nil)
    }

    private func clearVisibleLayout() {
        lastVisible = nil
        lastViewport = nil
        lastNumberMetrics = nil
        listView.visibleSnapshot = nil
        listView.viewport = nil
        listView.numberMetrics = nil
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
    /// 只观察当前仍有可见候选的面板快照；程序化展开/收起不走此入口。
    public func directiveIsConsumable(_ directive: CandidatePanelDirective) -> Bool {
        CandidatePanelDirectiveRouting.consumes(
            directive,
            orientation: layoutPreferences.orientation,
            isExpanded: isExpanded,
            hasCandidates: lastVisible != nil && !(lastFrame?.candidates.isEmpty ?? true)
        )
    }

    /// 收起横排候选面板。返回是否改变了面板状态。
    @discardableResult
    public func collapseCandidates() -> Bool {
        guard layoutPreferences.orientation == .horizontal, isExpanded else { return false }
        isExpanded = false
        return true
    }

    /// 展开横排候选面板。返回是否改变了面板状态。
    @discardableResult
    public func expandCandidates() -> Bool {
        guard layoutPreferences.orientation == .horizontal, !isExpanded else { return false }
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

    // MARK: - AX 选择派发（Task 8）

    /// 公开供 ``CandidateAccessibilityElement`` 调用的 payload 发送通道
    /// （AX press 路径）。仅主线程调用。
    @discardableResult
    func dispatchSelection(_ payload: CandidateSelectionPayload) -> Bool {
        guard lastVisible?.payload(forAbsolute: payload.absoluteIndex) == payload else { return false }
        onSelect?(payload)
        return true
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
    /// 当帧视口（Task 8）：由 ``CandidatePanelController`` 在 `show(...)` 写入；
    /// 列表绘制优先按 `viewport.items` 排版，不自行重排 prefix。
    var viewport: CandidateViewport? {
        didSet { needsDisplay = true }
    }
    /// 当帧可见集合（Task 8）。
    var visibleSnapshot: VisibleCandidateSnapshot? {
        didSet { needsDisplay = true }
    }
    /// 导航与绘制共享的行内 / 页内单数字编号度量。
    var numberMetrics: StableNumberMetrics? {
        didSet { needsDisplay = true }
    }
    /// 反向引用面板（Task 8）：AX element 重建与可见集合派生需要面板本身。
    weak var panel: CandidatePanelController?

    var onSelect: (@MainActor (CandidateSelectionPayload) -> Void)?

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
    func currentLayout() -> CandidatePanelLayout? {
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
        if let viewport, preferences.orientation == .horizontal {
            return CandidatePanelLayoutEngine.layout(viewport: viewport, preferences: preferences,
                expanded: expanded, metrics: metrics, origin: CGPoint(x: insets.left, y: contentTop))
        }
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

    /// 解析行内 / 页内编号列：统一测量 1–9，total 未知也不会扩大列宽。
    /// 字体度量不可用时用相同九个标签走 L1 上界兜底，测绘共用一次列宽。
    func resolveNumberColumn(for snapshot: FrameSnapshot) -> NumberColumn {
        resolveNumberColumn(for: snapshot, metrics: numberMetrics ?? stableNumberMetrics(for: snapshot))
    }

    /// 同上，但显式给定 metrics（测试可注入 `nil` 走 L1）。
    func resolveNumberColumn(for snapshot: FrameSnapshot, metrics: StableNumberMetrics?) -> NumberColumn {
        if let metrics {
            return NumberColumn(width: metrics.columnWidth, metrics: metrics)
        }
        let labels = (0..<CandidateLayoutEngine.maximumCandidatesPerRow).map {
            StableNumberMetrics.label(absolute: UInt32($0))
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
    /// 行内 / 页内单数字列宽只由字体与 scale 决定，不随 total 或 batch 变化。
    /// L1 兜底时也共用九个标签的列宽 + 正文，与绘制扣减一致。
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

    /// 与导航行链相同的 1–9 字体度量；不可用时回退 L1。
    func stableNumberMetrics(for snapshot: FrameSnapshot) -> StableNumberMetrics? {
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        return StableNumberMetrics.measureCandidateNumbers(font: theme.font, scale: scale)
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
            y += Self.pinyinLineHeight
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
                layout.numberLabel(forAbsolute: cell.absoluteIndex) ?? "",
                at: NSPoint(x: cell.frame.minX, y: cell.frame.minY),
                color: theme.annotationColor
            )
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
        // 优先从可见集合派生 payload（Task 8）；若面板经旧入口 show 而无
        // `visibleSnapshot`，按 stale 处理（不发 payload）。
        if let visible = visibleSnapshot,
           let payload = visible.payload(forAbsolute: cell.absoluteIndex) {
            onSelect?(payload)
        }
    }

    // MARK: 辅助

    /// 拼音辅助行仅包含 Pending/Raw；默认隐藏且不占用几何高度。
    var preeditText: String {
        guard preferences.showPinyinInPanel else { return "" }
        return snapshot?.markedText ?? ""
    }

    private static let pinyinLineHeight: CGFloat = 22

    /// 单元格区域左上角的 y（消息 / 预编辑之下）。
    private var contentTop: CGFloat {
        let insets = theme.contentInsets
        var top = insets.top
        if message?.isEmpty == false { top += theme.baseLine }
        if !preeditText.isEmpty { top += Self.pinyinLineHeight }
        return top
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
        // Task 8：优先走 viewport + visible 派发的可 press AX element；
        // 旧路径（无 viewport / visible）退回只读 staticText（不参与选择）。
        if let layout = currentLayout(), let visible = visibleSnapshot, let panel = panel {
            return layout.cells.compactMap { cell -> CandidateAccessibilityElement? in
                guard let payload = visible.payload(forAbsolute: cell.absoluteIndex) else { return nil }
                let element = CandidateAccessibilityElement(panel: panel, payload: payload)
                element.setAccessibilityLabel("\(layout.numberLabel(forAbsolute: cell.absoluteIndex) ?? "") \(text(for: cell.absoluteIndex))")
                element.setAccessibilitySelected(cell.absoluteIndex == visible.highlight)
                element.setAccessibilityFrame(screenRect(for: cell.frame))
                return element
            }
        }
        guard let snapshot, let layout = currentLayout() else { return [] }
        return layout.cells.map { cell in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel("\(layout.numberLabel(forAbsolute: cell.absoluteIndex) ?? "") \(text(for: cell.absoluteIndex))")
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

/// 主线程提取的测量输入；不持有 NSFont / NSScreen / 面板。
public struct CandidateNavigationMeasurement: Equatable, Sendable {
    public let fontName: String
    public let fontSize: Double
    public let numberMetrics: StableNumberMetrics
    public let availableWidth: Double
    public let spacing: Double
    public let scale: Double
}

/// 会话上下文（Task 8）：从 `InputController` 注入到面板；用于在 `show(...)` 时
/// 构造 ``VisibleCandidateSnapshot`` 的 `activation` / `handleIdentity` 字段。
public struct CandidatePanelContext: Equatable, Sendable {
    public let activation: UInt64
    public let handleIdentity: UInt64
    public init(activation: UInt64, handleIdentity: UInt64) {
        self.activation = activation
        self.handleIdentity = handleIdentity
    }
}

/// AX 选择元素（Task 8）：持有 ``CandidateSelectionPayload``，`accessibilityPerformPress()`
/// 复用同 payload 通道；其余属性按 `staticText` 角色呈现（保留可读性与选中态）。
@MainActor
final class CandidateAccessibilityElement: NSAccessibilityElement {
    private nonisolated let press: @MainActor @Sendable () -> Bool

    init(panel: CandidatePanelController, payload: CandidateSelectionPayload) {
        self.press = { [weak panel] in
            panel?.dispatchSelection(payload) ?? false
        }
        super.init()
        self.setAccessibilityRole(.staticText)
        self.setAccessibilityLabel("候选 \(payload.absoluteIndex + 1)")
        self.setAccessibilityParent(panel.listView)
    }

    /// AX press：VoiceOver / 自动化测试触发；与 `mouseDown` 共用同一条 `onSelect` 通道。
    override func accessibilityPerformPress() -> Bool {
        // AppKit 的 AX override 为 nonisolated；非主线程请求不能同步进入 UI。
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { [press] in press() }
    }
}
