import AppKit

/// AI 续写独立区的动作通知契约（产品稿 §7、契约 §4.1）。
///
/// 与 ``CandidatePanelSelection`` 同模式：面板只发布 `object = 控制器自身` 的通知，宿主按
/// object 过滤。动作只有「接受」与「关闭」两个独立控件；空格、数字、Enter、Tab 永不经此。
/// `token` 绑定发出动作时面板展示的那一条续写，旧 token 由宿主拒绝。
public enum ContinuationPanelAction: Equatable, Sendable {
    case accept(token: UInt64)
    case close(token: UInt64)

    public static let notificationName = Notification.Name("Lingxi.ContinuationPanelAction")
    static let actionKey = "action"
    static let tokenKey = "token"

    /// 从通知 `userInfo` 解出动作。
    public static func action(from userInfo: [AnyHashable: Any]?) -> ContinuationPanelAction? {
        guard let token = userInfo?[tokenKey] as? UInt64, let kind = userInfo?[actionKey] as? String else {
            return nil
        }
        switch kind {
        case "accept": return .accept(token: token)
        case "close": return .close(token: token)
        default: return nil
        }
    }

    var userInfo: [AnyHashable: Any] {
        switch self {
        case let .accept(token): return [Self.actionKey: "accept", Self.tokenKey: token]
        case let .close(token): return [Self.actionKey: "close", Self.tokenKey: token]
        }
    }
}

/// 一条可展示的续写：完整 expected_commit 前缀 + 模型 suffix，二者分色显示。
public struct ContinuationDisplay: Equatable, Sendable {
    public let prefix: String
    public let suffix: String
    public let token: UInt64

    public init(prefix: String, suffix: String, token: UInt64) {
        self.prefix = prefix
        self.suffix = suffix
        self.token = token
    }
}

/// 续写面板的展示策略；`.offscreen` 保留真实可见状态与布局回调，但把窗口置于屏幕外；`.headless` 保留真实布局与状态更新但不把窗口置前。
public enum ContinuationPanelPresentation: Equatable, Sendable {
    case normal
    case offscreen
    case headless
}

/// 候选列表之外的 AI 续写独立区：「AI 续写」标识 + 全文（前缀弱化、续写正文）+「接受续写」/关闭。
///
/// 非激活面板，不抢焦点；不进入候选 AX 树、编号或命中映射；不写 marked text。
/// 续写全文按最大宽度换行，不截断。只有点击「接受续写」才发布接受动作。
@MainActor
public final class ContinuationPanelController {
    /// 面板内边距、按钮间距与最大正文宽度（pt）。
    private enum Metrics {
        static let inset: CGFloat = 10
        static let spacing: CGFloat = 8
        static let maxTextWidth: CGFloat = 360
        static let gap: CGFloat = 4
        static let cornerRadius: CGFloat = 10
    }

