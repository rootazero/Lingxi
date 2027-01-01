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
                             statusMessage: String? = nil, panelEchoText: String = "",
                             notice: String? = nil) -> [UIAccessibilityElement] {
        let candidateRevision = router.candidateRevision
        let candidates: [UIAccessibilityElement] = layout.candidateStrip.cells.compactMap { cell in
            guard cell.accessibilityFrame.width > 0 && cell.accessibilityFrame.height > 0,
                  let binding = KeyboardActivation.bind(cell.candidate, tokens: tokens, epoch: router.engineEpoch, revision: candidateRevision) else { return nil }
            let label = cell.candidate.text + (cell.candidate.isAI ? "，AI 建议" : "")
            let identifier = cell.candidate.absoluteIndex.map { "candidate-\($0)" } ?? "candidate-ai-\(cell.candidate.target)"
            let element = KeyboardAccessibilityElement(container: canvas, label: label,
                identifier: identifier, frame: cell.accessibilityFrame,
                enabled: router.acceptsText, selected: cell.isHighlighted) {
                    candidateRevision == router.candidateRevision && router.activate(binding)
                }
            element.accessibilityValue = cell.isHighlighted ? "当前候选" : "候选"
            element.accessibilityCustomActions = pageActions(router: router)
            return element
        }
        let controls: [UIAccessibilityElement] = (layout.candidateStrip.toggle.map { [$0] } ?? []).map { control in
            controlElement(control, canvas: canvas, router: router)
        } + layout.candidateStrip.pageControls.map { controlElement($0, canvas: canvas, router: router) }
        let keys: [UIAccessibilityElement] = layout.keys.map { key in
            let binding = KeyboardActivation.bind(key.action, tokens: tokens,
                items: layout.candidateStrip.cells.map(\.candidate), epoch: router.engineEpoch, revision: candidateRevision)
            let selected: Bool
            if case .emojiCategory(let rawValue) = key.action {
                selected = router.inputState.emojiCategory.rawValue == Int(rawValue)
            } else {
                selected = false
            }
            let element = KeyboardAccessibilityElement(container: canvas, label: key.accessibilityLabel,
                identifier: key.accessibilityIdentifier, frame: key.accessibilityFrame,
                enabled: key.isEnabled && binding != nil, selected: selected) {
                    guard let binding else { return false }
                    if case .candidateSlot = key.action, candidateRevision != router.candidateRevision { return false }
                    return router.activate(binding)
                }
            if case .width = key.action { element.accessibilityValue = key.label }
            if key.action == .shift { element.accessibilityValue = key.label }
            if key.action == .space { element.accessibilityHint = "长按后左右滑动移动光标" }
            if key.action == .switchToLatin {
                element.accessibilityHint = "轻点切换中英文，长按选择拼音方案"
                element.accessibilityCustomActions = IOSInputScheme.allCases.map { scheme in
                    UIAccessibilityCustomAction(name: scheme.displayName) { _ in router.selectScheme(scheme) }
                }
            }
            return element
        }
        let metadata: [UIAccessibilityElement] = [
            (layout.candidateStrip.diagnosticFrame, statusMessage ?? router.diagnostic, "keyboard-status"),
            (layout.candidateStrip.panelEchoFrame, panelEchoText.isEmpty ? nil : panelEchoText, "panel-echo"),
            (layout.candidateStrip.contentFrame, notice, "candidate-notice")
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

    static func makeEmojiCategoryElements(in canvas: UIView, frame: CGRect,
                                          selected: KeyboardPanelCatalog.EmojiCategory,
                                          router: KeyboardInteractionRouter) -> [UIAccessibilityElement] {
        let categories = KeyboardPanelCatalog.EmojiCategory.allCases
        let toolbar = CGRect(x: frame.minX + 8, y: frame.maxY - 14, width: frame.width - 16, height: 14)
        let width = toolbar.width / CGFloat(categories.count)
        return categories.enumerated().map { index, category in
            let element = KeyboardAccessibilityElement(container: canvas,
                label: category.title, identifier: "emoji-category-\(category.rawValue)",
                frame: KeyboardRect(x: toolbar.minX + CGFloat(index) * width, y: toolbar.minY,
                                    width: width, height: toolbar.height),
                enabled: router.acceptsText, selected: category == selected) {
                    router.activate(.key(.emojiCategory(Int16(category.rawValue))))
                }
            element.accessibilityValue = category == selected ? "当前分类" : "表情分类"
            return element
        }
    }

    private static func controlElement(_ control: CandidateStripLayout.Toggle, canvas: UIView,
                                       router: KeyboardInteractionRouter) -> UIAccessibilityElement {
        let candidateRevision = router.candidateRevision
        let action = CandidateStripView.activation(control.action)
        let element = KeyboardAccessibilityElement(container: canvas, label: CandidateStripView.label(control.action),
            identifier: "candidate-control-\(control.action)", frame: control.accessibilityFrame,
            enabled: router.acceptsText) { candidateRevision == router.candidateRevision && router.activate(action) }
        element.accessibilityCustomActions = pageActions(router: router)
        return element
    }

    private static func pageActions(router: KeyboardInteractionRouter) -> [UIAccessibilityCustomAction] {
        let candidateRevision = router.candidateRevision
        return [UIAccessibilityCustomAction(name: "上一页") { _ in candidateRevision == router.candidateRevision && router.activate(.key(.page(-1))) },
         UIAccessibilityCustomAction(name: "下一页") { _ in candidateRevision == router.candidateRevision && router.activate(.key(.page(1))) }]
    }
}
