import AIHostBridge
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

/// chevron toggle 的跨隔离域通知契约（2026-10-11，spec §10.4）。
///
/// 与 ``CandidatePanelSelection`` 同模式：面板只发布 `object = 面板自身` 的通知，
/// 宿主按 object 过滤；不携带候选下标，不进入 ``CandidateSelectionPayload`` 管线。
public enum CandidatePanelToggle {
    /// 面板发布的 toggle 通知名。
    public static let notificationName = Notification.Name("Lingxi.CandidatePanelToggle")
}

/// chevron 按下时绑定的面板状态；hide / 换布局 / 展开态变化后旧 token 一律失效。
struct CandidatePanelToggleToken: Equatable, Sendable {
    let visible: VisibleCandidateSnapshot
    let expanded: Bool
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

    /// chevron toggle 请求回调（2026-10-11，spec §10.4）。
    /// 点击 chevron 或 AX press 时触发；不提交候选、不抢焦点。
    public var onToggleRequest: (@MainActor () -> Void)? {
        didSet { listView.onToggleRequest = onToggleRequest }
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
    /// 当前联想（Association）显示镜像：仅供 ``CandidatePanelController`` 把面板 association
    /// 投影到 `listView.association`；`listView.association` 是唯一权威，面板只读不写。
    private var associationMirror: AssociationDisplay?
    /// 最近一次定位使用的锚点（光标矩形 + 目标屏），供展开/收起后重新定位复用。
    private var lastAnchor: (cursorRect: NSRect, targetScreen: NSScreen?)?
    /// 每次「新组合开始」时重新读取配置的来源（spec §3）。默认读 `.standard`；
    /// 测试可注入隔离 `UserDefaults`。绝不写入 `UserDefaults`，也不触及 Rust FFI。
    private let readPreferences: @MainActor () -> CandidateLayoutPreferences
    /// 胶囊强调色来源（2026-10-13，spec §11.3）；每个新组合按当前客户端重新解析到 ``accent``。
    private let accentSource: CandidateAccentSource
    private var clientBundleIdentifier: String?
    private var accent: NSColor = .controlAccentColor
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
    ///   - accentSource: 客户端强调色来源；`nil` 时读真实 App bundle 与全局偏好。
    public init(
        theme: CandidateTheme = .system,
        preferences: CandidateLayoutPreferences? = nil,
        readPreferences: (@MainActor () -> CandidateLayoutPreferences)? = nil,
        accentSource: CandidateAccentSource? = nil
    ) {
        let provider = readPreferences ?? { CandidateLayoutPreferences() }
        self.readPreferences = provider
        self.accentSource = accentSource ?? CandidateAccentSource()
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

    /// 客户端切换（激活）时调用：记录其 bundle id 并解析胶囊强调色，下次展示生效。
    public func setClientBundleIdentifier(_ identifier: String?) {
        clientBundleIdentifier = identifier
        accent = accentSource.accent(forClientBundleIdentifier: identifier)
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
        return makeNavigationMeasurement(hasCorrections: listView.reservesCorrectionLeading)
    }

    /// 导航与无发布测量共用当前屏幕 scale；不推进组合或创建面板。
    var navigationScale: Double {
        Double(lastAnchor?.targetScreen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
    }

    public var visibleAbsoluteIndices: [UInt32] { listView.currentLayout()?.cells.map(\.absoluteIndex) ?? [] }

    /// 当前已注入的视口（Task 8）。
    public var currentViewport: CandidateViewport? { lastViewport }

    /// 当前已注入的全表稳定编号度量（Task 8）。
    public var currentNumberMetrics: StableNumberMetrics? { lastNumberMetrics }

    /// 最近一次收到的帧；供渲染与测试观察。
    public var currentFrame: FrameSnapshot? { lastFrame }

    /// Injects the validated association display into the separate area above candidates.
    /// The panel stores only the display value; acceptance remains owned by InputController.
    public func setAssociation(_ display: AssociationDisplay?) {
        associationMirror = display
        listView.association = display
        refreshIfVisible()
    }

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
        associationMirror = nil
        listView.association = nil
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
        // 系统强调色设置可能在两次组合之间改变；客户端声明色已按 bundle 缓存，重解析很便宜。
        accent = accentSource.accent(forClientBundleIdentifier: clientBundleIdentifier)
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
    ///
    /// 2026-10-11：若当前为行链视口，就地裁到高亮所在行（纯 Swift，不调 Rust），
    /// 避免展开态多行视口在收起后超出 1 行上限而得到空布局。
    @discardableResult
    public func collapseCandidates() -> Bool {
        guard layoutPreferences.orientation == .horizontal, isExpanded else { return false }
        trimViewportToHighlightedRow()
        isExpanded = false
        return true
    }

    private func trimViewportToHighlightedRow() {
        guard let viewport = lastViewport,
              let row = viewport.rows.first(where: { $0.start <= viewport.highlight && viewport.highlight < $0.end }),
              viewport.rows.count > 1 else { return }
        let items = viewport.items.filter { $0.absoluteIndex >= row.start && $0.absoluteIndex < row.end }
        let trimmed = CandidateViewport(start: row.start, highlight: viewport.highlight, rows: [row], items: items,
            candidateRevision: viewport.candidateRevision, layoutRevision: viewport.layoutRevision,
            availableWidth: viewport.availableWidth, spacing: viewport.spacing, packing: viewport.packing)
        lastViewport = trimmed
        listView.viewport = trimmed
        if let visible = lastVisible {
            let narrowed = visible.narrowed(to: items.map(\.absoluteIndex), highlight: visible.highlight)
            lastVisible = narrowed
            listView.visibleSnapshot = narrowed
        }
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
            reduceMotion: CandidateTheme.systemReducesMotion,
            accent: accent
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
        guard lastVisible?.accepts(payload) == true else { return false }
        onSelect?(payload)
        return true
    }

    // MARK: - chevron toggle（2026-10-11，spec §10.4）

    /// 当前组合下 chevron 的有效 token；无可见横排候选时为 nil。
    var currentToggleToken: CandidatePanelToggleToken? {
        guard layoutPreferences.orientation == .horizontal, let visible = lastVisible,
              let layout = listView.currentLayout(), layout.controlFrame != nil else { return nil }
        return CandidatePanelToggleToken(visible: visible, expanded: isExpanded)
    }

    /// mouse / AX 共用的 toggle 入口：token 与当前状态不一致（hide、重布局、
    /// 已切换）一律拒绝，不回调；从不发布候选选择。
    @discardableResult
    func dispatchToggle(_ token: CandidatePanelToggleToken) -> Bool {
        guard let current = currentToggleToken, current == token else { return false }
        onToggleRequest?()
        return true
    }

    /// 安装「chevron → 通知」桥（与 ``installSelectNotificationBridge()`` 同模式）。
    public func installToggleNotificationBridge() {
        onToggleRequest = { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: CandidatePanelToggle.notificationName, object: self)
        }
    }

    /// 宿主收到 toggle 后调用：展开态直接收起、收起态直接展开；不走键盘行移动。
    /// - Returns: 新的展开状态是否已改变。
    @discardableResult
    public func toggleExpansionFromControl() -> Bool {
        isExpanded ? collapseCandidates() : expandCandidates()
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
    static let horizontalSpacing: CGFloat = 14.75 // 2026-10-13 像素对照：14.5/14.75/15/15.25 中 N3 MAE 最低（spec §11.2-5）
    /// 横排右侧 chevron 控制区宽度（2026-10-11，spec §10.2）。// approx-2026-10-11
    static let controlWidth: CGFloat = 28
    /// 序号标签与候选文本之间的间距（spec §4.1）。测量与绘制共用。
    static let numberLabelSpacing: CGFloat = 4 // 2026-10-13 像素对照（spec §11.2-5）
    /// 正文相对行中线上移量：N3/N4 正文墨迹比几何居中高 0.5pt（2026-10-13 像素对照）。
    static let textBaselineLift: CGFloat = 0.5
    /// 联想区独立行高（spec §6.4 / plan Task 4 第 1 条）。
    ///
    /// 与普通候选同字号（theme.candidateFont），不引入新字号；高度=行高以保持
    /// **不**对候选 cell 的 hit rect 产生连锁影响：联想区占据 insets.top 之上独立空间，
    /// 候选行 layout origin 整体下移，但 cell 之间的相对几何、hit rect 完全保留。
    /// 不绘制云朵图标、不绘制复杂控件；仅一行「联想: <text> (Tab 接受)」单行文本。
    static let associationHeight: CGFloat = 22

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
    /// 当前联想（Association）显示；非 nil 时 `draw` 在候选区上方预留独立区域。
    /// `nil` 时整个联想区折叠（行高 0），不影响 hit rect、不影响现有 cell layout。
    /// **不**走 `setAssociation`/invalidate + 走 `panel.setAssociation(_:)`，避免闭包回环。
    var association: AssociationDisplay? {
        didSet { needsDisplay = true }
    }
    /// 反向引用面板（Task 8）：AX element 重建与可见集合派生需要面板本身。
    weak var panel: CandidatePanelController?

    var onSelect: (@MainActor (CandidateSelectionPayload) -> Void)?
    /// chevron toggle 请求回调（2026-10-11）。
    var onToggleRequest: (@MainActor () -> Void)?

    override var isFlipped: Bool { true }

    /// 只在当前帧显式含 correction source 时预留 leading；续写视图不使用本入口。
    var reservesCorrectionLeading: Bool {
        guard let visibleSnapshot, let snapshot,
              visibleSnapshot.generation == snapshot.generation else { return false }
        return visibleSnapshot.containsCorrections
    }

    func showsCorrectionAccent(for absolute: UInt32) -> Bool {
        reservesCorrectionLeading && visibleSnapshot?.isCorrection(absoluteIndex: absolute) == true
    }

    func correctionGeometry(for cell: CandidateCell, column: NumberColumn? = nil) -> CorrectionAccent.Geometry {
        let width = column?.width ?? snapshot.map { resolveNumberColumn(for: $0).width } ?? 0
        return CorrectionAccent.geometry(cell: cell.frame, numberColumn: CGFloat(width),
            pointSize: theme.candidateFont.pointSize,
            textHeight: ceil(theme.candidateFont.ascender - theme.candidateFont.descender),
            baselineLift: Self.textBaselineLift, reserveLeading: reservesCorrectionLeading)
    }

    // MARK: 尺寸

    /// 面板期望尺寸。
    func measuredSize() -> NSSize {
        let insets = theme.contentInsets
        let messageWidth = message?.isEmpty == false ? textWidth(message ?? "", font: theme.candidateFont) : 0
        let preeditWidth = preeditText.isEmpty ? 0 : textWidth(preeditText, font: theme.candidateFont)
        let associationWidth = association.map { display in
            let prefix = "联想: "
            let hint = "  (Tab 接受)"
            return textWidth(prefix + display.text + hint, font: theme.candidateFont)
        } ?? 0
        var width = max(messageWidth, preeditWidth, associationWidth) + insets.left + insets.right

        let height: CGFloat
        if let layout = currentLayout() {
            width = max(width, layout.size.width)
            height = layout.size.height
        } else {
            height = contentTop + insets.bottom
        }

        let minimumHeight = insets.top + theme.rowHeight + insets.bottom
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
            baseLine: Double(theme.rowHeight),
            itemSpacing: Double(theme.itemSpacing),
            horizontalSpacing: Double(Self.horizontalSpacing),
            trailingInset: Double(insets.right) + (preferences.orientation == .horizontal ? Double(Self.controlWidth) : 0),
            bottomInset: Double(insets.bottom)
        )
        let baseLayout: CandidatePanelLayout
        if let viewport, preferences.orientation == .horizontal {
            baseLayout = CandidatePanelLayoutEngine.layout(viewport: viewport, preferences: preferences,
                expanded: expanded, metrics: metrics, origin: CGPoint(x: insets.left, y: contentTop))
        } else {
            baseLayout = CandidatePanelLayoutEngine.layout(
                items: layoutItems(for: snapshot, column: column),
                highlight: snapshot.highlight,
                preferences: preferences,
                expanded: expanded,
                metrics: metrics,
                origin: CGPoint(x: insets.left, y: contentTop)
            )
        }
        // 展开网格自带 AX 收起帧与分隔/底栏几何（2026-10-13），不得用收起态 chevron 覆盖。
        guard baseLayout.footer == nil, preferences.orientation == .horizontal, !baseLayout.cells.isEmpty,
              baseLayout.size.width > Self.controlWidth else { return baseLayout }
        // chevron 固定在顶行（收起态即整行高），不随展开行数增长。
        let controlHeight = min(baseLayout.size.height, contentTop + theme.rowHeight + insets.bottom)
        let frame = CGRect(x: baseLayout.size.width - Self.controlWidth, y: 0,
                           width: Self.controlWidth, height: controlHeight)
        return CandidatePanelLayout(orientation: baseLayout.orientation, expanded: baseLayout.expanded,
            highlight: baseLayout.highlight, size: baseLayout.size, cells: baseLayout.cells,
            controlFrame: frame)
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
        let attributes = numberAttributes(color: theme.numberColor)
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
        let font = theme.numberFont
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
            let fontName = theme.candidateFont.fontName
            let fontSize = Double(theme.candidateFont.pointSize)
            return snapshot.candidates.enumerated().map { offset, candidate in
                let absolute = snapshot.windowStart &+ UInt32(offset)
                let width = StableNumberMetrics.cellWidth(
                    text: candidate.text,
                    fontPostScriptName: fontName,
                    fontSize: fontSize,
                    numberMetrics: metrics
                ) ?? (metrics.columnWidth + Double(textWidth(candidate.text, font: theme.candidateFont)))
                let leading = reservesCorrectionLeading ? Double(CorrectionAccent.textLeadingOffset(for: theme.candidateFont.pointSize)) : 0
                return CandidateLayoutItem(absoluteIndex: absolute, text: candidate.text, width: width + leading)
            }
        }
        // 旧路径（L1 兜底）：整批同一列宽（resolveNumberColumn 已一次算好）。
        return snapshot.candidates.enumerated().map { offset, candidate in
            let absolute = snapshot.windowStart &+ UInt32(offset)
            let textWidth = Double(textWidth(candidate.text, font: theme.candidateFont))
            let width = CandidateNumberColumn.cellWidth(textWidth: textWidth, numberColumn: column.width)
            let leading = reservesCorrectionLeading ? Double(CorrectionAccent.textLeadingOffset(for: theme.candidateFont.pointSize)) : 0
            return CandidateLayoutItem(absoluteIndex: absolute, text: candidate.text, width: width + leading)
        }
    }

    /// 与导航行链相同的 1–9 字体度量；不可用时回退 L1。
    func stableNumberMetrics(for snapshot: FrameSnapshot) -> StableNumberMetrics? {
        let scale = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        return StableNumberMetrics.measureCandidateNumbers(font: theme.numberFont, scale: scale)
    }

    // MARK: 绘制

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()

        // 外框：panelFill 圆角 14（approx-2026-10-11）+ 1 device pixel hairline（2026-10-13）。
        let path = NSBezierPath(roundedRect: bounds, xRadius: theme.cornerRadius, yRadius: theme.cornerRadius)
        theme.panelFill.setFill()
        path.fill()
        drawOutline()

        let insets = theme.contentInsets
        var y = insets.top

        if let message, !message.isEmpty {
            drawText(message, at: NSPoint(x: insets.left, y: y), color: theme.annotationColor, font: theme.candidateFont)
            y += theme.rowHeight
        }

        let preedit = preeditText
        if !preedit.isEmpty {
            drawText(preedit, at: NSPoint(x: insets.left, y: y), color: theme.annotationColor, font: theme.candidateFont)
            y += Self.pinyinLineHeight
        }

        // 联想区（spec §6.4 / plan Task 4 第 1 条）。
        // 候选区上方独立区域；不与候选 cell 共用 hit rect、不在数字编号槽位上、不绘制
        // 云朵图标、不绘制复杂控件；只一行「联想: <text>  (Tab 接受)」。
        if let display = association {
            let text = "联想: \(display.text)  (Tab 接受)"
            let textY = y + (Self.associationHeight - theme.candidateFont.ascender + theme.candidateFont.descender) / 2
            drawText(text, at: NSPoint(x: insets.left, y: textY),
                     color: theme.annotationColor, font: theme.candidateFont)
            y += Self.associationHeight
        }

        guard let snapshot, !snapshot.candidates.isEmpty else { return }
        let column = resolveNumberColumn(for: snapshot)
        let layout = layout(for: snapshot, column: column)
        let grid = layout.footer != nil
        if grid {
            drawDividers(layout.dividers)
            if let footer = layout.footer { drawFooter(footer) }
        }
        for cell in layout.cells {
            let selected = cell.absoluteIndex == snapshot.highlight
            if selected {
                // 不透明胶囊：高 pillHeight，圆端（radius = pillHeight / 2），行内垂直居中。
                let pill = Self.pillRect(for: cell.frame, pillHeight: theme.pillHeight, expanded: grid)
                theme.selectionFill.setFill()
                NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
            }
            if let label = layout.numberLabel(forAbsolute: cell.absoluteIndex) {
                let numberHeight = theme.numberFont.ascender - theme.numberFont.descender
                drawNumberLabel(
                    label,
                    at: NSPoint(x: cell.frame.minX, y: cell.frame.midY - numberHeight / 2),
                    color: selected ? theme.selectedTextColor : theme.numberColor
                )
            }
            let geometry = correctionGeometry(for: cell, column: column)
            if showsCorrectionAccent(for: cell.absoluteIndex), let rect = geometry.symbolRect {
                CorrectionAccent.draw(in: rect, isSelected: selected, selectedForeground: theme.selectedTextColor)
            }
            drawTruncated(text(for: cell.absoluteIndex), in: geometry.textRect,
                          color: selected ? theme.selectedTextColor : theme.textColor)
        }
        // 收起态：竖分隔 + chevron；展开态没有可见收起控件（N4 观测），control 帧只服务 AX。
        if !grid, let controlFrame = layout.controlFrame {
            theme.dividerColor.setFill()
            Self.controlSeparatorRect(controlFrame: controlFrame, rowTop: contentTop, rowHeight: theme.rowHeight).fill()
            drawChevron(in: controlFrame, expanded: layout.expanded)
        }
    }