    public private(set) var current: ContinuationDisplay?
    private var panel: NSPanel?
    private let badge = NSTextField(labelWithString: "AI 续写")
    private let body = NSTextField(wrappingLabelWithString: "")
    private lazy var acceptButton = NSButton(title: "接受续写", target: self, action: #selector(acceptClicked))
    private lazy var closeButton = NSButton(title: "关闭", target: self, action: #selector(closeClicked))

    private let presentation: ContinuationPanelPresentation

    public init(presentation: ContinuationPanelPresentation = .normal) {
        self.presentation = presentation
    }

    public var isVisible: Bool { current != nil && (panel?.isVisible ?? false) }

    /// 展示续写；锚定在光标行上方（候选面板在下方），空间不足时翻到下方。
    public func show(_ display: ContinuationDisplay, cursorRect: NSRect, targetScreen: NSScreen?) {
        current = display
        body.attributedStringValue = Self.text(display)
        let panel = panel ?? makePanel()
        self.panel = panel
        let size = layout(in: panel)
        let screen = targetScreen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: cursorRect.minX, y: 0, width: size.width, height: size.height)
        panel.setFrame(Self.placement(anchor: cursorRect, size: size, visibleFrame: visible), display: true)
        if presentation == .offscreen {
            panel.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        }
        if presentation != .headless {
            panel.orderFrontRegardless()
        }
    }

    /// 隐藏并丢弃当前续写；旧 token 随之失效。
    public func hide() {
        current = nil
        panel?.orderOut(nil)
    }

    /// 「接受续写」控件（测试与 AX 同路径）。
    public func performAccept() {
        guard let token = current?.token else { return }
        post(.accept(token: token))
    }

    /// 关闭控件：只清显示，不产生 commit。
    public func performClose() {
        guard let token = current?.token else { return }
        post(.close(token: token))
    }

    @objc private func acceptClicked() { performAccept() }
    @objc private func closeClicked() { performClose() }

    private func post(_ action: ContinuationPanelAction) {
        NotificationCenter.default.post(name: ContinuationPanelAction.notificationName, object: self,
                                        userInfo: action.userInfo)
    }

    private static func text(_ display: ContinuationDisplay) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let text = NSMutableAttributedString(string: display.prefix,
            attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        text.append(NSAttributedString(string: display.suffix,
            attributes: [.font: font, .foregroundColor: NSColor.labelColor]))
        return text
    }

    /// 光标行上方优先；越出可见区则放到行下方，再水平夹回屏幕内。
    nonisolated static func placement(anchor: NSRect, size: NSSize, visibleFrame: NSRect) -> NSRect {
        var y = anchor.maxY + Metrics.gap
        if y + size.height > visibleFrame.maxY { y = anchor.minY - Metrics.gap - size.height }
        let x = min(max(anchor.minX, visibleFrame.minX), max(visibleFrame.minX, visibleFrame.maxX - size.width))
        return NSRect(x: x, y: max(y, visibleFrame.minY), width: size.width, height: size.height)
    }

    private func layout(in panel: NSPanel) -> NSSize {
        body.preferredMaxLayoutWidth = Metrics.maxTextWidth
        let badgeSize = badge.fittingSize
        let bodySize = body.sizeThatFits(NSSize(width: Metrics.maxTextWidth, height: .greatestFiniteMagnitude))
        let accept = acceptButton.fittingSize
        let close = closeButton.fittingSize
        let buttonsWidth = accept.width + Metrics.spacing + close.width
        let width = max(badgeSize.width, bodySize.width, buttonsWidth) + Metrics.inset * 2
        let height = Metrics.inset * 2 + badgeSize.height + bodySize.height + max(accept.height, close.height)
            + Metrics.spacing * 2
        var y = height - Metrics.inset - badgeSize.height
        badge.frame = NSRect(x: Metrics.inset, y: y, width: badgeSize.width, height: badgeSize.height)
        y -= Metrics.spacing + bodySize.height
        body.frame = NSRect(x: Metrics.inset, y: y, width: width - Metrics.inset * 2, height: bodySize.height)
        closeButton.frame = NSRect(x: width - Metrics.inset - close.width, y: Metrics.inset,
                                   width: close.width, height: close.height)
        acceptButton.frame = NSRect(x: closeButton.frame.minX - Metrics.spacing - accept.width, y: Metrics.inset,
                                    width: accept.width, height: accept.height)
        return NSSize(width: width, height: height)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let content = NSVisualEffectView()
        content.material = .popover
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = Metrics.cornerRadius
        content.layer?.masksToBounds = true
        badge.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        badge.textColor = .controlAccentColor
        badge.setAccessibilityLabel("AI 续写，非候选")
        acceptButton.bezelStyle = .rounded
        acceptButton.keyEquivalent = ""
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = ""
        for view in [badge, body, acceptButton, closeButton] { content.addSubview(view) }
        panel.contentView = content
        return panel
    }
}
