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

/// L2 候选词类型（Phase 2-3）
public enum L2SupplementType: Equatable, Sendable {
    case exact           // 精准匹配
    case correction      // 纠错（模糊音、错别字等）
    case association     // 联想续写
}

/// Phase 2-3: Convert L2SupplementType to CandidateSupplementCell.CellType
extension L2SupplementType {
    func toCellType() -> CandidateSupplementCell.CellType {
        switch self {
        case .exact: return .exact
        case .correction: return .correction
        case .association: return .association
        }
    }
}

/// L2 补充候选（2026-10-20 L2 追加/可选契约）。
///
/// Rust L2 只做**追加**：结果候选项排在完整 L1 序列之后，面板把它们画在收起横排
/// 首行 L1 候选的右侧并随内容扩展宽度（竖排 / 展开态另起补充行），**不**替换 /
/// 不挤出任何 L1 cell。
///
/// - L2 有独立选择域：身份只有不透明 `tokenID` + 发布时 `generation` + 请求
///   ``L2SelectionStamp``；**绝不**按文本反查或借 L1 绝对下标提交。
/// - 三者缺一（旧 fixture 只带 `text`/`tokenID`）即 ``isSelectable == false``：
///   仍可绘制，但鼠标 / AX / 键盘都拿不到 payload。
/// - 只由 ``CandidatePanelController/setL2Supplements(_:)`` 注入；L2 clear、hide、
///   新组合 / 新帧 generation 都会丢弃它们，``CandidatePanelController/l2Supplements``
///   始终等于「当前实际可能绘制」的集合。
public struct L2SupplementCandidate: Equatable, Sendable {
    /// 面板展示文本。
    public let text: String
    /// L2 结果候选的不透明 token id；本地英文词表候选为 0。
    public let tokenID: UInt64
    /// 发布该候选时的帧 generation；`nil` 表示旧 fixture，不可选择。
    public let generation: UInt64?
    /// L2 请求身份快照；`nil` 表示旧 fixture 或本地英文词表候选。
    public let stamp: L2SelectionStamp?
    /// 本地英文词表候选的触发组合；`nil` 表示这是云端 L2 token 候选。
    public let englishComposition: String?
    /// 候选词类型（Phase 2-3）。
    public let type: L2SupplementType

    public init(text: String, tokenID: UInt64, generation: UInt64? = nil,
                stamp: L2SelectionStamp? = nil, type: L2SupplementType = .exact) {
        self.init(text: text, tokenID: tokenID, generation: generation, stamp: stamp,
                  englishComposition: nil, type: type)
    }

    /// 本地英文词表候选：没有 Rust token，身份是「词形 + 触发它的完整组合」。
    public init(english text: String, composition: String) {
        self.init(text: text, tokenID: 0, generation: nil, stamp: nil,
                  englishComposition: composition, type: .exact)
    }

    private init(text: String, tokenID: UInt64, generation: UInt64?, stamp: L2SelectionStamp?,
                 englishComposition: String?, type: L2SupplementType) {
        self.text = text
        self.tokenID = tokenID
        self.generation = generation
        self.stamp = stamp
        self.englishComposition = englishComposition
        self.type = type
    }

    /// 是否本地英文词表候选（不经过 Rust，提交走 `commitGeneratedText`）。
    public var isEnglish: Bool { englishComposition != nil }

    /// 是否具备完整可提交身份：云端 L2 需 token/generation/stamp，英文词表需词形/组合。
    public var isSelectable: Bool {
        if let englishComposition { return !text.isEmpty && !englishComposition.isEmpty }
        guard tokenID > 0, let generation, generation > 0, let stamp else { return false }
        return stamp.requestID > 0
    }
}

/// 一次真实布局完成后的首行度量（Track B `lx_host_set_first_row_count` 的入参）。
///
/// 只在面板有可见布局、且首行 count > 0 时产生；`generation` 是产出该布局的帧
/// generation，宿主据此拒绝陈旧上报。
public struct CandidateLayoutReport: Equatable, Sendable {
    public let generation: UInt64
    public let firstRowCount: UInt32

    public init(generation: UInt64, firstRowCount: UInt32) {
        self.generation = generation
        self.firstRowCount = firstRowCount
    }
}

/// 候选面板的展示策略；`.offscreen` 保留真实布局、回调与可见状态，但把窗口置于屏幕外；`.headless` 保留布局与状态但不把窗口置前。
public enum CandidatePanelPresentation: Equatable, Sendable {
    case normal
    case offscreen
    case headless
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

    /// 真实布局完成后的首行度量回调（2026-10-20，Track B）。
    ///
    /// 只在 `show` / `update` 触发（以及展开/收起/偏好变更引起的可见刷新）并且布局
    /// 真正应用之后触发，同一 `(generation, firstRowCount)` 不重复上报，避免
    /// 「布局 → 上报 → 布局」无休止循环。回调**不**要求调用方重算布局：
    /// 面板总是先更新自己的去重记录再回调，回调内清 L2 补充候选不会反过来重报。
    public var onLayoutApplied: (@MainActor (CandidateLayoutReport) -> Void)?

    /// 最近一次已上报的首行度量（去重键）；每次上报前更新。
    private var lastLayoutReport: CandidateLayoutReport?

    // Per-controller override for tests; offscreen panels never post to the OS.
    var postCandidateAnnouncement: (@MainActor (NSWindow?, String) -> Void)?
    private var lastCandidateAnnouncementLabel: String?
    private var panel: CandidatePanel?
    private let lookupLabel = NSTextField(labelWithString: "")
    private var originalFrame: NSRect?

    public func showLookupFeedback(_ message: String?) {
        guard let message else { dismissLookupFeedback(); return }
        guard let panel, let anchor = lastAnchor,
              let screen = anchor.targetScreen ?? panel.screen ?? NSScreen.main else {
            announceLookup(message)
            dismissLookupFeedback()
            return
        }
        showLookupFeedback(message, visible: screen.visibleFrame, cursor: anchor.cursorRect)
    }

