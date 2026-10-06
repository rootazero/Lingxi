import AppKit
import Foundation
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

    public init(theme: CandidateTheme = .system) {
        self.theme = theme
        self.listView.theme = theme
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

    /// 显示/更新候选面板。
    public func show(frame: FrameSnapshot, cursorRect: NSRect, targetScreen: NSScreen?) {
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

    /// 隐藏候选面板。
    public func hide() {
        listView.message = nil
        panel?.orderOut(nil)
    }

    // MARK: - 内部

    private func present(cursorRect: NSRect, targetScreen: NSScreen?) {
        // 外观随时间变化重算（浅 / 深色 + Reduce Motion）。
        theme = CandidateTheme.make(
            appearance: CandidateTheme.appearance(for: NSApp.effectiveAppearance),
            reduceMotion: CandidateTheme.systemReducesMotion
        )
        listView.theme = theme
        let panel = panel ?? makePanel()
        self.panel = panel
        refresh(panel: panel, cursorRect: cursorRect, targetScreen: targetScreen)
        // 非激活面板：不抢焦点，直接前置。
        panel.orderFrontRegardless()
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
/// 使用 `isFlipped` 让行布局从顶部向下推进；高亮只改背景色，**不改变行高**（§8）。
@MainActor
private final class CandidateListView: NSView {
    var snapshot: FrameSnapshot?
    var message: String?
    var theme = CandidateTheme.system {
        didSet { needsDisplay = true }
    }
    var onSelect: (@MainActor (UInt32) -> Void)?

    override var isFlipped: Bool { true }

    // MARK: 尺寸

    /// 面板期望尺寸。
    func measuredSize() -> NSSize {
        let insets = theme.contentInsets
        var width: CGFloat = 0
        var height = insets.top + insets.bottom

        if let message, !message.isEmpty {
            width = max(width, textWidth(message, font: theme.font))
            height += theme.baseLine
        }

        let preedit = preeditText
        if !preedit.isEmpty {
            width = max(width, textWidth(preedit, font: theme.font))
            height += theme.baseLine
        }

        for (index, candidate) in candidates.enumerated() {
            let number = numberLabel(index)
            let numberWidth = textWidth(number, font: theme.font)
            width = max(width, numberWidth + 6 + textWidth(candidate.text, font: theme.font))
            height += theme.baseLine
            if index < candidates.count - 1 {
                height += theme.itemSpacing
            }
        }

        width += insets.left + insets.right
        let minimumHeight = insets.top + theme.baseLine + insets.bottom
        return NSSize(width: max(width, 40), height: max(height, minimumHeight))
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

        for (index, candidate) in candidates.enumerated() {
            let rowRect = candidateRowRect(index)
            if snapshot?.isHighlighted(row: index) == true {
                theme.highlightColor.setFill()
                NSBezierPath(
                    roundedRect: rowRect.insetBy(dx: -2, dy: 0),
                    xRadius: 4,
                    yRadius: 4
                ).fill()
            }
            drawText(
                numberLabel(index),
                at: NSPoint(x: insets.left, y: rowRect.minY),
                color: theme.annotationColor,
                font: theme.font
            )
            drawText(
                candidate.text,
                at: NSPoint(x: insets.left + numberColumnWidth, y: rowRect.minY),
                color: theme.textColor,
                font: theme.font
            )
            y += theme.baseLine + theme.itemSpacing
        }
    }

    // MARK: 命中测试

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = candidateIndex(at: point), let snapshot else { return }
        // 窗口内相对行 → 绝对候选下标（唯一转换来源，见 `CandidateClick`）。
        onSelect?(CandidateClick.absoluteIndex(row: index, windowStart: snapshot.windowStart))
    }

    // MARK: 辅助

    private var candidates: [CandidateItem] { snapshot?.candidates ?? [] }

    /// 预编辑回显文本：把全部段（含 committed）拼接，仅用于面板内联展示。
    private var preeditText: String {
        snapshot?.panelEchoText ?? ""
    }

    private var numberColumnWidth: CGFloat {
        let widest = max(candidates.count, 1)
        return textWidth(numberLabel(widest - 1), font: theme.font) + 6
    }

    private func numberLabel(_ index: Int) -> String {
        let number = Int(snapshot?.windowStart ?? 0) + index + 1
        return "\(number)."
    }

    /// 候选 `index` 的行矩形（视图坐标，flipped）。
    private func candidateRowRect(_ index: Int) -> CGRect {
        let insets = theme.contentInsets
        var y = insets.top
        if message?.isEmpty == false { y += theme.baseLine }
        if !preeditText.isEmpty { y += theme.baseLine }
        y += CGFloat(index) * (theme.baseLine + theme.itemSpacing)
        let width = bounds.width - insets.left - insets.right
        return CGRect(x: insets.left, y: y, width: max(width, 1), height: theme.baseLine)
    }

    private func candidateIndex(at point: NSPoint) -> Int? {
        for index in candidates.indices where candidateRowRect(index).insetBy(dx: 0, dy: -1).contains(point) {
            return index
        }
        return nil
    }

    private func textWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private func drawText(_ text: String, at point: NSPoint, color: NSColor, font: NSFont) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        (text as NSString).draw(at: point, withAttributes: attributes)
    }

    // MARK: 辅助功能（AX）

    override func accessibilityChildren() -> [Any]? {
        var elements: [Any] = []
        for (index, candidate) in candidates.enumerated() {
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel("\(numberLabel(index)) \(candidate.text)")
            element.setAccessibilitySelected(snapshot?.isHighlighted(row: index) == true)
            element.setAccessibilityFrame(screenRect(for: candidateRowRect(index)))
            element.setAccessibilityParent(self)
            elements.append(element)
        }
        return elements
    }

    private func screenRect(for rect: CGRect) -> CGRect {
        let windowRect = convert(rect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }
}
