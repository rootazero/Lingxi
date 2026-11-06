import LingxiIOSLayout
import LingxiIOSShared
import UIKit

@MainActor
final class KeyboardRootView: UIView {
    private enum Target { case shift, inputModeList, key(KeyboardActivation), candidate(KeyboardActivation, KeyboardRect) }
    private struct Contact {
        let start: CGPoint
        var last: CGPoint
        var target: Target?
        var key: KeyboardKeyLayout?
        let bubble: Int
        var scrolling = false
        var candidateEscaped = false
    }
    let router: KeyboardInteractionRouter
    private(set) var keyboardLayout: KeyboardLayout?
    private var renderedFrame: IOSFrame?
    private var tokens: [KeyboardCandidateToken] = []
    private var contacts: [Int: Contact] = [:]
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let surface = KeyboardDrawingSurface()
    private let bubbles: [CAShapeLayer] = (0..<2).map { _ in
        let layer = CAShapeLayer()
        let text = CATextLayer()
        text.alignmentMode = .center
        layer.addSublayer(text)
        layer.isHidden = true
        return layer
    }
    var onTraitsChange: () -> Void = {}
    var statusMessage: String?

    init(router: KeyboardInteractionRouter) {
        self.router = router
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        isOpaque = false
        material.isUserInteractionEnabled = false
        addSubview(material)
        surface.backgroundColor = .clear
        surface.isUserInteractionEnabled = false
        surface.isAccessibilityElement = false
        surface.render = { [weak self] in self?.drawCanvas() }
        addSubview(surface)
        for bubble in bubbles { layer.addSublayer(bubble) }
        updateMaterial()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
                                UITraitPreferredContentSizeCategory.self]) { (view: KeyboardRootView, _: UITraitCollection) in
            view.updateMaterial()
            view.onTraitsChange()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(transparencyChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() { super.layoutSubviews(); material.frame = bounds; surface.frame = bounds }

    override func setNeedsDisplay() { super.setNeedsDisplay(); surface.setNeedsDisplay() }

    private func updateMaterial() {
        material.isHidden = UIAccessibility.isReduceTransparencyEnabled
        backgroundColor = UIAccessibility.isReduceTransparencyEnabled ? .systemBackground : .clear
        setNeedsDisplay()
    }

    @objc private func transparencyChanged() { updateMaterial() }

    func render(layout: KeyboardLayout, frame: IOSFrame, tokens: [KeyboardCandidateToken]) {
        keyboardLayout = layout
        renderedFrame = frame
        self.tokens = tokens
        router.acceptScrollOffset(layout.candidateStrip.scrollOffset)
        accessibilityElements = KeyboardAccessibility.makeElements(from: layout, in: self, router: router, tokens: tokens)
        accessibilityHint = statusMessage
        setNeedsDisplay()
    }

    private func drawCanvas() {
        guard let layout = keyboardLayout else { return }
        for key in layout.rows.flatMap({ $0 }) + layout.bottomActions {
            let pressed = contacts.values.contains { $0.key?.accessibilityIdentifier == key.accessibilityIdentifier }
            KeyboardKeyView.draw(key, pressed: pressed, traits: traitCollection)
        }
        CandidateStripView.draw(layout.candidateStrip, traits: traitCollection)
        if layout.candidateStrip.cells.isEmpty {
            let message = statusMessage ?? renderedFrame?.panelEchoText ?? ""
            KeyboardKeyView.drawText(message, in: CGRect(x: 16, y: 0, width: max(0, bounds.width - 32), height: 44),
                font: .preferredFont(forTextStyle: .footnote), color: .secondaryLabel)
        }
    }

    /// Shared value-touch path used by UIKit callbacks; no synthesized UIKit events or controls.
    func beginTouch(id: Int, at point: CGPoint, forwardInputModeList: (() -> Void)? = nil) {
        guard contacts.count < bubbles.count else { return }
        let found = target(at: point)
        let used = Set(contacts.values.map(\.bubble))
        guard let index = bubbles.indices.first(where: { !used.contains($0) }) else { return }
        if found.0 != nil && found.1?.action != .shift { router.beginChordContact() }
        if case .key(.key(.globe)) = found.0, let forwardInputModeList {
            contacts[id] = Contact(start: point, last: point, target: .inputModeList, key: found.1, bubble: index)
            forwardInputModeList()
            return // Retain the full list gesture. Release must never also call advance.
        }
        contacts[id] = Contact(start: point, last: point, target: found.0, key: found.1, bubble: index)
        if case .shift = found.0, !router.inputState.shiftHeld { router.beginShift() }
        showBubble(index, key: found.1)
        setNeedsDisplay()
    }

    func moveTouch(id: Int, to point: CGPoint, forwardInputModeList: (() -> Void)? = nil) {
        guard var contact = contacts[id] else { return }
        if case .inputModeList = contact.target {
            forwardInputModeList?()
            return
        }
        if case .candidate = contact.target {
            let vertical = router.candidatesExpanded
            let distance = vertical ? point.y - contact.start.y : point.x - contact.start.x
            let offAxis = vertical ? point.x - contact.start.x : point.y - contact.start.y
            let insidePanel = keyboardLayout?.candidateStrip.contentFrame.cgRect.contains(point) == true
            if abs(offAxis) > 8 && !insidePanel { contact.candidateEscaped = true }
            if !contact.candidateEscaped && (abs(distance) > 8 || contact.scrolling) {
                contact.scrolling = true
                let delta = vertical ? contact.last.y - point.y : contact.last.x - point.x
                // Store before publication: render may run synchronously from onChange.
                contact.last = point
                contacts[id] = contact
                router.scroll(by: delta)
                return
            }
        } else if case .shift = contact.target {
            contact.last = point; contacts[id] = contact; return
        } else {
            let found = target(at: point)
            // A stationary release must retain the original digit-slot token across renders.
            if found.1?.accessibilityIdentifier != contact.key?.accessibilityIdentifier {
                contact.target = found.0; contact.key = found.1
            }
            showBubble(contact.bubble, key: contact.key)
        }
        contact.last = point
        contacts[id] = contact
        setNeedsDisplay()
    }

    func endTouch(id: Int, at point: CGPoint, forwardInputModeList: (() -> Void)? = nil) {
        if case .inputModeList = contacts[id]?.target {
            contacts.removeValue(forKey: id)
            forwardInputModeList?()
            return
        }
        moveTouch(id: id, to: point)
        guard let contact = contacts.removeValue(forKey: id) else { return }
        bubbles[contact.bubble].isHidden = true
        if !contact.scrolling {
            switch contact.target {
            case .shift:
                if !contacts.values.contains(where: { $0.key?.action == .shift }) { router.endShift() }
            case .key(let activation): router.activate(activation)
            case .candidate(let activation, let frame):
                guard !contact.candidateEscaped, frame.cgRect.contains(point),
                      case .candidate(let token) = activation,
                      let current = keyboardLayout?.candidateStrip.cells.first(where: { $0.candidate.identity == token.identity }),
                      current.hitFrame.width > 0, current.hitFrame.height > 0,
                      current.hitFrame.cgRect.contains(point) else { break }
                router.activate(activation) // Retain the original token; current geometry only revokes eligibility.
            case .inputModeList, nil: break
            }
        }
        setNeedsDisplay()
    }

    /// Lifecycle-wide cleanup is distinct from UIKit cancelling only its supplied contacts.
    func cancelTouches(forwardInputModeList: (() -> Void)? = nil) {
        cancelTouches(ids: Set(contacts.keys), forwardInputModeList: forwardInputModeList)
    }

    func cancelTouches(ids: Set<Int>, forwardInputModeList: (() -> Void)? = nil) {
        let cancelled = ids.compactMap { contacts.removeValue(forKey: $0) }
        if cancelled.contains(where: { if case .inputModeList = $0.target { true } else { false } }) {
            forwardInputModeList?()
        }
        for contact in cancelled { bubbles[contact.bubble].isHidden = true }
        let removedShift = cancelled.contains { if case .shift = $0.target { true } else { false } }
        let remainingShift = contacts.values.contains { if case .shift = $0.target { true } else { false } }
        if removedShift && !remainingShift { router.endShift(cancelled: true) }
        setNeedsDisplay()
    }

    private func showBubble(_ index: Int, key: KeyboardKeyLayout?) {
        guard let key, case .literal = key.action else {
            if let key, case .input = key.action {
                KeyboardKeyView.configureBubble(bubbles[index], key: key, scale: traitCollection.displayScale); return
            }
            bubbles[index].isHidden = true; return
        }
        KeyboardKeyView.configureBubble(bubbles[index], key: key, scale: traitCollection.displayScale)
    }

    private func target(at point: CGPoint) -> (Target?, KeyboardKeyLayout?) {
        guard let layout = keyboardLayout else { return (nil, nil) }
        for control in (layout.candidateStrip.toggle.map { [$0] } ?? []) + layout.candidateStrip.pageControls {
            if control.hitFrame.cgRect.contains(point) && router.acceptsText {
                return (.key(CandidateStripView.activation(control.action)), nil)
            }
        }
        for cell in layout.candidateStrip.cells where cell.hitFrame.cgRect.contains(point) && router.acceptsText {
            if let token = tokens.first(where: { $0.identity == cell.candidate.identity }) {
                return (.candidate(.candidate(token), cell.hitFrame), nil)
            }
        }
        for key in layout.rows.flatMap({ $0 }) + layout.bottomActions where key.hitFrame.cgRect.contains(point) && key.isEnabled {
            if key.action == .shift { return (.shift, key) }
            if let binding = KeyboardActivation.bind(key.action, tokens: tokens) { return (.key(binding), key) }
        }
        return (nil, nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Modifier first when UIKit supplies simultaneous contacts in an unordered Set.
        let ordered = touches.sorted {
            let left = target(at: $0.location(in: self)).1?.action == .shift
            let right = target(at: $1.location(in: self)).1?.action == .shift
            return left == right ? $0.timestamp < $1.timestamp : left
        }
        for touch in ordered { beginTouch(id: touch.hash, at: touch.location(in: self), forwardInputModeList: inputModeForwarder(event)) }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { moveTouch(id: touch.hash, to: touch.location(in: self), forwardInputModeList: inputModeForwarder(event)) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        // Text first: ending a modifier at the same instant cannot turn a chord into a tap.
        let ordered = touches.sorted { contacts[$0.hash]?.key?.action != .shift && contacts[$1.hash]?.key?.action == .shift }
        for touch in ordered { endTouch(id: touch.hash, at: touch.location(in: self), forwardInputModeList: inputModeForwarder(event)) }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        cancelTouches(ids: Set(touches.map(\.hash)), forwardInputModeList: inputModeForwarder(event))
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard router.acceptsText, let layout = keyboardLayout, !layout.candidateStrip.cells.isEmpty else { return false }
        let vertical = router.candidatesExpanded
        let forward: Bool
        switch direction {
        case .next: forward = true
        case .previous: forward = false
        case .up where vertical, .left where !vertical: forward = true
        case .down where vertical, .right where !vertical: forward = false
        default: return false
        }
        let viewport = layout.candidateStrip.contentFrame
        let distance = vertical ? viewport.height : viewport.width
        let originalOffset = layout.candidateStrip.scrollOffset
        router.scroll(by: forward ? distance : -distance)
        // onChange publishes the same window through the shared geometry, including its clamp.
        guard let updated = keyboardLayout?.candidateStrip, updated.scrollOffset != originalOffset else { return false }
        UIAccessibility.post(notification: .pageScrolled, argument: "候选可视区域已滚动")
        if let first = (accessibilityElements as? [UIAccessibilityElement])?.first {
            UIAccessibility.post(notification: .layoutChanged, argument: first)
        }
        return true
    }

    private func inputModeForwarder(_ event: UIEvent?) -> (() -> Void)? {
        guard let event else { return nil }
        return { [unowned self] in router.showInputModeList(from: self, with: event) }
    }
}

/// A single transparent canvas above the material, never one subview per key.
@MainActor
private final class KeyboardDrawingSurface: UIView {
    var render: () -> Void = {}
    override func draw(_ rect: CGRect) { render() }
}
