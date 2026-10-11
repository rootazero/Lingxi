import AppKit
import CandidatePanelController

/// 同进程单例偏好窗口；仅保存持久值，不写客户端或提前修改组合快照。
@MainActor
public final class PreferencesWindowController: NSWindowController {
    public static let shared = PreferencesWindowController()

    private let pinyinCheckbox = NSButton(checkboxWithTitle: "在候选窗显示拼音", target: nil, action: nil)
    private static let explanation = "内联拼音仍显示；当前输入结束后生效"

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 140),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "灵犀偏好设置"
        window.isReleasedWhenClosed = false
        super.init(window: window)

        pinyinCheckbox.target = self
        pinyinCheckbox.action = #selector(togglePinyin(_:))
        pinyinCheckbox.setAccessibilityLabel("在候选窗显示拼音")
        pinyinCheckbox.setAccessibilityHelp(Self.explanation)
        let explanationLabel = NSTextField(labelWithString: Self.explanation)
        explanationLabel.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [pinyinCheckbox, explanationLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        if let content = window.contentView {
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
                stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
            ])
        }
        window.center()
        readStoredValue()
    }

    required init?(coder: NSCoder) { nil }

    /// 重复打开只前置同一窗口；每次展示回读实际持久值。
    public func showWindow() {
        readStoredValue()
        NSApplication.shared.activate(ignoringOtherApps: true)
        super.showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePinyin(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: CandidateLayoutPreferences.showPinyinKey)
        readStoredValue()
    }

    private func readStoredValue() {
        pinyinCheckbox.state = CandidateLayoutPreferences.strictBool(
            UserDefaults.standard.object(forKey: CandidateLayoutPreferences.showPinyinKey)
        ) ? .on : .off
    }
}
