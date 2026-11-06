import LingxiIOSLayout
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
                             router: KeyboardInteractionRouter, tokens: [KeyboardCandidateToken]) -> [UIAccessibilityElement] {
        let candidates: [UIAccessibilityElement] = layout.candidateStrip.cells.compactMap { cell in
            guard cell.accessibilityFrame.width > 0 && cell.accessibilityFrame.height > 0,
                  let token = tokens.first(where: { $0.identity == cell.candidate.identity }) else { return nil }
            let element = KeyboardAccessibilityElement(container: canvas, label: cell.candidate.text,
                identifier: "candidate-\(cell.candidate.absoluteIndex)", frame: cell.accessibilityFrame,
                enabled: router.acceptsText, selected: cell.isHighlighted) { router.activate(.candidate(token)) }
            element.accessibilityValue = cell.isHighlighted ? "当前候选" : "候选"
            element.accessibilityCustomActions = pageActions(router: router)
            return element
        }
        let controls: [UIAccessibilityElement] = (layout.candidateStrip.toggle.map { [$0] } ?? []).map { control in
            controlElement(control, canvas: canvas, router: router)
        } + layout.candidateStrip.pageControls.map { controlElement($0, canvas: canvas, router: router) }
        let keys: [UIAccessibilityElement] = (layout.rows.flatMap { $0 } + layout.bottomActions).map { key in
            let binding = KeyboardActivation.bind(key.action, tokens: tokens)
            let element = KeyboardAccessibilityElement(container: canvas, label: key.accessibilityLabel,
                identifier: key.accessibilityIdentifier, frame: key.accessibilityFrame,
                enabled: key.isEnabled && binding != nil) {
                    guard let binding else { return false }
                    return router.activate(binding)
                }
            if case .width = key.action { element.accessibilityValue = key.label }
            if key.action == .shift { element.accessibilityValue = key.label }
            return element
        }
        let diagnostic: [UIAccessibilityElement]
        if let frame = layout.candidateStrip.diagnosticFrame {
            let element = UIAccessibilityElement(accessibilityContainer: canvas)
            element.accessibilityLabel = "请先完成选词，标点未插入"
            element.accessibilityIdentifier = "partial-settlement-diagnostic"
            element.accessibilityTraits = .staticText
            element.accessibilityFrameInContainerSpace = frame.cgRect
            diagnostic = [element]
        } else { diagnostic = [] }
        return diagnostic + candidates + controls + keys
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
