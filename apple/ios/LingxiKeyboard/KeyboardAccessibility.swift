import LingxiIOSLayout
import LingxiIOSShared
import UIKit

@MainActor
private final class KeyboardAccessibilityElement: UIAccessibilityElement {
    let activate: () -> Bool
    init(container: UIView, label: String, identifier: String, frame: KeyboardRect,
         enabled: Bool, selected: Bool = false, activate: @escaping () -> Bool) {
        self.activate = activate
        super.init(accessibilityContainer: container)
        accessibilityLabel = label
        accessibilityIdentifier = identifier
        accessibilityFrameInContainerSpace = frame.cgRect
        accessibilityTraits = enabled ? [.button] : [.button, .notEnabled]
        if selected { accessibilityTraits.insert(.selected) }
    }
    override func accessibilityActivate() -> Bool {
        guard !accessibilityTraits.contains(.notEnabled) else { return false }
        return activate()
    }
}

@MainActor
enum KeyboardAccessibility {
    static func makeElements(from layout: KeyboardLayout, in canvas: UIView,
                             router: KeyboardInteractionRouter, tokens: [KeyboardCandidateToken],
                             statusMessage: String? = nil, panelEchoText: String = "") -> [UIAccessibilityElement] {
        let candidates: [UIAccessibilityElement] = layout.candidateStrip.cells.compactMap { cell in
            guard cell.accessibilityFrame.width > 0 && cell.accessibilityFrame.height > 0,
                  let binding = KeyboardActivation.bind(cell.candidate, tokens: tokens, epoch: router.engineEpoch) else { return nil }
            let label = cell.candidate.text + (cell.candidate.isAI ? "，AI 建议" : "")
            let identifier = cell.candidate.absoluteIndex.map { "candidate-\($0)" } ?? "candidate-ai-\(cell.candidate.target)"
            let element = KeyboardAccessibilityElement(container: canvas, label: label,
                identifier: identifier, frame: cell.accessibilityFrame,
                enabled: router.acceptsText, selected: cell.isHighlighted) { router.activate(binding) }
            element.accessibilityValue = cell.isHighlighted ? "当前候选" : "候选"
            element.accessibilityCustomActions = pageActions(router: router)
            return element
        }
        let controls: [UIAccessibilityElement] = (layout.candidateStrip.toggle.map { [$0] } ?? []).map { control in
            controlElement(control, canvas: canvas, router: router)
        } + layout.candidateStrip.pageControls.map { controlElement($0, canvas: canvas, router: router) }
        let keys: [UIAccessibilityElement] = layout.keys.map { key in
            let binding = KeyboardActivation.bind(key.action, tokens: tokens,
                items: layout.candidateStrip.cells.map(\.candidate), epoch: router.engineEpoch)
            let element = KeyboardAccessibilityElement(container: canvas, label: key.accessibilityLabel,
                identifier: key.accessibilityIdentifier, frame: key.accessibilityFrame,
                enabled: key.isEnabled && binding != nil) {
                    guard let binding else { return false }
                    return router.activate(binding)
                }
            if case .width = key.action { element.accessibilityValue = key.label }
            if key.action == .shift { element.accessibilityValue = key.label }
            let isSchemeKey = key.action == .switchToLatin ||
                (key.action == .space && layout.mode == .iPhonePortrait)
            if isSchemeKey {
                element.accessibilityHint = key.action == .space ? "长按选择拼音方案" : "轻点切换中英文；长按选择拼音方案"
                element.accessibilityCustomActions = [
                    UIAccessibilityCustomAction(name: "全拼") { _ in router.selectScheme(.quanpin) },
                    UIAccessibilityCustomAction(name: "小鹤双拼") { _ in router.selectScheme(.xiaohe) }
                ]
            }
            return element
        }
        let metadata: [UIAccessibilityElement] = [
            (layout.candidateStrip.diagnosticFrame, statusMessage ?? router.diagnostic, "keyboard-status"),
            (layout.candidateStrip.panelEchoFrame, panelEchoText.isEmpty ? nil : panelEchoText, "panel-echo")
        ].compactMap { frame, text, identifier in
            guard let frame, let text else { return nil }
            let element = UIAccessibilityElement(accessibilityContainer: canvas)
            element.accessibilityLabel = text
            element.accessibilityIdentifier = identifier
            element.accessibilityTraits = .staticText
            element.accessibilityFrameInContainerSpace = frame.cgRect
            return element
        }
        return metadata + candidates + controls + keys
    }

    private static func controlElement(_ control: CandidateStripLayout.Toggle, canvas: UIView,
                                       router: KeyboardInteractionRouter) -> UIAccessibilityElement {
        let action = CandidateStripView.activation(control.action)
        let element = KeyboardAccessibilityElement(container: canvas, label: CandidateStripView.label(control.action),
            identifier: "candidate-control-\(control.action)", frame: control.accessibilityFrame,
            enabled: router.acceptsText) { router.activate(action) }
        element.accessibilityCustomActions = pageActions(router: router)
        return element
    }

    private static func pageActions(router: KeyboardInteractionRouter) -> [UIAccessibilityCustomAction] {
        [UIAccessibilityCustomAction(name: "上一页") { _ in router.activate(.key(.page(-1))) },
         UIAccessibilityCustomAction(name: "下一页") { _ in router.activate(.key(.page(1))) }]
    }
}
