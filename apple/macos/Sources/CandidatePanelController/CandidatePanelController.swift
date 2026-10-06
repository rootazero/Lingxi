import AppKit
import RustHostBridge

/// 候选窗口控制器（Task 3 **存根**）。
///
/// ## 范围
/// Task 3 只保证：面板可以创建、隐藏、被帧更新（不渲染）。定位与渲染
/// （光标下方/不足时上方、clamp 到 `NSScreen.visibleFrame`、候选高亮、
/// 点击归一化为 `Select(index)`）属于 Task 4（§7.4 / §8）。
///
/// ## 主线程
/// 所有 `NSPanel` 操作必须在主线程；该类整体 `@MainActor`。调用方
/// （``InputController`` 的 IMK 回调，运行在主线程）通过
/// `MainActor.assumeIsolated` 进入。
@MainActor
public final class CandidatePanelController {
    /// 面板点击某候选后回调序号（Task 4 接入点击处理）。
    public var onSelect: ((UInt32) -> Void)?

    private var panel: NSPanel?
    private var lastFrame: FrameSnapshot?

    public init() {}

    /// 显示/更新候选面板。
    ///
    /// - Parameters:
    ///   - frame: 当前帧（Task 4 用于渲染）。
    ///   - cursorRect: 光标矩形（Task 4 用于定位）。
    ///   - targetScreen: 目标屏幕（Task 4 用于 clamp）。
    public func show(frame: FrameSnapshot, cursorRect: NSRect, targetScreen: NSScreen?) {
        lastFrame = frame
        let panel = panel ?? makePanel()
        self.panel = panel
        // Task 4：按 cursorRect/targetScreen 定位并渲染候选，然后 orderFront。
        _ = cursorRect
        _ = targetScreen
    }

    /// 用新帧更新已显示的面板内容。
    public func update(frame: FrameSnapshot) {
        lastFrame = frame
        // Task 4：重建候选行并一次性刷新视图（§8）。
    }

    /// 隐藏候选面板。
    public func hide() {
        panel?.orderOut(nil)
    }

    /// 最近一次收到的帧；供 Task 4 渲染与测试观察。
    public var currentFrame: FrameSnapshot? { lastFrame }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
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
        return panel
    }
}