    private func announceLookup(_ message: String) {
        if let postCandidateAnnouncement { postCandidateAnnouncement(panel, message) }
        else {
            NSAccessibility.post(element: listView, notification: .announcementRequested, userInfo: [
                .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
        }
    }

    func showLookupFeedback(_ message: String, visible: NSRect, cursor: NSRect) {
        announceLookup(message)
        guard let panel, let content = panel.contentView else { return }
        let base = originalFrame ?? panel.frame
        let width: CGFloat = 104, height: CGFloat = 24
        let x = min(max(visible.minX, floor(base.midX - width / 2)), visible.maxX - width)
        let y = base.maxY <= cursor.minY ? base.minY - height : base.maxY
        let options = [NSRect(x: x, y: y, width: width, height: height),
                       NSRect(x: base.maxX, y: base.midY - height / 2, width: width, height: height),
                       NSRect(x: base.minX - width, y: base.midY - height / 2, width: width, height: height)]
        guard let region = options.first(where: {
            visible.contains($0) && ($0.maxY <= cursor.minY || $0.minY >= cursor.maxY)
        }) else { dismissLookupFeedback(); return }
        let outer = base.union(region)
        originalFrame = base
        if outer != panel.frame { panel.setFrame(outer, display: false) }
        listView.frame = base.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        lookupLabel.stringValue = message
        lookupLabel.alignment = .center
        lookupLabel.font = .systemFont(ofSize: 13)
        lookupLabel.textColor = theme.textColor
        lookupLabel.wantsLayer = true
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            lookupLabel.layer?.backgroundColor = theme.panelFill.cgColor
        }
        lookupLabel.layer?.cornerRadius = 10
        lookupLabel.frame = region.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY).insetBy(dx: 0, dy: 2)
        if lookupLabel.superview == nil { content.addSubview(lookupLabel) }
        lookupLabel.layer?.removeAllAnimations()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + 1.6
        fade.duration = 0.2
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.lookupLabel.layer?.animation(forKey: "lookup") == nil else { return }
                self.dismissLookupFeedback()
            }
        }
        lookupLabel.layer?.add(fade, forKey: "lookup")
        CATransaction.commit()
    }

    private func dismissLookupFeedback() {
        guard let originalFrame else { return }
        self.originalFrame = nil
        lookupLabel.layer?.removeAllAnimations()
        lookupLabel.removeFromSuperview()
        panel?.setFrame(originalFrame, display: false)
        listView.frame = NSRect(origin: .zero, size: originalFrame.size)
    }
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
    /// 当前生效的补充候选镜像（云端 L2 优先，其次本地英文词表）：仅供
    /// ``CandidatePanelController`` 投影到 `listView.supplements`；
    /// `listView.supplements` 是唯一权威，面板只读不写。
    private var supplementMirror: [L2SupplementCandidate] = []
    /// 云端 L2 token 候选镜像。
    private var supplementRevision: UInt64 = 0
    private var l2SupplementMirror: [L2SupplementCandidate] = []
    /// 本地英文词表候选镜像（零中文候选时的兜底，不经过 Rust）。
    private var englishSupplementMirror: [L2SupplementCandidate] = []
    /// 注入 ``supplementMirror`` 时的帧 generation：换帧/换组合即失效，
    /// 不依赖 ``PredictionCoordinator`` 的 clear 回调（L2 过期不能留在新组合上）。
    private var supplementFrameGeneration: UInt64?
    /// 当前 L2 高亮槽（`supplementMirror` 下标）；`nil` 表示高亮仍在 L1。
    private var supplementHighlightIndex: Int?
    /// lead 英文槽（raw 输入的**整词精确**命中）：画在 L1 第一格之前，与补充槽完全独立。
    ///
    /// 与补充槽的区别只在注入策略：中文候选已覆盖完整 raw composition 时 lead 仍可共存
    /// （原生行为：`app` 先给英文，同时保留中文候选），而前缀兜底仍要求无完整中文候选。
    private var leadEnglishMirror: L2SupplementCandidate?
    /// lead 英文槽是否持有键盘焦点；整词精确命中注入时默认为真。
    private var leadEnglishFocused = false
    /// 最近一次定位使用的锚点（光标矩形 + 目标屏），供展开/收起后重新定位复用。
    private var lastAnchor: (cursorRect: NSRect, targetScreen: NSScreen?)?
    /// 每次「新组合开始」时重新读取配置的来源（spec §3）。默认读 `.standard`；
    /// 测试可注入隔离 `UserDefaults`。绝不写入 `UserDefaults`，也不触及 Rust FFI。
    private let readPreferences: @MainActor () -> CandidateLayoutPreferences
    /// 胶囊强调色来源（2026-10-13，spec §11.3）；每个新组合按当前客户端重新解析到 ``accent``。
    private let accentSource: CandidateAccentSource
    private let presentation: CandidatePanelPresentation
    private var clientBundleIdentifier: String?
    private var accent: NSColor = .controlAccentColor
    /// Swift 侧镜像：自上次 ``hide()`` 后面板是否仍处于同一组合。
    /// 用来判定「hidden → visible」边界（新组合开始），避免组合内重读配置。
    private var isComposing = false

    /// 横/竖排与横排固定宽度（§3）。改动即时重算已显示面板的布局。
    public var layoutPreferences: CandidateLayoutPreferences {
        didSet {
            if oldValue != layoutPreferences { clearVisibleLayout() }
            if layoutPreferences.orientation == .vertical && isExpanded {
                l2SupplementMirror = []
                isExpanded = false
            }
            listView.preferences = layoutPreferences
            refreshIfVisible()
        }
    }

    public var localPageSize = CandidateLayoutEngine.maximumLocalColumns
    /// 新增首选占独立展示槽，已有 L1 的稳定移动不增加槽位。
    public var additionalPromotion = false
    private(set) var expansionAnchor: UInt32 = 0
    private var suspendedFirstRow: [UInt32] = []
    private var screenAvailableHeight: CGFloat?
    var expandedRowLimit: Int {
        guard let height = screenAvailableHeight else { return CandidateLayoutEngine.expandedRows }
        let overhead = CandidateExpandedGrid.height(originY: Double(listView.contentTop), rowCount: 0,
                                                     rowHeight: Double(listView.theme.rowHeight))
        let rows = (Double(height) - overhead) / max(1, Double(listView.theme.rowHeight))
        return Int(max(1, min(Double(CandidateLayoutEngine.expandedRows), rows)))
    }

    /// 横排收展切换同时退休旧指针和读屏目标。
    public private(set) var isExpanded = false {
        didSet {
            guard oldValue != isExpanded else { return }
            supplementRevision &+= 1
            listView.cancelPointerSelection()
            listView.clearAccessibilityChildren()
            supplementHighlightIndex = nil
            applyEffectiveSupplements(refresh: false)
            listView.expanded = isExpanded
            // hide() has already cleared the content. Do not resize the window to an
            // empty layout just before withdrawing it from the window server.
            if listView.snapshot != nil || listView.message != nil { refreshIfVisible() }
        }
    }

    /// 光标所在屏幕的可用宽度（logical point）——本次展示的硬上限。
    ///
    /// 只作为几何约束参与测量 / 布局 / 绘制 / 导航视口；**绝不**写回
    /// ``layoutPreferences``（用户配置）或 `UserDefaults`。
    public private(set) var screenAvailableWidth: CGFloat?

    /// 在屏幕约束下实际生效的配置；屏幕过窄（无法有效布局）时返回 `nil`。
    public var effectiveLayoutPreferences: CandidateLayoutPreferences? {
        layoutPreferences.constrained(toAvailableWidth: screenAvailableWidth.map(Double.init))
    }

    /// 设置本次展示的屏幕宽度约束（光标所在屏幕的 `visibleFrame.width`）。
    ///
    /// 必须在本帧的导航测量与首次绘制**之前**调用，否则导航视口宽度与真实绘制
    /// 宽度不一致（hit / 绘制 / AX 三套几何分叉）。
    ///
    /// - Returns: `false` 表示该屏幕过窄（< ``CandidateScreenConstraint/minimumUsableWidth``）、
    ///   无法产生合法几何：调用方必须 fail-closed（隐藏面板），不得强行布局。
    @discardableResult
    public func prepareScreenConstraint(availableWidth: CGFloat?, availableHeight: CGFloat? = nil) -> Bool {
        screenAvailableHeight = availableHeight.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let usable = availableWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        screenAvailableWidth = usable
        listView.enforceScreenWidthLimit = true
        listView.screenWidthLimit = usable
        guard let usable else { return true }
        return CandidateScreenConstraint.effectiveHorizontalWidth(
            userWidth: layoutPreferences.horizontalWidth, availableWidth: Double(usable)
        ) != nil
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
        accentSource: CandidateAccentSource? = nil,
        presentation: CandidatePanelPresentation = .normal
    ) {
        let provider = readPreferences ?? { CandidateLayoutPreferences() }
        self.readPreferences = provider
        self.accentSource = accentSource ?? CandidateAccentSource()
        self.presentation = presentation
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

    /// 当前真实绘制首行候选的显示绝对下标（首行去重口径；只读，不改变选择域）。
    public var firstRowAbsoluteIndices: [UInt32] { listView.firstRowAbsoluteIndices }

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

    /// 注入当前 L2 只读补充候选（追加到收起横排首行右侧，并按需扩展面板宽度）。
    ///
    /// 面板只保存展示值：没有编号、没有 hit rect、不会产生 ``CandidateSelectionPayload``，
    /// 也不改写 L1 的 cell / 编号 / 宽度约束；空数组等价于清除（L2 clear）。
    ///
    /// 只有「收起横排」能画补充候选：竖排 / 展开态下注入会被丢弃（保持
    /// ``l2Supplements`` 与画面一致，不静默存着却不画）。
    public func setL2Supplements(_ supplements: [L2SupplementCandidate]) {
        guard !isExpanded || supplements.isEmpty else { return }
        // 注入即闭合：空文本、非正 token、重复 token 与第 3 项之后一律丢弃；
        // 缺 generation/stamp 的旧 fixture 保留展示但不可选择。
        var accepted: [L2SupplementCandidate] = []
        var seenTokens: Set<UInt64> = []
        for supplement in supplements where accepted.count < 2 {
            guard !supplement.isEnglish, !supplement.text.isEmpty, supplement.tokenID > 0,
                  seenTokens.insert(supplement.tokenID).inserted else { continue }
            accepted.append(supplement)
        }
        guard accepted != l2SupplementMirror else { return }
        l2SupplementMirror = accepted
        applyEffectiveSupplements()
    }

    /// 注入本地英文词表补充候选（完整拼音零中文候选时的兜底）。
    ///
    /// 与云端 L2 共用同一套补充槽渲染 / 高亮 / 提交路径；云端 L2 存在时英文候选
    /// 一律让位，两套来源不会同时出现在面板上。传空数组即清除。
    public func setEnglishSupplements(_ supplements: [L2SupplementCandidate]) {
        applyEnglishSupplements(supplements, refresh: true)
    }

    private func applyEnglishSupplements(_ supplements: [L2SupplementCandidate], refresh: Bool) {
        var accepted: [L2SupplementCandidate] = []
        var seenTexts: Set<String> = []
        for supplement in supplements where accepted.count < 2 {
            guard supplement.isEnglish, !supplement.text.isEmpty,
                  seenTexts.insert(supplement.text).inserted else { continue }
            accepted.append(supplement)
        }
        guard accepted != englishSupplementMirror else { return }
        englishSupplementMirror = accepted
        applyEffectiveSupplements(refresh: refresh)
    }

    // MARK: - lead 英文槽（整词精确命中）

    /// 注入 / 清除 lead 英文槽：raw 输入与词库中某个英文词**完整相等**时的那一条。
    ///
    /// 与 ``setEnglishSupplements(_:)`` 的策略差异是本方法存在的唯一理由：
    /// - 中文候选覆盖了完整 raw composition（`frame.suppressesEnglishSupplements == true`）时，
    ///   **前缀**英文兜底必须让位，但**整词精确**命中仍以英文为先（原生截图行为）；
    /// - 因此 lead 由 `InputController` 单独注入，面板不参与「是否该给英文」的判定。
    ///
    /// 面板侧只做展示约束：画在 L1 第一格之前、占展示序号 1；不进入 `cells` /
    /// `numberedRows` / `firstRowCount`，不改写任何 L1 身份，也不影响补充槽。
    /// 传 `nil` 即清除；非英文 / 空文本 / 缺组合的候选被忽略。
    public func setLeadEnglish(_ candidate: L2SupplementCandidate?) {
        applyLeadEnglish(candidate, refresh: true)
    }

    private func applyLeadEnglish(_ candidate: L2SupplementCandidate?, refresh: Bool) {
        var accepted: L2SupplementCandidate?
        if let candidate, candidate.isEnglish, !candidate.text.isEmpty,
           candidate.englishComposition?.isEmpty == false {
            accepted = candidate
        }
        if accepted != nil {
            supplementHighlightIndex = nil
            listView.l2Highlight = nil
        }
        guard accepted != leadEnglishMirror else {
            if accepted != nil {
                leadEnglishFocused = true
                listView.leadEnglishHighlight = true
            }
            return
        }
        leadEnglishMirror = accepted
        leadEnglishFocused = accepted != nil
        if accepted != nil {
            supplementFrameGeneration = lastFrame?.generation
        }
        listView.leadEnglish = accepted
        listView.leadEnglishHighlight = leadEnglishFocused
        if refresh { refreshIfVisible() }
    }

    /// 当前 lead 英文槽（测试与诊断用）；`nil` 表示没有整词精确命中。
    public var leadEnglish: L2SupplementCandidate? { leadEnglishMirror }

    /// 是否存在 lead 英文槽。
    public var hasLeadEnglish: Bool { leadEnglishMirror != nil }

    /// lead 英文槽是否当前持有键盘焦点。
    public var isLeadEnglishFocused: Bool { leadEnglishMirror != nil && leadEnglishFocused }

    /// 设置 lead 英文槽焦点；清除时焦点交回 L1（不制造不可见高亮）。
    public func setLeadEnglishHighlight(_ focused: Bool) {
        let next = focused && leadEnglishMirror != nil
        guard next != leadEnglishFocused else { return }
        leadEnglishFocused = next
        if next {
            supplementHighlightIndex = nil
            listView.l2Highlight = nil
        }
        listView.leadEnglishHighlight = next
        refreshIfVisible()
    }

    /// lead 英文槽的选择载荷：身份是「词形 + 完整 raw 组合 + 当帧 generation」。
    ///
    /// 以下任一不成立即 `nil`：未注入 / 缺完整身份 / 当前布局没画出 lead / 布局文本与
    /// 注入文本不一致（重排后旧槽）。与补充槽同域（``CandidateSelectionPayload/isSupplement``），
    /// 提交仍走 `InputController.selectEnglishCandidate`，绝不走 Rust select。
    public func leadSelectionPayload() -> CandidateSelectionPayload? {
        guard let lead = leadEnglishMirror, lead.isSelectable,
              let composition = lead.englishComposition,
              let generation = lead.generation ?? lastFrame?.generation,
              let layout = listView.currentLayout(),
              let cell = layout.leadCell, cell.text == lead.text else { return nil }
        let context = sessionContext ?? CandidatePanelContext(activation: 0, handleIdentity: 0)
        return CandidateSelectionPayload(
            activation: context.activation,
            handleIdentity: context.handleIdentity,
            generation: generation,
            text: lead.text,
            composition: composition
        )
    }

    /// 重算生效的补充槽：云端 L2 优先，其次本地英文词表。
    private func applyEffectiveSupplements(refresh: Bool = true) {
        let effective = isExpanded || l2SupplementMirror.isEmpty ? englishSupplementMirror : l2SupplementMirror
        guard !effective.isEmpty else {
            supplementMirror = []
            supplementHighlightIndex = nil
            listView.l2Highlight = nil
            listView.supplements = []
            if refresh { refreshIfVisible() }
            return
        }
        supplementMirror = effective
        if leadEnglishFocused {
            supplementHighlightIndex = nil
            listView.l2Highlight = nil
        } else {
            supplementHighlightIndex = supplementHighlightIndex.flatMap { effective.indices.contains($0) ? $0 : nil }
        }
        supplementFrameGeneration = lastFrame?.generation
        listView.supplements = effective
        listView.l2Highlight = supplementHighlightIndex
        if refresh { refreshIfVisible() }
    }

    /// 丢弃已注入的补充候选（不触发重绘；调用方负责刷新）。
    private func discardSupplements() {
        supplementFrameGeneration = nil
        suspendedFirstRow = []
        supplementHighlightIndex = nil
        listView.l2Highlight = nil
        l2SupplementMirror = []
        englishSupplementMirror = []
        // lead 英文槽与补充槽同寿：hide / L2 clear / 换帧 / 换组合一律丢弃，绝不「存着不画」。
        leadEnglishMirror = nil
        leadEnglishFocused = false
        listView.leadEnglish = nil
        listView.leadEnglishHighlight = false
        guard !supplementMirror.isEmpty || !listView.supplements.isEmpty else { return }
        supplementMirror = []
        listView.supplements = []
    }

    /// 新组合或新帧 generation 到来时丢弃旧补充候选（含 lead 英文槽）。
    ///
    /// 同一组合、同一 generation 的普通 frame 更新（重复 `show` / `update`）保留它们。
    private func dropStaleSupplements(for generation: UInt64, newComposition: Bool) {
        guard !l2SupplementMirror.isEmpty || !supplementMirror.isEmpty || leadEnglishMirror != nil else { return }
        guard newComposition || supplementFrameGeneration != generation else { return }
        discardSupplements()
    }

    /// 当前已注入的 L2 补充候选（测试与诊断用）。
    public var l2Supplements: [L2SupplementCandidate] { supplementMirror }

    /// 当前补充槽是否由**云端 L2** 提供（而不是本地英语词表）。
    ///
    /// 两套来源共享同一展示 / 高亮域，但焦点归属不同：云端 L2 存在时英语注入
    /// 绝不能改写补充槽高亮（否则重绘会抹掉用户刚 Tab 到的 L2 焦点）。
    public var hasCloudL2Supplements: Bool { !isExpanded && !l2SupplementMirror.isEmpty }

    /// 是否处于 supplement-only 布局：零中文候选，面板只画补充槽，没有可见 L1 快照。
    public var isSupplementOnlyLayout: Bool {
        visibleSnapshot == nil && !supplementMirror.isEmpty && listView.currentLayout() != nil
    }

    /// 当前 L2 高亮槽下标；`nil` 表示键盘高亮仍在 L1。
    public var l2Highlight: Int? { supplementHighlightIndex }

    /// 设置 / 清除 L2 补充槽高亮（InputController 用 Tab 跨域时调用）。
    ///
    /// 只影响补充槽的选中胶囊与 AX 选中态，**不**改动 L1 的 `highlight`、cell 几何、
    /// 编号或 payload。越界下标被忽略（不制造不可见高亮）。
    public func setL2Highlight(_ index: Int?) {
        if let index {
            guard supplementMirror.indices.contains(index) else { return }
            leadEnglishFocused = false
            listView.leadEnglishHighlight = false
        }
        supplementHighlightIndex = index
        listView.l2Highlight = index
        refreshIfVisible()
    }

    /// 取补充槽位的选择载荷（InputController 的 Space / 数字键 / 点击提交入口）。
    ///
    /// 云端 L2 身份全部来自 L2 域：`tokenID` + 注入时 `generation` + 请求
    /// ``L2SelectionStamp``；`absoluteIndex` 固定为 `UInt32.max`，绝不混入 L1 下标、
    /// 绝不按文本反查。本地英文词表身份是「词形 + 完整组合」，零中文候选时也能派生
    /// （不依赖 `lastVisible`）。
    /// 以下任一不成立即返回 `nil`（不可选择）：
    /// - 槽位下标越界 / 该槽缺身份；
    /// - 当前布局没有真的画出该补充槽（未显示、被宽度裁掉）；
    /// - 注入 generation 与当前帧 generation 不一致（跨帧 / 换组合旧槽）。
    public func l2SelectionPayload(at index: Int) -> CandidateSelectionPayload? {
        guard supplementMirror.indices.contains(index),
              supplementMirror[index].isSelectable,
              let layout = listView.currentLayout(),
              layout.supplementCells.contains(where: { $0.index == index }) else { return nil }
        let supplement = supplementMirror[index]
        let generation = supplement.generation ?? lastFrame?.generation
        guard let generation else { return nil }
        if let composition = supplement.englishComposition {
            // 英文补充槽的身份就是「词形 + 完整组合 + 当帧 generation」；零中文候选时
            // 还没有 visible snapshot（面板展示的是 supplement-only 布局），所以不依赖它。
            // 会话上下文缺失时用零 activation 占位：提交前仍会校验 generation 与组合。
            let context = sessionContext
                ?? CandidatePanelContext(activation: 0, handleIdentity: 0)
            return CandidateSelectionPayload(
                activation: context.activation,
                handleIdentity: context.handleIdentity,
                generation: generation,
                text: supplement.text,
                composition: composition
            )
        }
        guard let stamp = supplement.stamp,
              let visible = lastVisible,
              visible.generation == generation else { return nil }
        return CandidateSelectionPayload(
            activation: visible.activation,
            handleIdentity: visible.handleIdentity,
            generation: visible.generation,
            candidateRevision: visible.candidateRevision,
            layoutRevision: visible.layoutRevision,
            tokenID: supplement.tokenID,
            tokenGeneration: generation,
            stamp: stamp, supplementRevision: supplementRevision
        )
    }

    /// 按当前实际绘制的高亮行 L1 + L2 补充候选组成统一数字槽位。
    ///
    /// L1 仍由可见快照按绝对下标生成 payload；L2 仍由独立 token / generation / stamp
    /// 生成 payload。这个方法只统一可见顺序，不合并两套身份域。
    public func visibleSelectionPayload(forSlot slot: UInt8) -> CandidateSelectionPayload? {
        guard slot < 10, let layout = listView.currentLayout() else { return nil }
        // 数字键槽位与绘制端数字标签共用 ``CandidatePanelLayout/presentationOrder``：
        // lead 英文槽占 1 号 → 当前 L1 行 → 追加的补充槽。零中文候选时没有可见快照，
        // L1 段落自然为空集，编号从补充槽开始（与旧行为一致）。
        switch layout.presentationTarget(forSlot: slot) {
        case .lead:
            return leadSelectionPayload()
        case let .candidate(absolute):
            return visibleSnapshot?.payload(forAbsolute: absolute)
        case let .supplement(index):
            return l2SelectionPayload(at: index)
        case nil:
            return nil
        }
    }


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
        targetScreen: NSScreen?,
        visibleFrame: NSRect? = nil
    ) {
        let newComposition = beginCompositionIfNeeded()
        dropStaleSupplements(for: frame.generation, newComposition: newComposition)
        lastFrame = frame
        lastViewport = viewport
        lastVisible = visible
        CandidatePanelDebugTrace.write("[panel.show.viewport] rows=\(viewport.rows.count) items=\(viewport.items.count) expanded=\(isExpanded) visibleRows=\(visible.numberedRows?.count ?? -1) generation=\(frame.generation)")
        lastNumberMetrics = numberMetrics
        listView.message = nil
        listView.snapshot = frame
        listView.viewport = viewport
        listView.visibleSnapshot = visible
        listView.numberMetrics = numberMetrics
        present(cursorRect: cursorRect, targetScreen: targetScreen, visibleFrame: visibleFrame)
    }

    /// 显示/更新候选面板（Task 8 之前的兼容入口）。
    ///
    /// 竖排与旧测试入口；未显式提供 visible 时清除旧选择快照。
    public func show(frame: FrameSnapshot, cursorRect: NSRect, targetScreen: NSScreen?, visible: VisibleCandidateSnapshot? = nil) {
        prepareLegacyFrame(frame, visible: visible)
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// Measure the vertical cells before binding their selection IDs. Only present the bound frame.
    public func prepareVertical(frame: FrameSnapshot) -> [UInt32] {
        prepareLegacyFrame(frame, visible: nil)
        updateTheme()
        return visibleAbsoluteIndices
    }

    public func presentVertical(visible: VisibleCandidateSnapshot, cursorRect: NSRect, targetScreen: NSScreen?,
                                visibleFrame: NSRect?) {
        guard lastFrame?.generation == visible.generation else { return }
        lastVisible = visible
        listView.visibleSnapshot = visible
        present(cursorRect: cursorRect, targetScreen: targetScreen, visibleFrame: visibleFrame, themePrepared: true)
    }

    private func prepareLegacyFrame(_ frame: FrameSnapshot, visible: VisibleCandidateSnapshot?) {
        let newComposition = beginCompositionIfNeeded()
        dropStaleSupplements(for: frame.generation, newComposition: newComposition)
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
    }

    /// 用新帧更新已显示的面板内容；若面板尚未显示则不做任何事。
    public func update(frame: FrameSnapshot) {
        // Preserve the AX identity of unchanged read-only candidates on the legacy path.
        if lastVisible != nil || lastViewport != nil { clearVisibleLayout() }
        dropStaleSupplements(for: frame.generation, newComposition: false)
        lastFrame = frame
        listView.message = nil
        listView.snapshot = frame
        guard let panel, panel.isVisible else { return }
        refresh(panel: panel, cursorRect: nil, targetScreen: nil)
        notifyVisibleLayout()
    }

    /// Shift ASCII 组合专用的单次面板更新：先安装帧和英文槽，再只做一次布局/定位。
    public func showShiftASCIIComposition(
        frame: FrameSnapshot,
        cursorRect: NSRect,
        targetScreen: NSScreen?,
        lead: L2SupplementCandidate?,
        supplements: [L2SupplementCandidate]
    ) {
        let newComposition = beginCompositionIfNeeded()
        dropStaleSupplements(for: frame.generation, newComposition: newComposition)
        lastFrame = frame
        listView.message = nil
        listView.snapshot = frame
        lastViewport = nil
        lastVisible = nil
        lastNumberMetrics = nil
        listView.viewport = nil
        listView.visibleSnapshot = nil
        listView.numberMetrics = nil
        applyLeadEnglish(lead, refresh: false)
        applyEnglishSupplements(supplements, refresh: false)
        if leadEnglishMirror == nil, !supplementMirror.isEmpty {
            supplementHighlightIndex = 0
            listView.l2Highlight = 0
        }
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 显示一条非敏感的宿主提示（例如「词库不可用」，§9.4）。
    /// 不写 marked text、不消费按键。
    public func showMessage(_ message: String, cursorRect: NSRect, targetScreen: NSScreen?) {
        clearVisibleLayout()
        // 提示态不画候选，补充候选也不保留，避免「存着不画」。
        discardSupplements()
        listView.snapshot = nil
        listView.message = message
        present(cursorRect: cursorRect, targetScreen: targetScreen)
    }

    /// 隐藏候选面板并清除可选择集合；仅保留 lastFrame 供调试观察。
    ///
    /// 默认结束组合；偏好窗口暂时夺取焦点时传 `preserveComposition: true`，
    /// 仍使旧 click/AX 失效，但不提前读取下一组合的偏好。
    public func hide(preserveComposition: Bool = false) {
        dismissLookupFeedback()
        lastCandidateAnnouncementLabel = nil
        clearVisibleLayout()
        discardSupplements()
        listView.snapshot = nil
        listView.message = nil
        isExpanded = false
        CandidatePanelDebugTrace.write("[panel.hide] preserve=\(preserveComposition) expanded=false")
        if !preserveComposition { isComposing = false }
        panel?.orderOut(nil)
    }

    private func clearVisibleLayout() {
        listView.clearAccessibilityChildren()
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
        lastCandidateAnnouncementLabel = nil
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
    /// 组合态保留方括号的所有权；只有实际存在候选时才允许展开、收拢或翻页。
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
        if suspendedFirstRow != firstRowAbsoluteIndices { l2SupplementMirror = [] }
        suspendedFirstRow = []
        expansionAnchor = 0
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
            availableWidth: viewport.availableWidth, spacing: viewport.spacing, packing: viewport.packing,
            columnFrames: viewport.columnFrames)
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
        // 仅暂停同帧的独立补充。换帧、撤权和用户导航会清除它。
        expansionAnchor = lastViewport?.start ?? lastFrame?.windowStart ?? 0
        suspendedFirstRow = firstRowAbsoluteIndices
        isExpanded = true
        CandidatePanelDebugTrace.write("[panel.expand] expanded=true rows=\(lastViewport?.rows.count ?? -1)")
        return true
    }

    // MARK: - 内部

    private func updateTheme() {
        // 外观随时间变化重算（浅 / 深色 + Reduce Motion）。
        theme = CandidateTheme.make(
            appearance: CandidateTheme.appearance(for: NSApp?.effectiveAppearance),
            reduceMotion: CandidateTheme.systemReducesMotion,
            accent: accent
        )
        listView.theme = theme
    }

    private func present(cursorRect: NSRect, targetScreen: NSScreen?, visibleFrame: NSRect? = nil, themePrepared: Bool = false) {
        if !themePrepared { updateTheme() }
        lastAnchor = (cursorRect, targetScreen)
        let panel = panel ?? makePanel()
        self.panel = panel
        refresh(panel: panel, cursorRect: cursorRect, targetScreen: targetScreen, visibleFrame: visibleFrame)
        // 非激活面板：不抢焦点，直接前置；测试可保留真实布局而跳过此副作用。
        if presentation != .headless {
            panel.orderFrontRegardless()
        }
        // A report can synchronously hide the panel. Never order it front after that callback.
        notifyVisibleLayout()
    }

    /// 在面板可见时按最新状态重算尺寸并重绘。
    private func refreshIfVisible() {
        guard let panel, panel.isVisible else { return }
        refresh(panel: panel, cursorRect: lastAnchor?.cursorRect, targetScreen: lastAnchor?.targetScreen)
        notifyVisibleLayout()
    }

    private func refresh(panel: NSPanel, cursorRect: NSRect?, targetScreen: NSScreen?, visibleFrame: NSRect? = nil) {
        let bounds = visibleFrame ?? targetScreen?.visibleFrame
        // L2 可超过 L1 的用户宽度，但与 L1、消息/预编辑共用实际屏幕边界。
        if let width = bounds?.width {
            screenAvailableWidth = width
            listView.enforceScreenWidthLimit = true
            listView.screenWidthLimit = width
        }
        dismissLookupFeedback()
        let size = listView.measuredSize()
        // The borderless panel's frame and content have identical sizes.
        var frame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        // A caret may be a zero-width line. CGRect.isEmpty would skip repositioning it
        // after L2 grows the window, leaving candidates and the chevron off screen.
        if let cursorRect, cursorRect.height > 0 {
            let visible = bounds ?? NSScreen.main?.visibleFrame ?? NSRect(x: cursorRect.minX, y: 0, width: 1, height: 1)
            let placement = CandidateGeometry.placement(
                anchor: cursorRect,
                panelSize: size,
                visibleFrame: visible,
                gap: 2
            )
            frame = placement.frame
        }
        if presentation == .offscreen { frame.origin = NSPoint(x: -10_000, y: -10_000) }
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let content = NSRect(origin: .zero, size: size)
        if listView.frame != content { listView.frame = content }
        listView.needsDisplay = true
    }

    private func notifyVisibleLayout() {
        reportLayoutApplied()
        announceHighlightedCandidate()
    }

    /// 布局已应用后上报真实首行 L1 条数（Track B 度量）。
    ///
    /// 有效组合没有 L1 时尚无单元布局，显式上报 0，避免与未度量混淆。
    private func reportLayoutApplied() {
        guard let panel, panel.isVisible, let snapshot = listView.snapshot else { return }
        let count: UInt32
        if snapshot.candidates.isEmpty {
            guard snapshot.windowStart == 0, !snapshot.hasMore, !snapshot.truncated,
                  snapshot.error == nil, !snapshot.markedText.isEmpty else { return }
            count = 0
        } else {
            guard let layout = listView.currentLayout(), layout.firstRowCount > 0 else { return }
            count = layout.firstRowCount
        }
        let report = CandidateLayoutReport(generation: snapshot.generation, firstRowCount: count)
        guard report != lastLayoutReport else { return }
        lastLayoutReport = report
        onLayoutApplied?(report)
    }

    /// 播报高亮候选；没有候选时播报无匹配提示。
    private func announceHighlightedCandidate() {
        guard let panel, panel.isVisible,
              postCandidateAnnouncement != nil || (presentation == .normal && NSWorkspace.shared.isVoiceOverEnabled),
              let element = listView.highlightedAccessibilityCandidate() ?? listView.noticeAccessibilityElement(),
              let label = element.accessibilityLabel(), !label.isEmpty else {
            lastCandidateAnnouncementLabel = nil
            return
        }
        // Binding a selection snapshot can replace the AX child without changing what VoiceOver should read.
        guard lastCandidateAnnouncementLabel != label else { return }
        lastCandidateAnnouncementLabel = label
        if let postCandidateAnnouncement {
            postCandidateAnnouncement(panel, label)
        } else {
            NSAccessibility.post(element: element, notification: .announcementRequested, userInfo: [
                .announcement: label,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ])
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
        panel.animationBehavior = .none
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = NSView(frame: panel.frame)
        panel.contentView = content
        content.addSubview(listView)
        return panel
    }

    // MARK: - AX 选择派发（Task 8）

    /// 公开供 ``CandidateAccessibilityElement`` 调用的 payload 发送通道
    /// （AX press 路径）。仅主线程调用。
    @discardableResult
    func dispatchSelection(_ payload: CandidateSelectionPayload) -> Bool {
        if payload.isSupplement {
            // 补充槽与 lead 英文槽同域（`.english`），但身份来源不同：任一当前载荷与之
            // 完全相等才派发，跨帧 / 重排后的旧载荷一律拒绝。
            guard let layout = listView.currentLayout(),
                  layout.supplementCells.contains(where: { l2SelectionPayload(at: $0.index) == payload })
                  || (layout.leadCell != nil && leadSelectionPayload() == payload)
            else { return false }
            onSelect?(payload)
            return true
        }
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
    /// L2 补充候选星标与文本之间的间距。
    static let supplementStarSpacing: CGFloat = 4
    var snapshot: FrameSnapshot? {
        didSet { invalidateCandidateLayout() }
    }
    var message: String? {
        didSet { invalidateCandidateLayout() }
    }
    var preferences = CandidateLayoutPreferences() {
        didSet { invalidateCandidateLayout() }
    }
    /// 光标所在屏幕可用宽度上限（logical point）；由面板
    /// ``CandidatePanelController/prepareScreenConstraint(availableWidth:)`` 注入。
    ///
    /// 只在本次几何内把 ``preferences`` 的横排宽度钳入屏幕范围，绝不改写用户配置。
    var screenWidthLimit: CGFloat? {
        didSet { if oldValue != screenWidthLimit { invalidateCandidateLayout() } }
    }
    /// 面板真实屏幕约束；测试可直接注入 `screenWidthLimit` 以验证 L1 派生宽度，
    /// 只有面板展示流程设置该标记时才约束最终 L2 绘制宽度。
    var enforceScreenWidthLimit = false {
        didSet { if oldValue != enforceScreenWidthLimit { invalidateCandidateLayout() } }
    }
    /// 参与布局 / 测量 / 绘制的**有效**配置（用户配置在屏幕宽度内钳制后的值）。
    ///
    /// 屏幕过窄（< ``CandidateScreenConstraint/minimumUsableWidth``）时回退用户配置；
    /// 这种情况由面板 fail-closed 处理（不展示），不在此产生越界几何。
    var effectivePreferences: CandidateLayoutPreferences {
        guard let screenWidthLimit, screenWidthLimit.isFinite, screenWidthLimit > 0 else { return preferences }
        return preferences.constrained(toAvailableWidth: Double(screenWidthLimit)) ?? preferences
    }
    var expanded = false {
        didSet { invalidateCandidateLayout() }
    }
    var theme = CandidateTheme.system {
        didSet { invalidateCandidateLayout() }
    }
    /// 真实全表 total（由 ``CandidatePanelController/candidateTotal`` 注入）。
    var candidateTotal: UInt32? {
        didSet { invalidateCandidateLayout() }
    }
    /// 当帧视口（Task 8）：由 ``CandidatePanelController`` 在 `show(...)` 写入；
    /// 列表绘制优先按 `viewport.items` 排版，不自行重排 prefix。
    var viewport: CandidateViewport? {
        didSet { invalidateCandidateLayout() }
    }
    /// 当帧可见集合（Task 8）。
    var visibleSnapshot: VisibleCandidateSnapshot? {
        didSet {
            // Binding click targets changes drawing, but only corrections reserve extra width.
            if oldValue?.containsCorrections == true || visibleSnapshot?.containsCorrections == true {
                invalidateCandidateLayout()
            } else {
                needsDisplay = true
            }
        }
    }
    /// 导航与绘制共享的行内 / 页内单数字编号度量。
    var numberMetrics: StableNumberMetrics? {
        didSet { invalidateCandidateLayout() }
    }
    /// L2 补充候选当前使用的数字列宽；由本次布局的 L1 列宽注入，测量与绘制共用。
    private var supplementNumberColumnWidth: CGFloat = 0

    /// 当前 L2 只读补充候选（2026-10-20 L2 追加契约）。
    ///
    /// 非空且收起横排时，`layout` 把它们追加在首行 L1 cell 右侧，并让**面板宽度随
    /// 补充槽扩展**（首行 L1 满行时补充项仍然可见）；它们不进入 `cells`，因此没有
    /// 编号、hit rect、AX 可选项或 payload。
    /// **不**走 property observer 回调面板，只由 `panel.setL2Supplements(_:)` 写入。
    var supplements: [L2SupplementCandidate] = [] {
        didSet {
            if let l2Highlight, !supplements.indices.contains(l2Highlight) { self.l2Highlight = nil }
            invalidateCandidateLayout()
        }
    }
    /// 当前高亮的 L2 补充槽下标（`supplements` 下标）；`nil` 表示高亮在 L1。
    ///
    /// 只影响补充槽的选中胶囊与 AX 选中态，绝不改动 L1 `cells` / 编号 / payload。
    var l2Highlight: Int? {
        didSet { if oldValue != l2Highlight { invalidateCandidateLayout() } }
    }
    /// lead 英文槽（整词精确命中）：由 ``CandidatePanelController/setLeadEnglish(_:)`` 写入。
    ///
    /// 它不进 `supplements`（补充槽上限 / 云端让位规则都与它无关），在 ``currentLayout()``
    /// 中统一插到 L1 第一格之前，因此绘制 / 命中 / AX / 数字槽位天然一致。
    var leadEnglish: L2SupplementCandidate? {
        didSet { invalidateCandidateLayout() }
    }
    /// lead 英文槽是否处于焦点（选中胶囊 + AX 选中态）。
    var leadEnglishHighlight = false {
        didSet { if oldValue != leadEnglishHighlight { invalidateCandidateLayout() } }
    }
    /// L2 候选不共享 L1 的页面宽度上限；屏幕约束只保留在 `screenWidthLimit`。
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

    /// promoted（AI 推荐）星标：只读投影快照的元数据，与 correction 注册表完全分离。
    ///
    /// 不改变候选文本、编号、学习输入或长度语义；也不把 stableID 放进 correction 集合。
    ///
    /// 英文是 L1 候选（Rust EnglishLayer），不是 AI 补充/推荐：即使投影把它标成 promoted，
    /// 也不画星标，避免英语候选被误读为 AI 生成，同时不预留星标宽度。
    func showsPromotionStar(for absolute: UInt32) -> Bool {
        guard let visibleSnapshot, let snapshot,
              visibleSnapshot.generation == snapshot.generation,
              !isEnglishCandidate(at: absolute) else { return false }
        return visibleSnapshot.isAIPromoted(absoluteIndex: absolute)
    }

    /// 当前帧里该绝对下标是否为 Rust EnglishLayer 产出的 L1 英语候选。
    func isEnglishCandidate(at absolute: UInt32) -> Bool {
        guard let snapshot, absolute >= snapshot.windowStart else { return false }
        let offset = absolute &- snapshot.windowStart
        guard offset < UInt32(snapshot.candidates.count) else { return false }
        return snapshot.candidates[Int(offset)].isEnglish
    }

    /// promoted 星标绘制区（单元格右缘），与正文分离；无星标时为 `nil`。
    func promotionStarRect(for cell: CandidateCell) -> CGRect? {
        guard showsPromotionStar(for: cell.absoluteIndex) else { return nil }
        let side = CorrectionAccent.sideLength(for: theme.candidateFont.pointSize)
        guard side > 0 else { return nil }
        return CGRect(x: cell.frame.maxX - side, y: cell.frame.midY - side / 2, width: side, height: side)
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
    ///
    /// 宽度不越过屏幕可用宽度：消息 / 预编辑行超长时只裁展示宽度（文本本身不改），
    /// 面板 frame 永远留在 ``screenWidthLimit`` 内。
    func measuredSize() -> NSSize {
        let insets = theme.contentInsets
        let messageWidth = message?.isEmpty == false ? textWidth(message ?? "", font: theme.candidateFont) : 0
        let preeditWidth = preeditText.isEmpty ? 0 : textWidth(preeditText, font: theme.candidateFont)
        let noticeWidth = notice.map { textWidth($0, font: theme.candidateFont) } ?? 0
        var width = max(messageWidth, preeditWidth, noticeWidth) + insets.left + insets.right
        let height: CGFloat
        if let layout = currentLayout() {
            width = max(width, layout.size.width)
            height = layout.size.height
        } else {
            height = contentTop + insets.bottom
        }
        if enforceScreenWidthLimit, let screenWidthLimit, screenWidthLimit.isFinite, screenWidthLimit > 0 {
            width = min(width, screenWidthLimit)
        }

        let minimumHeight = insets.top + theme.rowHeight + insets.bottom
        return NSSize(width: max(width, 40), height: max(height, minimumHeight))
    }

    // MARK: 布局

    private var cachedLayout: (column: NumberColumn, layout: CandidatePanelLayout)?

    private func invalidateCandidateLayout() {
        cachedLayout = nil
        needsDisplay = true
    }

    /// 当前帧的布局；无候选时为 `nil`。
    ///
    /// 例外 1：零中文候选但有补充槽（本地英文词表）时仍返回补充槽专属布局，
    /// 否则英语候选永远画不出来。
    /// 例外 2：lead 英文槽总是插到 L1 第一格之前（见 ``insertingLeadEnglish(into:)``）。
    func currentLayout() -> CandidatePanelLayout? {
        let column = snapshot.map { resolveNumberColumn(for: $0) } ?? legacyNumberColumn()
        if let snapshot, !snapshot.candidates.isEmpty {
            // 测量、回报、命中和绘制共用当前帧。窗口跨屏时序号列可能随缩放改变。
            if let cachedLayout, cachedLayout.column == column {
                supplementNumberColumnWidth = CGFloat(column.width)
                return cachedLayout.layout
            }
            let result = insertingLeadEnglish(into: layout(for: snapshot, column: column))
            cachedLayout = (column, result)
            return result
        }
        if let base = supplementOnlyLayout(column: column) { return insertingLeadEnglish(into: base) }
        return leadOnlyLayout(column: column)
    }

    /// 只有 lead 英文槽、既无 L1 也无补充槽的布局（理论上极少见，但不能让 lead 存着不画）。
    private func leadOnlyLayout(column: NumberColumn) -> CandidatePanelLayout? {
        guard let lead = leadEnglish, !lead.text.isEmpty else { return nil }
        let insets = theme.contentInsets
        supplementNumberColumnWidth = CGFloat(column.width)
        let width = supplementWidth(lead.text, showsStar: false)
        guard width > 0 else { return nil }
        let cell = CandidateSupplementCell(index: -1, text: lead.text,
                                          frame: CGRect(x: insets.left, y: contentTop,
                                                        width: width, height: theme.rowHeight),
                                          isEnglish: true)
        var layoutWidth = cell.frame.maxX + insets.right
        if enforceScreenWidthLimit, let screenWidthLimit, screenWidthLimit.isFinite, screenWidthLimit > 0 {
            layoutWidth = min(layoutWidth, screenWidthLimit)
        }
        return CandidatePanelLayout(
            orientation: preferences.orientation,
            expanded: false,
            highlight: 0,
            size: CGSize(width: layoutWidth, height: contentTop + theme.rowHeight + insets.bottom),
            cells: [],
            controlFrame: nil,
            dividers: [],
            footer: nil,
            supplementCells: [],
            supplementHighlight: nil,
            leadCell: cell,
            leadHighlight: leadEnglishHighlight
        )
    }

    /// 把 lead 英文槽插到 **L1 第一格之前**。
    ///
    /// - 收起横排：lead 与 L1 首行同基线，L1 cells / chevron / 面板宽度整体右移一个槽宽，
    ///   chevron 自然跟随右缘；
    /// - 竖排 / 展开：lead 独占内容上方一行，每格、分隔线与底栏整体下移一个行高。
    ///
    /// 两种形态都**不**动 `cells` 的 `absoluteIndex` / `row` 与 `firstRowCount`：本函数
    /// 只改 frame 与面板尺寸，因此数字标签的 L1 编号、绝对下标、L1 身份完全不变。
    private func insertingLeadEnglish(into base: CandidatePanelLayout) -> CandidatePanelLayout {
        guard let lead = leadEnglish, !lead.text.isEmpty else { return base }
        let insets = theme.contentInsets
        let rowHeight = base.cells.map(\.frame.height).max() ?? theme.rowHeight
        let width = supplementWidth(lead.text, showsStar: false)
        guard width > 0 else { return base }
        let top = (base.cells.map(\.frame.minY) + base.supplementCells.map(\.frame.minY)).min() ?? contentTop
        let horizontalCollapsed = base.orientation == .horizontal && !base.expanded && base.footer == nil
        if horizontalCollapsed {
            let shift = width + Self.horizontalSpacing
            let cell = CandidateSupplementCell(
                index: -1, text: lead.text,
                frame: CGRect(x: insets.left, y: top, width: width, height: rowHeight),
                isEnglish: true
            )
            return CandidatePanelLayout(
                orientation: base.orientation,
                expanded: base.expanded,
                highlight: base.highlight,
                size: CGSize(width: base.size.width + shift, height: base.size.height),
                cells: base.cells.map {
                    CandidateCell(absoluteIndex: $0.absoluteIndex, row: $0.row,
                                  frame: $0.frame.offsetBy(dx: shift, dy: 0), isAdditionalPromotion: $0.isAdditionalPromotion)
                },
                controlFrame: base.controlFrame.map { $0.offsetBy(dx: shift, dy: 0) },
                dividers: base.dividers,
                footer: base.footer,
                supplementCells: base.supplementCells.map {
                    CandidateSupplementCell(index: $0.index, text: $0.text,
                                            frame: $0.frame.offsetBy(dx: shift, dy: 0),
                                            isEnglish: $0.isEnglish, type: $0.type)
                },
                supplementHighlight: base.supplementHighlight,
                leadCell: cell,
                leadHighlight: leadEnglishHighlight
            )
        }
        let shift = rowHeight + theme.itemSpacing
        let cell = CandidateSupplementCell(
            index: -1, text: lead.text,
            frame: CGRect(x: insets.left, y: top, width: width, height: rowHeight),
            isEnglish: true
        )
        let footer = base.footer.map { footer -> CandidateFooterLayout in
            CandidateFooterLayout(
                frame: footer.frame.offsetBy(dx: 0, dy: shift),
                segments: footer.segments.map { $0.offsetBy(dx: 0, dy: shift) },
                titles: footer.titles,
                selectedIndex: footer.selectedIndex
            )
        }
        return CandidatePanelLayout(
            orientation: base.orientation,
            expanded: base.expanded,
            highlight: base.highlight,
            size: CGSize(width: max(base.size.width, cell.frame.maxX + insets.right),
                         height: base.size.height + shift),
            cells: base.cells.map {
                CandidateCell(absoluteIndex: $0.absoluteIndex, row: $0.row,
                              frame: $0.frame.offsetBy(dx: 0, dy: shift), isAdditionalPromotion: $0.isAdditionalPromotion)
            },
            controlFrame: base.controlFrame.map { $0.offsetBy(dx: 0, dy: shift) },
            dividers: base.dividers.map { $0 + shift },
            footer: footer,
            supplementCells: base.supplementCells.map {
                CandidateSupplementCell(index: $0.index, text: $0.text,
                                        frame: $0.frame.offsetBy(dx: 0, dy: shift),
                                        isEnglish: $0.isEnglish, type: $0.type)
            },
            supplementHighlight: base.supplementHighlight,
            leadCell: cell,
            leadHighlight: leadEnglishHighlight
        )
    }

    /// 零 L1 候选时的补充槽专属布局：没有 base cell，补充行直接从 `contentTop` 起排。
    ///
    /// 英文候选只在「完整拼音没有任何中文候选」时出现，此时没有 L1 首行可附着。
    /// `appendingSupplementRow` 会把补充行推到空的 base 行下方（留下一条空白带
    /// 并沿用 base 的全宽），所以这里单独起排：面板高度只由这一行决定，
    /// 没有 chevron（`controlFrame` 为 nil，没有 L1 候选就没有可展开的内容）。
    private func supplementOnlyLayout(column: NumberColumn) -> CandidatePanelLayout? {
        guard !supplements.isEmpty else { return nil }
        let insets = theme.contentInsets
        let rowHeight = theme.rowHeight
        supplementNumberColumnWidth = CGFloat(column.width)
        var x = insets.left
        var cells: [CandidateSupplementCell] = []
        cells.reserveCapacity(supplements.count)
        for (index, item) in supplements.enumerated() {
            let width = supplementWidth(item.text, showsStar: !item.isEnglish)
            guard width > 0 else { break }
            cells.append(CandidateSupplementCell(
                index: index,
                text: item.text,
                frame: CGRect(x: x, y: contentTop, width: width, height: rowHeight),
                isEnglish: item.isEnglish,
                type: item.type.toCellType()
            ))
            x += width + Self.horizontalSpacing
        }
        let packed = CandidateSupplementPacking.pack(cells, origin: CGPoint(x: insets.left, y: contentTop),
            rightEdge: supplementRowRightEdge,
            spacing: CGSize(width: Self.horizontalSpacing, height: theme.itemSpacing))
        guard let lastMaxX = packed.map(\.frame.maxX).max(),
              let lastMaxY = packed.map(\.frame.maxY).max() else { return nil }
        return CandidatePanelLayout(
            orientation: preferences.orientation,
            expanded: false,
            highlight: 0,
            size: CGSize(width: lastMaxX + insets.right, height: lastMaxY + insets.bottom),
            cells: [],
            controlFrame: nil,
            dividers: [],
            footer: nil,
            supplementCells: packed,
            supplementHighlight: l2Highlight
        )
    }

    /// 以**一次**解析出的编号列生成布局；测量与绘制共用同一 ``NumberColumn``。
    ///
    /// 全部几何（含视口匹配、补充槽上限与 chevron 位置）都使用 ``effectivePreferences``：
    /// 用户配置只在屏幕可用宽度内生效，绘制宽度与导航测量宽度因此必然一致。
    func layout(for snapshot: FrameSnapshot, column: NumberColumn) -> CandidatePanelLayout {
        let preferences = effectivePreferences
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
                expanded: expanded, metrics: metrics, origin: CGPoint(x: insets.left, y: contentTop),
                screenWidth: screenWidthLimit,
                promotionReserve: CorrectionAccent.sideLength(for: theme.candidateFont.pointSize) + CorrectionAccent.textLeading)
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
        let constrainedBaseLayout: CandidatePanelLayout
        let screenWidthConstrained: Bool
        if let screenWidthLimit, screenWidthLimit.isFinite, screenWidthLimit > 0 {
            constrainedBaseLayout = baseLayout.clampedToMaximumWidth(Double(screenWidthLimit))
            screenWidthConstrained = enforceScreenWidthLimit && baseLayout.size.width >= screenWidthLimit
                || baseLayout.cells.first?.frame.minY != baseLayout.cells.last?.frame.minY
        } else {
            constrainedBaseLayout = baseLayout
            screenWidthConstrained = false
        }
        supplementNumberColumnWidth = CGFloat(column.width)
        let layout = appendingSupplements(to: constrainedBaseLayout, insets: insets,
                                          forceSupplementRow: screenWidthConstrained)
        // 展开网格自带 AX 收起帧与分隔/底栏几何（2026-10-13），不得用收起态 chevron 覆盖。
        let resolved: CandidatePanelLayout
        if layout.footer == nil, preferences.orientation == .horizontal, !layout.cells.isEmpty,
           layout.size.width > Self.controlWidth {
            // chevron 固定在顶行（收起态即整行高），左缘贴当前面板右缘——
            // 补充候选扩展宽度后 chevron / controlFrame 随之右移，始终不与其重叠。
            let controlHeight = min(layout.size.height, contentTop + theme.rowHeight + insets.bottom)
            let frame = CGRect(x: layout.size.width - Self.controlWidth, y: 0,
                               width: Self.controlWidth, height: controlHeight)
            resolved = CandidatePanelLayout(orientation: layout.orientation, expanded: layout.expanded,
                highlight: layout.highlight, size: layout.size, cells: layout.cells,
                controlFrame: frame, dividers: layout.dividers, footer: layout.footer,
                supplementCells: layout.supplementCells, supplementHighlight: layout.supplementHighlight)
        } else {
            resolved = layout
        }
        // L1 与追加的 L2 都必须服从屏幕可用宽度；补充行的纵向位置已在上面确定。
        if enforceScreenWidthLimit, let screenWidthLimit, screenWidthLimit.isFinite, screenWidthLimit > 0 {
            return resolved.clampedToMaximumWidth(Double(screenWidthLimit))
        }
        return resolved
    }

    /// 当前实际绘制首行候选的显示绝对下标（首行去重口径，与 ``CandidatePanelLayout/firstRowCount`` 一致）。
    ///
    /// 只读布局：不改变编号 / 选择域 / 测量。
    var firstRowAbsoluteIndices: [UInt32] {
        guard let layout = currentLayout(), let topRow = layout.cells.map(\.row).min() else { return [] }
        return layout.cells.filter { $0.row == topRow && !$0.isAdditionalPromotion }.map(\.absoluteIndex)
    }

    // MARK: L2 补充候选（可选的独立 token 槽）

    /// L2 补充候选的数字列与文本间距宽度（星标位于右上角，不占前导空间）。
    func supplementLeadingWidth() -> CGFloat {
        supplementNumberColumnWidth + Self.numberLabelSpacing
    }

    /// 星标右侧预留，和星标几何共用同一套尺寸参数，避免遮住正文最后一个字。
    func supplementStarReserve() -> CGFloat {
        let side = CorrectionAccent.sideLength(for: theme.candidateFont.pointSize) * 0.62
        let inset = max(1, side * 0.18)
        return side + inset + Self.supplementStarSpacing + 1
    }

    /// 单个补充候选的绘制宽度：数字列 + 间距 + 文本；云端候选额外预留星标。
    func supplementWidth(_ text: String, showsStar: Bool = true) -> CGFloat {
        supplementLeadingWidth() + textWidth(text, font: theme.candidateFont)
            + (showsStar ? supplementStarReserve() : 0)
    }

    /// L2 补充候选的低注意力右上角星标几何。
    func supplementStarRect(for cell: CandidateSupplementCell) -> CGRect? {
        let side = CorrectionAccent.sideLength(for: theme.candidateFont.pointSize) * 0.62
        let inset = max(1, side * 0.18)
        return CGRect(x: cell.frame.maxX - side - inset,
                      y: cell.frame.minY + inset,
                      width: side,
                      height: side)
    }

    /// 把补充候选追加到首行 L1 cell 右侧（收起横排），或在 L1 内容下方另起一行
    /// （竖排 / 展开态），并按补充槽宽度扩展面板。
    ///
    /// 契约（2026-10-20 L2 追加 / 可选）：
    /// - L1 的 `cells` / 编号 / hit rect / 视口约束**完全不变**：补充项只写入
    ///   `supplementCells`，绝不替换、位移或挤出任何 L1 cell；
    /// - 收起横排：从首行 L1 右缘之后开始，面板宽度 = `max(L1 宽度, 末个补充槽右缘
    ///   + insets.right + controlWidth)`，首行被 L1 占满时补充候选仍然可见，
    ///   chevron / `controlFrame` 始终贴新右缘；
    /// - 竖排 / 展开：在现有内容的下一行追加补充行并增加面板高度；展开态底栏
    ///   （footer）几何保持原位，补充行画在其下方；
    /// - AI 槽位按文本实际宽度绘制，不受 L1 用户宽度或任意增长上限限制；实际屏幕
    ///   放不下的整项移入下方补充行，只有单项本身超过整屏时才限制该项宽度。
    private func appendingSupplements(to base: CandidatePanelLayout,
                                      insets: NSEdgeInsets,
                                      forceSupplementRow: Bool = false) -> CandidatePanelLayout {
        guard !supplements.isEmpty, !expanded || supplements.allSatisfy(\.isEnglish) else { return base }
        let horizontalCollapsed = preferences.orientation == .horizontal && !expanded && base.footer == nil
        if horizontalCollapsed, !forceSupplementRow, let first = base.cells.first {
            return appendingSupplementsToFirstRow(to: base, anchor: first, insets: insets)
        }
        return appendingSupplementRow(to: base, insets: insets)
    }

    /// 收起横排：追加到首行右侧，只加宽不收窄。
    private func appendingSupplementsToFirstRow(to base: CandidatePanelLayout,
                                                anchor: CandidateCell,
                                                insets: NSEdgeInsets) -> CandidatePanelLayout {
        let rowCells = base.cells.filter { $0.row == anchor.row }
        guard let rightEdge = rowCells.map(\.frame.maxX).max() else { return base }
        // L2 可超过 L1 的用户宽度，但不能超过实际屏幕；首行还要为 chevron 留出空间。
        let contentLimit = supplementRowRightEdge.map { $0 - Self.controlWidth }
        var x = rightEdge + Self.horizontalSpacing
        var cells: [CandidateSupplementCell] = []
        cells.reserveCapacity(supplements.count)
        for (offset, item) in supplements.enumerated() {
            let width = supplementWidth(item.text, showsStar: !item.isEnglish)
            guard width > 0 else { break }
            // 整项放不下时交给下方补充行，而不是先放入再被最终屏幕 clamp 截掉。
            if let contentLimit, x + width > contentLimit { break }
            cells.append(CandidateSupplementCell(
                index: offset,
                text: item.text,
                frame: CGRect(x: x, y: anchor.frame.minY, width: width, height: anchor.frame.height),
                isEnglish: item.isEnglish,
                type: item.type.toCellType()
            ))
            x += width + Self.horizontalSpacing
        }
        // L1 宽度是下界：补充候选只会让面板变宽，绝不缩窄 L1 布局。
        let lastMaxX = cells.map(\.frame.maxX).max() ?? rightEdge
        let width = max(base.size.width, lastMaxX + insets.right + Self.controlWidth)
        let firstRow = CandidatePanelLayout(
            orientation: base.orientation,
            expanded: base.expanded,
            highlight: base.highlight,
            size: CGSize(width: width, height: base.size.height),
            cells: base.cells,
            controlFrame: base.controlFrame,
            dividers: base.dividers,
            footer: base.footer,
            supplementCells: cells,
            supplementHighlight: l2Highlight
        )
        // 屏幕硬约束下首行已满：剩余补充候选另起一行 AI 专属行（L1 cell 不动、不重编号）。
        guard cells.count < supplements.count else { return firstRow }
        let remaining = supplements.enumerated().dropFirst(cells.count).map {
            (index: $0.offset, text: $0.element.text, isEnglish: $0.element.isEnglish, type: $0.element.type.toCellType())
        }
        guard !remaining.isEmpty else { return firstRow }
        let row = appendingSupplementRow(to: firstRow, insets: insets, items: remaining)
        guard !row.supplementCells.isEmpty else { return firstRow }
        return CandidatePanelLayout(
            orientation: row.orientation,
            expanded: row.expanded,
            highlight: row.highlight,
            size: row.size,
            cells: row.cells,
            controlFrame: row.controlFrame,
            dividers: row.dividers,
            footer: row.footer,
            supplementCells: firstRow.supplementCells + row.supplementCells,
            supplementHighlight: row.supplementHighlight
        )
    }

    /// 竖排 / 展开：在现有内容下方追加一条独立补充行，并增加面板高度。
    ///
    /// L1 cells、底栏与分隔线几何完全不变；补充行从内容左下角起排，允许面板加宽
    /// （不移动任何 L1 cell）。达到屏幕右缘时整项换行，编号与选择身份保持不变。
    /// - Parameter items: 要排进本行的补充项（`index` 为该投影内的原序号，用于保持
    ///   绘制顺序）；`nil` 表示全部补充项。
    private func appendingSupplementRow(to base: CandidatePanelLayout,
                                        insets: NSEdgeInsets,
                                        items: [(index: Int, text: String, isEnglish: Bool, type: CandidateSupplementCell.CellType)]? = nil) -> CandidatePanelLayout {
        let rowHeight = base.cells.map(\.frame.height).max() ?? theme.rowHeight
        let gap = theme.itemSpacing
        // 展开态底栏贴原内容底缘：补充行画在底栏之下；竖排直接在内容底缘之下。
        let rowTop = base.size.height + gap
        var x = insets.left
        var cells: [CandidateSupplementCell] = []
        let pending = items ?? supplements.enumerated().map {
            (index: $0.offset, text: $0.element.text, isEnglish: $0.element.isEnglish, type: $0.element.type.toCellType())
        }
        cells.reserveCapacity(pending.count)
        for item in pending {
            let ideal = supplementWidth(item.text, showsStar: !item.isEnglish)
            let width = ideal
            guard width > 0 else { break }
            cells.append(CandidateSupplementCell(
                index: item.index,
                text: item.text,
                frame: CGRect(x: x, y: rowTop, width: width, height: rowHeight),
                isEnglish: item.isEnglish,
                type: item.type
            ))
            x += width + Self.horizontalSpacing
        }
        let packed = CandidateSupplementPacking.pack(cells, origin: CGPoint(x: insets.left, y: rowTop),
            rightEdge: supplementRowRightEdge,
            spacing: CGSize(width: Self.horizontalSpacing, height: gap))
        guard let lastMaxX = packed.map(\.frame.maxX).max(),
              let lastMaxY = packed.map(\.frame.maxY).max() else { return base }
        let width = max(base.size.width, lastMaxX + insets.right)
        let height = max(base.size.height, lastMaxY + insets.bottom)
        return CandidatePanelLayout(
            orientation: base.orientation,
            expanded: base.expanded,
            highlight: base.highlight,
            size: CGSize(width: width, height: height),
            cells: base.cells,
            controlFrame: base.controlFrame,
            dividers: base.dividers,
            footer: base.footer,
            supplementCells: packed,
            supplementHighlight: l2Highlight
        )
    }

    /// 实际屏幕约束下补充行的内容右缘；L1 的用户宽度不是 L2 增长上限。
    private var supplementRowRightEdge: CGFloat? {
        guard enforceScreenWidthLimit, let screenWidthLimit,
              screenWidthLimit.isFinite, screenWidthLimit > 0 else { return nil }
        return screenWidthLimit - theme.contentInsets.right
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
        _ = snapshot
        return legacyNumberColumn()
    }

    /// 旧路径（无 T5 度量）的整批编号列宽：统一测量 1–9，total 未知也不会扩大列宽。
    ///
    /// 零 L1 候选的补充槽布局没有 snapshot 可用，但也只需要这个整批列宽。
    func legacyNumberColumn() -> NumberColumn {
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
            let measureWidth = metrics.widthMeasurer(fontPostScriptName: fontName, fontSize: fontSize)
            return snapshot.candidates.enumerated().map { offset, candidate in
                let absolute = snapshot.windowStart &+ UInt32(offset)
                let displayText = candidate.displayText
                let width = measureWidth?(displayText)
                    ?? (metrics.columnWidth + Double(textWidth(displayText, font: theme.candidateFont)))
                let leading = reservesCorrectionLeading ? Double(CorrectionAccent.textLeadingOffset(for: theme.candidateFont.pointSize)) : 0
                return CandidateLayoutItem(absoluteIndex: absolute, text: displayText, width: width + leading)
            }
        }
        // 旧路径（L1 兜底）：整批同一列宽（resolveNumberColumn 已一次算好）。
        return snapshot.candidates.enumerated().map { offset, candidate in
            let absolute = snapshot.windowStart &+ UInt32(offset)
            let displayText = candidate.displayText
            let textWidth = Double(textWidth(displayText, font: theme.candidateFont))
            let width = CandidateNumberColumn.cellWidth(textWidth: textWidth, numberColumn: column.width)
            let leading = reservesCorrectionLeading ? Double(CorrectionAccent.textLeadingOffset(for: theme.candidateFont.pointSize)) : 0
            return CandidateLayoutItem(absoluteIndex: absolute, text: displayText, width: width + leading)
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

        if let notice {
            drawText(notice, at: NSPoint(x: insets.left, y: y), color: theme.annotationColor, font: theme.candidateFont)
        }

        // 零 L1 候选、只有补充槽（本地英文词表兜底）时也要画：布局统一由
        // ``currentLayout()`` 给出（此时是 supplement-only 布局），绝不因为「快照没有
        // 中文候选」提前返回，否则英文候选只占面积、不出字。
        guard let layout = currentLayout() else { return }
        let snapshot = self.snapshot
        let column = snapshot.map { resolveNumberColumn(for: $0) } ?? legacyNumberColumn()
        let grid = layout.footer != nil
        if grid {
            drawDividers(layout.dividers)
            if let footer = layout.footer { drawFooter(footer) }
        }
        for cell in layout.cells {
            let selected = cell.absoluteIndex == layout.l1Highlight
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
            let star = promotionStarRect(for: cell)
            if let star {
                CorrectionAccent.draw(in: star, isSelected: selected, selectedForeground: theme.selectedTextColor)
            }
            // 星标只占右侧留白：正文宽度相应缩短，绝不把标记写进候选文本。
            var textRect = geometry.textRect
            if let star {
                textRect.size.width = max(star.minX - textRect.minX - CorrectionAccent.textLeading, 0)
            }
            drawTruncated(displayText(for: cell.absoluteIndex), in: textRect,
                          color: selected ? theme.selectedTextColor : theme.textColor)
        }
        // L2 补充候选：星标 + 文本；可选时支持独立高亮胶囊（不占 L1 编号 / payload）。
        for supplement in layout.supplementCells {
            drawSupplement(supplement,
                           label: layout.numberLabel(forSupplementIndex: supplement.index),
                           selected: supplement.index == layout.supplementHighlight,
                           column: column)
        }
        // lead 英文槽：画在 L1 第一格之前（几何已由布局决定），占展示序号 1。
        if let lead = layout.leadCell {
            drawSupplement(lead,
                           label: layout.leadNumberLabel,
                           selected: layout.leadHighlight,
                           column: column)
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
    /// L2 按下时捕获的 payload；mouse-up 必须仍是同一槽、同一身份才提交。
    private var pressedSupplement: CandidateSelectionPayload?
    /// lead 英文槽按下时捕获的 payload；与补充槽同样要求 mouse-up 时身份未变。
    private var pressedLead: CandidateSelectionPayload?

    override func mouseDown(with event: NSEvent) {
        beginPointerSelection(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        _ = endPointerSelection(at: convert(event.locationInWindow, from: nil))
    }

    func cancelPointerSelection() {
        pressedCandidate = nil
        pressedSupplement = nil
        pressedLead = nil
    }

    /// 按下只捕获当帧 identity；替换后相同位置的 mouse-up 不能选择新词。
    func beginPointerSelection(at point: CGPoint) {
        cancelPointerSelection()
        guard let layout = currentLayout() else { return }
        switch layout.hit(at: point) {
        case let .candidate(cell):
            pressedCandidate = visibleSnapshot?.payload(forAbsolute: cell.absoluteIndex)
        case let .supplement(index):
            pressedSupplement = panel?.l2SelectionPayload(at: index)
        case .lead:
            pressedLead = panel?.leadSelectionPayload()
        case .toggle:
            handleClick(at: point)
        case .footer, .none:
            break
        }
    }

    @discardableResult
    func endPointerSelection(at point: CGPoint) -> Bool {
        defer { pressedCandidate = nil; pressedSupplement = nil; pressedLead = nil }
        guard let layout = currentLayout() else { return false }
        switch layout.hit(at: point) {
        case let .candidate(cell):
            guard let payload = pressedCandidate, let visible = visibleSnapshot, visible.accepts(payload),
                  visible.payload(forAbsolute: cell.absoluteIndex) == payload else { return false }
            if let panel { return panel.dispatchSelection(payload) }
            onSelect?(payload)
            return true
        case let .supplement(index):
            guard let payload = pressedSupplement, let panel,
                  panel.l2SelectionPayload(at: index) == payload else { return false }
            return panel.dispatchSelection(payload)
        case .lead:
            guard let payload = pressedLead, let panel,
                  panel.leadSelectionPayload() == payload else { return false }
            return panel.dispatchSelection(payload)
        case .toggle, .footer, .none:
            return false
        }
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
        case let .supplement(index):
            // L2 槽：payload 只由面板按「当前布局 + 当前帧 + 完整身份」派生。
            if let panel, let payload = panel.l2SelectionPayload(at: index) {
                _ = panel.dispatchSelection(payload)
            }
        case .lead:
            // lead 英文槽：与补充槽共用 `.english` payload 域，但不经过 Rust select。
            if let panel, let payload = panel.leadSelectionPayload() {
                _ = panel.dispatchSelection(payload)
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
        // 辅助码不进文档，只有面板能显示，因此不受拼音开关影响。
        (preferences.showPinyinInPanel ? snapshot?.markedText ?? "" : "") + (snapshot?.auxiliarySegment ?? "")
    }

    /// 辅助码没有匹配时的只读提示：不是候选，没有序号，也没有命中区域。
    var notice: String? {
        snapshot?.matchesNothing == true ? "无匹配候选" : nil
    }

    private static let pinyinLineHeight: CGFloat = 22

    /// 单元格区域左上角的 y（消息 / 预编辑 / 无匹配提示之下）。
    ///
    /// L2 补充候选不占用独立行：它们与 L1 首行共用同一行基线，只是追加在右侧。
    var contentTop: CGFloat {
        let insets = theme.contentInsets
        var top = insets.top
        if message?.isEmpty == false { top += theme.rowHeight }
        if !preeditText.isEmpty { top += Self.pinyinLineHeight }
        if notice != nil { top += theme.rowHeight }
        return top
    }

    /// 把绝对下标映射回候选文本。展开态的 frame 可能只是短窗口；此时优先使用
    /// 与 viewport 同源的完整布局项，避免后续行几何存在但正文被画成空字符串。
    private func text(for absolute: UInt32) -> String {
        if let item = viewport?.items.first(where: { $0.absoluteIndex == absolute }) {
            return item.text
        }
        guard let snapshot, absolute >= snapshot.windowStart else { return "" }
        let offset = absolute &- snapshot.windowStart
        guard offset < UInt32(snapshot.candidates.count) else { return "" }
        return snapshot.candidates[Int(offset)].text
    }

    /// 绘制用文本：仅 L1 候选使用 `CandidateItem.displayText`（文本 + 可选辅助码段），
    /// 身份 / 命中 / 提交仍走 `text(for:)` 的规范文本。视口项由导航侧按同一展示文本构造。
    private func displayText(for absolute: UInt32) -> String {
        if let item = viewport?.items.first(where: { $0.absoluteIndex == absolute }) {
            return item.text
        }
        guard let snapshot, absolute >= snapshot.windowStart else { return "" }
        let offset = absolute &- snapshot.windowStart
        guard offset < UInt32(snapshot.candidates.count) else { return "" }
        return snapshot.candidates[Int(offset)].displayText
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

    /// 预编辑 / 消息行绘制：宽度钳入面板（= 屏幕）宽度，超出部分尾部省略。
    ///
    /// 只裁**展示**，`FrameSnapshot` 的 raw 文本与提交流完全不变。
    private func drawText(_ text: String, at point: NSPoint, color: NSColor, font: NSFont) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
        ]
        let height = ceil(font.ascender - font.descender)
        let panelWidth: CGFloat
        if let limit = screenWidthLimit, limit.isFinite, limit > 0 {
            panelWidth = min(bounds.width, limit)
        } else {
            panelWidth = bounds.width
        }
        let width = max(panelWidth - point.x - theme.contentInsets.right, 0)
        (text as NSString).draw(in: NSRect(x: point.x, y: point.y, width: width, height: height),
                               withAttributes: attributes)
    }

    /// 绘制一个补充候选：数字标签 + 文本；只有云端 AI 候选显示星标。
    private func drawSupplement(_ supplement: CandidateSupplementCell,
                                label: String?,
                                selected: Bool,
                                column: NumberColumn) {
        if selected {
            let pill = Self.pillRect(for: supplement.frame, pillHeight: theme.pillHeight)
            theme.selectionFill.setFill()
            NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        }
        let foreground = selected ? theme.selectedTextColor : theme.textColor
        if let label {
            let numberHeight = theme.numberFont.ascender - theme.numberFont.descender
            drawNumberLabel(
                label,
                at: NSPoint(x: supplement.frame.minX,
                            y: supplement.frame.midY - numberHeight / 2),
                color: selected ? theme.selectedTextColor : theme.numberColor
            )
        }
        let leading = CGFloat(column.width) + Self.numberLabelSpacing
        let textHeight = ceil(theme.candidateFont.ascender - theme.candidateFont.descender)
        // All non-English AI supplements use the classic monochrome star.
        let showsAccent = !supplement.isEnglish
        let textWidth = max(supplement.frame.width - leading - (showsAccent ? supplementStarReserve() : 0), 0)
        let rect = CGRect(x: supplement.frame.minX + leading,
                          y: supplement.frame.midY - textHeight / 2 - Self.textBaselineLift,
                          width: textWidth,
                          height: textHeight)
        if showsAccent, let star = supplementStarRect(for: supplement) {
            (selected ? theme.selectedTextColor : theme.annotationColor).setFill()
            CorrectionAccent.starPath(center: CGPoint(x: star.midX, y: star.midY),
                                      side: star.width).fill()
        }
        drawTruncated(supplement.text, in: rect, color: foreground)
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

    struct AccessibilityChild {
        let element: NSAccessibilityElement
        let frame: CGRect
        var candidateIndex: UInt32? = nil
        var isSupplementOrLead = false
    }

    private struct AccessibilityIdentity: Equatable {
        let layout: CandidatePanelLayout
        let visible: VisibleCandidateSnapshot?
        let toggleToken: CandidatePanelToggleToken?
        let panel: ObjectIdentifier?
        // 同样的文本与几何可能对应不同的 L2 token 或英文载荷。
        let supplementPayloads: [CandidateSelectionPayload?]
        let leadPayload: CandidateSelectionPayload?
    }

    // AX 客户端不会持有进程内的子元素；视图必须保有已发布的元素。
    private var accessibilityCache: (identity: AccessibilityIdentity, children: [AccessibilityChild])?

    private lazy var noticeElement: NSAccessibilityElement = {
        let element = NSAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityParent(self)
        return element
    }()

    func clearAccessibilityChildren() {
        accessibilityCache = nil
    }

    func noticeAccessibilityElement() -> NSAccessibilityElement? {
        guard let notice else { return nil }
        noticeElement.setAccessibilityLabel(notice)
        noticeElement.setAccessibilityFrame(screenRect(for: CGRect(
            x: theme.contentInsets.left, y: contentTop - theme.rowHeight,
            width: textWidth(notice, font: theme.candidateFont), height: theme.rowHeight)))
        return noticeElement
    }

    override func accessibilityChildren() -> [Any]? {
        guard let layout = currentLayout() else {
            clearAccessibilityChildren()
            return noticeAccessibilityElement().map { [$0] } ?? []
        }
        return retainedAccessibilityChildren(for: layout).map { updateAccessibilityElement($0, layout: layout) }
    }

    func highlightedAccessibilityCandidate() -> NSAccessibilityElement? {
        guard let layout = currentLayout(),
              // Lead English and supplements follow L1 in AX order and take precedence when highlighted.
              let child = retainedAccessibilityChildren(for: layout).last(where: {
                  ($0.candidateIndex != nil || $0.isSupplementOrLead) && $0.element.isAccessibilitySelected()
              }) else { return nil }
        return updateAccessibilityElement(child, layout: layout)
    }

    private func retainedAccessibilityChildren(for layout: CandidatePanelLayout) -> [AccessibilityChild] {
        let identity = AccessibilityIdentity(
            layout: layout,
            visible: visibleSnapshot,
            toggleToken: layout.controlFrame == nil ? nil : panel?.currentToggleToken,
            panel: panel.map(ObjectIdentifier.init),
            supplementPayloads: layout.supplementCells.map { panel?.l2SelectionPayload(at: $0.index) },
            leadPayload: layout.leadCell == nil ? nil : panel?.leadSelectionPayload()
        )
        if let cache = accessibilityCache, cache.identity == identity {
            return cache.children
        }
        let children = makeAccessibilityChildren(for: identity)
        accessibilityCache = (identity, children)
        return children
    }

    private func updateAccessibilityElement(_ child: AccessibilityChild, layout: CandidatePanelLayout) -> NSAccessibilityElement {
        // 面板可移动而布局不变；L1 标签也可在几何不变时更新。
        child.element.setAccessibilityFrame(screenRect(for: child.frame))
        if let index = child.candidateIndex {
            child.element.setAccessibilityLabel(accessibilityLabel(for: index, layout: layout))
        }
        return child.element
    }

    private func makeAccessibilityChildren(for identity: AccessibilityIdentity) -> [AccessibilityChild] {
        let layout = identity.layout
        var children: [AccessibilityChild]
        if let visible = identity.visible, let panel {
            children = layout.cells.compactMap { cell in
                guard let payload = visible.payload(forAbsolute: cell.absoluteIndex) else { return nil }
                let element = CandidateAccessibilityElement(panel: panel, payload: payload)
                element.setAccessibilitySelected(cell.absoluteIndex == visible.highlight)
                return AccessibilityChild(element: element, frame: cell.frame, candidateIndex: cell.absoluteIndex)
            }
            if let controlFrame = layout.controlFrame, let token = identity.toggleToken {
                let toggle = CandidateToggleAccessibilityElement(panel: panel, token: token)
                children.append(AccessibilityChild(element: toggle, frame: controlFrame))
            }
            if let footer = layout.footer {
                children.append(contentsOf: footerAccessibilityChildren(footer))
            }
        } else {
            // 旧路径（无 visible）只读，不参与选择。
            children = layout.cells.map { cell in
                let element = NSAccessibilityElement()
                element.setAccessibilityRole(.staticText)
                element.setAccessibilitySelected(cell.absoluteIndex == layout.l1Highlight)
                element.setAccessibilityParent(self)
                return AccessibilityChild(element: element, frame: cell.frame, candidateIndex: cell.absoluteIndex)
            }
        }
        children.append(contentsOf: supplementAccessibilityChildren(for: layout, payloads: identity.supplementPayloads))
        if let lead = layout.leadCell {
            children.append(leadAccessibilityChild(lead, layout: layout, payload: identity.leadPayload))
        }
        return children
    }

    /// lead 英文槽的 AX 元素：有完整身份时为可 press button（走同一 ``dispatchSelection``），
    /// 否则退化为只读 `staticText`。与绘制同源于 `layout.leadCell`（没画就不出现）。
    private func leadAccessibilityChild(_ lead: CandidateSupplementCell, layout: CandidatePanelLayout,
                                        payload: CandidateSelectionPayload?) -> AccessibilityChild {
        let element: NSAccessibilityElement
        if let panel, let payload {
            element = CandidateSupplementAccessibilityElement(panel: panel, payload: payload)
        } else {
            element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityHelp("英文候选缺少完整身份，只读，不可提交")
            element.setAccessibilityParent(self)
        }
        let prefix = layout.leadNumberLabel.map { "\($0) " } ?? ""
        element.setAccessibilityLabel("\(prefix)英文候选 \(lead.text)")
        element.setAccessibilitySelected(layout.leadHighlight)
        return AccessibilityChild(element: element, frame: lead.frame, isSupplementOrLead: true)
    }

    /// L2 补充候选的 AX 元素：有完整身份时为可 press button（与鼠标共用
    /// ``CandidatePanelController/dispatchSelection(_:)``）；旧 fixture 缺 stamp 时
    /// 退化为只读 `staticText`。与绘制同源于 `layout.supplementCells`（没画就不出现）。
    private func supplementAccessibilityChildren(for layout: CandidatePanelLayout,
                                                 payloads: [CandidateSelectionPayload?]) -> [AccessibilityChild] {
        zip(layout.supplementCells, payloads).map { supplement, payload in
            let element: NSAccessibilityElement
            if let panel, let payload {
                element = CandidateSupplementAccessibilityElement(panel: panel, payload: payload)
            } else {
                element = NSAccessibilityElement()
                element.setAccessibilityRole(.staticText)
                element.setAccessibilityHelp("L2 补充候选缺少完整身份，只读，不可提交")
                element.setAccessibilityParent(self)
            }
            let prefix = layout.numberLabel(forSupplementIndex: supplement.index).map { "\($0) " } ?? ""
            element.setAccessibilityLabel("\(prefix)补充候选 \(supplement.text)")
            element.setAccessibilitySelected(supplement.index == layout.supplementHighlight)
            return AccessibilityChild(element: element, frame: supplement.frame, isSupplementOrLead: true)
        }
    }

    /// 编号仅顶行存在；无编号时 AX 标签只读正文。
    private func accessibilityLabel(for absolute: UInt32, layout: CandidatePanelLayout) -> String {
        let text = text(for: absolute)
        let label = layout.numberLabel(forAbsolute: absolute).map { "\($0) \(text)" } ?? text
        if showsCorrectionAccent(for: absolute) { return "\(label) AI 纠错候选" }
        if showsPromotionStar(for: absolute) { return "\(label) AI 推荐候选" }
        return label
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

/// L2 补充候选 AX 按钮：press 与 mouse-up 共用同一条 ``CandidatePanelController/dispatchSelection(_:)``，
/// payload 在创建时已由面板按 L2 身份（tokenID + generation + stamp）派生。
@MainActor
final class CandidateSupplementAccessibilityElement: NSAccessibilityElement {
    private nonisolated let press: @MainActor @Sendable () -> Bool

    init(panel: CandidatePanelController, payload: CandidateSelectionPayload) {
        self.press = { [weak panel] in
            panel?.dispatchSelection(payload) ?? false
        }
        super.init()
        self.setAccessibilityRole(.button)
        self.setAccessibilityLabel("补充候选")
        self.setAccessibilityParent(panel.listView)
    }

    override func accessibilityPerformPress() -> Bool {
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