    /// 选中胶囊几何，垂直居中于行。收起态：单元格左外扩 4pt、右外扩 6.5pt（N3 像素对照）；展开网格：
    /// 覆盖整个 span，右缘止于下一列起点前 8.5pt（N4 观测）。
    nonisolated static func pillRect(for cell: CGRect, pillHeight: CGFloat, expanded: Bool = false) -> CGRect {
        let height = min(pillHeight, cell.height)
        let right = expanded ? cell.maxX - 8.5 : cell.maxX + 6.5
        return CGRect(x: cell.minX - 4, y: cell.midY - height / 2, width: max(right - (cell.minX - 4), 0),
                      height: height)
    }

    /// chevron：公开 SF Symbol（chevron.down / chevron.up）；不可用时 NSBezierPath 折线。
    private func drawChevron(in frame: CGRect, expanded: Bool) {
        let symbol = expanded ? "chevron.up" : "chevron.down"
        let description = expanded ? "收起候选" : "展开候选"
        let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [theme.chevronColor]))
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration) {
            let size = image.size
            let rect = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                              width: size.width, height: size.height)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
            return
        }
        let half: CGFloat = 4
        let rise: CGFloat = expanded ? -2 : 2
        let line = NSBezierPath()
        line.move(to: NSPoint(x: frame.midX - half, y: frame.midY - rise))
        line.line(to: NSPoint(x: frame.midX, y: frame.midY + rise))
        line.line(to: NSPoint(x: frame.midX + half, y: frame.midY - rise))
        line.lineWidth = 1.5
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        theme.chevronColor.setStroke()
        line.stroke()
    }

    // MARK: 命中测试

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var pressedCandidate: CandidateSelectionPayload?

    override func mouseDown(with event: NSEvent) {
        beginPointerSelection(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        _ = endPointerSelection(at: convert(event.locationInWindow, from: nil))
    }

    /// 按下只捕获当帧 identity；替换后相同位置的 mouse-up 不能选择新词。
    func beginPointerSelection(at point: CGPoint) {
        pressedCandidate = nil
        guard let layout = currentLayout() else { return }
        switch layout.hit(at: point) {
        case let .candidate(cell):
            pressedCandidate = visibleSnapshot?.payload(forAbsolute: cell.absoluteIndex)
        case .toggle:
            handleClick(at: point)
        case .footer, .none:
            break
        }
    }

    @discardableResult
    func endPointerSelection(at point: CGPoint) -> Bool {
        defer { pressedCandidate = nil }
        guard let payload = pressedCandidate, let visible = visibleSnapshot, visible.accepts(payload),
              let layout = currentLayout(), case let .candidate(cell) = layout.hit(at: point),
              visible.payload(forAbsolute: cell.absoluteIndex) == payload else { return false }
        if let panel { return panel.dispatchSelection(payload) }
        onSelect?(payload)
        return true
    }

    /// 完整点击的兼容测试入口：候选 → onSelect；chevron → toggle；其它忽略。
    func handleClick(at point: CGPoint) {
        guard let layout = currentLayout() else { return }
        switch layout.hit(at: point) {
        case let .candidate(cell):
            // 优先从可见集合派生 payload（Task 8）；无 `visibleSnapshot` 按 stale 处理。
            if let visible = visibleSnapshot,
               let payload = visible.payload(forAbsolute: cell.absoluteIndex) {
                if let panel { _ = panel.dispatchSelection(payload) } else { onSelect?(payload) }
            }
        case .toggle:
            // toggle 永不发布候选；有控制器时经同一 token 闸门，与 AX press 共用。
            if let panel {
                if let token = panel.currentToggleToken { panel.dispatchToggle(token) }
            } else {
                onToggleRequest?()
            }
        case .footer, .none:
            break
        }
    }

    // MARK: 辅助

    /// 拼音辅助行仅包含 Pending/Raw；默认隐藏且不占用几何高度。
    var preeditText: String {
        guard preferences.showPinyinInPanel else { return "" }
        return snapshot?.markedText ?? ""
    }

    private static let pinyinLineHeight: CGFloat = 22

    /// 单元格区域左上角的 y（消息 / 预编辑 / 联想区之下）。
    ///
    /// 加入联想区后**整体下移** `associationHeight`，但候选行之间的相对几何、cell
    /// hit rect 全部保留——本函数只挪 layout 起点，cell frame 仍由
    /// ``CandidatePanelLayoutEngine/layout`` 决定。
    var contentTop: CGFloat {
        let insets = theme.contentInsets
        var top = insets.top
        if message?.isEmpty == false { top += theme.rowHeight }
        if !preeditText.isEmpty { top += Self.pinyinLineHeight }
        if association != nil { top += Self.associationHeight }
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
        [.font: theme.numberFont, .foregroundColor: color, .kern: 0, .ligature: 0]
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
            .font: theme.candidateFont,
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
            var elements: [NSAccessibilityElement] = layout.cells.compactMap { cell -> CandidateAccessibilityElement? in
                guard let payload = visible.payload(forAbsolute: cell.absoluteIndex) else { return nil }
                let element = CandidateAccessibilityElement(panel: panel, payload: payload)
                element.setAccessibilityLabel(accessibilityLabel(for: cell.absoluteIndex, layout: layout))
                element.setAccessibilitySelected(cell.absoluteIndex == visible.highlight)
                element.setAccessibilityFrame(screenRect(for: cell.frame))
                return element
            }
            // chevron：AX button，press 与 mouse 共用 dispatchToggle；token 绑定创建时状态。
            if let controlFrame = layout.controlFrame, let token = panel.currentToggleToken {
                let toggle = CandidateToggleAccessibilityElement(panel: panel, token: token)
                toggle.setAccessibilityFrame(screenRect(for: controlFrame))
                elements.append(toggle)
            }
            if let footer = layout.footer {
                elements.append(contentsOf: footerAccessibilityElements(footer))
            }
            return elements
        }
        guard let snapshot, let layout = currentLayout() else { return [] }
        return layout.cells.map { cell in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel(accessibilityLabel(for: cell.absoluteIndex, layout: layout))
            element.setAccessibilitySelected(cell.absoluteIndex == snapshot.highlight)
            element.setAccessibilityFrame(screenRect(for: cell.frame))
            element.setAccessibilityParent(self)
            return element
        }
    }

    /// 编号仅顶行存在；无编号时 AX 标签只读正文。
    private func accessibilityLabel(for absolute: UInt32, layout: CandidatePanelLayout) -> String {
        let text = text(for: absolute)
        let label = layout.numberLabel(forAbsolute: absolute).map { "\($0) \(text)" } ?? text
        return showsCorrectionAccent(for: absolute) ? "\(label) AI 纠错候选" : label
    }

    func screenRect(for rect: CGRect) -> CGRect {
        let windowRect = convert(rect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }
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

/// chevron AX 按钮（2026-10-11，spec §10.4）：press 经 ``CandidatePanelController/dispatchToggle(_:)``，
/// 绑定创建时 token；hide / 重布局 / 已切换后旧元素 press 返回 false 且不回调。
@MainActor
final class CandidateToggleAccessibilityElement: NSAccessibilityElement {
    private nonisolated let press: @MainActor @Sendable () -> Bool

    init(panel: CandidatePanelController, token: CandidatePanelToggleToken) {
        self.press = { [weak panel] in
            panel?.dispatchToggle(token) ?? false
        }
        super.init()
        self.setAccessibilityRole(.button)
        self.setAccessibilityLabel(token.expanded ? "收起候选" : "展开候选")
        self.setAccessibilityParent(panel.listView)
    }

    override func accessibilityPerformPress() -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { [press] in press() }
    }
}
