import LingxiIOSLayout
import LingxiIOSShared
import UIKit

@MainActor
final class KeyboardRootView: UIView, UIGestureRecognizerDelegate {
    private lazy var schemePress = UILongPressGestureRecognizer(target: self, action: #selector(languageLongPress(_:)))

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === schemePress else { return true }
        return canShowSchemeChoices(at: gestureRecognizer.location(in: self))
    }

    func canShowSchemeChoices(at point: CGPoint) -> Bool {
        router.acceptsText && languageKey(at: point) != nil
    }

    private func languageKey(at point: CGPoint) -> KeyboardKeyLayout? {
        guard let layout = keyboardLayout else { return nil }
        return layout.keys.first { $0.action == .switchToLatin && $0.isEnabled && $0.hitFrame.cgRect.contains(point) }
    }

    @discardableResult
    func showSchemeChoices(at point: CGPoint) -> Bool {
        guard let key = languageKey(at: point), router.acceptsText else { return false }
        let ids = Set(contacts.filter { $0.value.key?.action == key.action }.keys)
        cancelTouches(ids: ids)
        router.showSchemeChoices(in: key.visualFrame.cgRect)
        return true
    }

    @objc private func languageLongPress(_ press: UILongPressGestureRecognizer) {
        if press.state == .began { showSchemeChoices(at: press.location(in: self)) }
    }
    private enum Target { case shift, inputModeList, emojiGrid, key(KeyboardActivation), candidate(KeyboardActivation, KeyboardRect) }
    private struct Contact {
        let start: CGPoint
        var last: CGPoint
        var target: Target?
        var key: KeyboardKeyLayout?
        let bubble: Int
        var epoch: UInt64 = 0
        var inputState = KeyboardInputState()
        var deleteHold = false
        var numberHold = false
        var slid = false
        var scrolling = false
        var candidateEscaped = false
    }
    let router: KeyboardInteractionRouter
    private(set) var keyboardLayout: KeyboardLayout?
    var schemeMenu: KeyboardSchemeMenu? {
        didSet { updateAccessibilityElements() }
    }
    private var renderedFrame: IOSFrame?
    private var tokens: [KeyboardCandidateToken] = []
    private var contacts: [Int: Contact] = [:]
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let surface = KeyboardDrawingSurface()
    private let emojiSearchInput = UITextField()
    private var emojiSearchFrame = CGRect.zero
    private let bubbles: [CAShapeLayer] = (0..<2).map { _ in
        let layer = CAShapeLayer()
        let text = CATextLayer()
        text.alignmentMode = .center
        layer.addSublayer(text)
        layer.isHidden = true
        return layer
    }
    var onTraitsChange: () -> Void = {}
    var lookupMessage: String? {
        didSet {
            guard oldValue != lookupMessage else { return }
            lookupLabel.layer.removeAllAnimations()
            lookupLabel.text = lookupMessage
            lookupLabel.isHidden = lookupMessage == nil
            setNeedsDisplay()
            guard let lookupMessage else { return }
            UIAccessibility.post(notification: .announcement, argument: lookupMessage)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.beginTime = CACurrentMediaTime() + 1.6
            fade.duration = 0.2
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.lookupMessage == lookupMessage,
                          self.lookupLabel.layer.animation(forKey: "lookup") == nil else { return }
                    self.lookupLabel.isHidden = true
                    self.setNeedsDisplay()
                }
            }
            lookupLabel.layer.add(fade, forKey: "lookup")
            CATransaction.commit()
        }
    }
    private lazy var lookupLabel: UILabel = {
        let label = UILabel()
        label.isHidden = true
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 14)
        label.adjustsFontSizeToFitWidth = true
        label.isAccessibilityElement = false
        addSubview(label)
        return label
    }()
    var statusMessage: String?
    var statusSummary: String?
    var visibleStatusText: String? { (statusSummary ?? statusMessage ?? router.diagnostic).map(CandidateStripView.statusText) }

    typealias RepeatScheduler = @MainActor (_ delayMs: UInt64, _ action: @escaping @MainActor () -> Void) -> () -> Void
    private let scheduleDeleteRepeat: RepeatScheduler
    private var spaceContact: Int?
    private var cancelSpace: (() -> Void)?
    private var trackpadX: CGFloat?
    private var repeatContact: Int?
    private var cancelRepeat: (() -> Void)?

    private static func scheduleRepeat(_ delayMs: UInt64, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
            if !Task.isCancelled { action() }
        }
        return { task.cancel() }
    }

    init(router: KeyboardInteractionRouter, scheduleDeleteRepeat: @escaping RepeatScheduler = KeyboardRootView.scheduleRepeat) {
        self.router = router
        self.scheduleDeleteRepeat = scheduleDeleteRepeat
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        schemePress.delegate = self
        // Cancel only the language contact ourselves, not unrelated letters or Globe.
        schemePress.cancelsTouchesInView = false
        addGestureRecognizer(schemePress)
        isAccessibilityElement = false
        isOpaque = false
        material.isUserInteractionEnabled = false
        addSubview(material)
        surface.backgroundColor = .clear
        surface.isUserInteractionEnabled = false
        surface.isAccessibilityElement = false
        surface.render = { [weak self] in self?.drawCanvas() }
        addSubview(surface)
        emojiSearchInput.font = .systemFont(ofSize: 17)
        emojiSearchInput.textColor = .label
        emojiSearchInput.tintColor = .systemBlue
        emojiSearchInput.placeholder = "Search Emoji"
        emojiSearchInput.clearButtonMode = .whileEditing
        emojiSearchInput.backgroundColor = .systemBackground
        emojiSearchInput.layer.cornerRadius = 19
        emojiSearchInput.clipsToBounds = true
        let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        searchIcon.tintColor = .secondaryLabel
        searchIcon.contentMode = .center
        searchIcon.frame = CGRect(x: 0, y: 0, width: 30, height: 28)
        emojiSearchInput.leftView = searchIcon
        emojiSearchInput.leftViewMode = .always
        emojiSearchInput.addTarget(self, action: #selector(emojiSearchChanged(_:)), for: .editingChanged)
        emojiSearchInput.accessibilityLabel = "Search Emoji"
        emojiSearchInput.isHidden = true
        addSubview(emojiSearchInput)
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

    override func layoutSubviews() {
        super.layoutSubviews()
        material.frame = bounds
        surface.frame = bounds
        guard let layout = keyboardLayout,
              router.inputState.layer == .emoji || router.inputState.layer == .emoticons else {
            emojiSearchFrame = .zero
            emojiSearchInput.isHidden = true
            return
        }
        emojiSearchFrame = emojiSearchRect(in: layout)
        emojiSearchInput.frame = emojiSearchFrame
        emojiSearchInput.isHidden = !router.inputState.panelSearchPresented
    }

    override func setNeedsDisplay() { super.setNeedsDisplay(); surface.setNeedsDisplay() }

    private func updateMaterial() {
        // Keep keyboard fully transparent; system backdrop shows through.
        material.isHidden = true
        backgroundColor = .clear
        surface.backgroundColor = .clear
        setNeedsDisplay()
    }

    @objc private func transparencyChanged() { updateMaterial() }

    private var candidateRevision: UInt64 = 0

    func render(layout: KeyboardLayout, frame: IOSFrame, tokens: [KeyboardCandidateToken]) {
        let stale = Set(contacts.filter {
            if case .inputModeList = $0.value.target { return false }
            if candidateRevision != router.candidateRevision {
                switch $0.value.target {
                case .candidate, .key(.candidate), .key(.aiCandidate), .key(.toggle), .key(.key(.page)): return true
                default: break
                }
            }
            return !router.acceptsText || $0.value.epoch != router.engineEpoch
                || $0.value.inputState.language != router.inputState.language || $0.value.inputState.layer != router.inputState.layer
        }.keys)
        candidateRevision = router.candidateRevision
        cancelTouches(ids: stale)
        keyboardLayout = layout
        renderedFrame = frame
        self.tokens = tokens
        router.acceptScrollOffset(layout.candidateStrip.scrollOffset)
        updateAccessibilityElements()
        accessibilityHint = statusMessage
        setNeedsLayout()
        setNeedsDisplay()
    }

    private func updateAccessibilityElements() {
        if let schemeMenu {
            accessibilityElements = [schemeMenu]
            return
        }
        guard let layout = keyboardLayout, let frame = renderedFrame else { return }
        accessibilityElements = KeyboardAccessibility.makeElements(from: layout, in: self, router: router, tokens: tokens,
            statusMessage: statusMessage,
            panelEchoText: layout.candidateStrip.panelEchoFrame == nil ? "" : frame.panelEchoText,
            notice: CandidateStripView.notice(for: frame, in: layout.candidateStrip))
    }

    private func drawCanvas() {
        guard let layout = keyboardLayout else { return }
        // Draw keys and candidates directly without filling background.
        // System backdrop is visible through transparent keyboard.
        if layout.mode == .iPhoneNineKeyPortrait {
            UIColor.separator.setFill()
            UIBezierPath(rect: CGRect(x: layout.usableBounds.x, y: layout.candidateStripFrame.y,
                width: layout.usableBounds.width, height: 1 / max(1, contentScaleFactor))).fill()
        }
        let emojiPanel = router.inputState.layer == .emoji || router.inputState.layer == .emoticons
        if emojiPanel {
            if !emojiSearchInput.isHidden {
                drawEmojiHeader(in: layout.candidateStrip.frame.cgRect)
            } else {
                drawEmojiTitle(in: layout)
            }
        }
        for key in layout.keys {
            let pressed = contacts.values.contains { $0.key?.accessibilityIdentifier == key.accessibilityIdentifier }
            if emojiPanel {
                switch key.action {
                case .literal(let value, _): drawEmojiItem(value, in: key.visualFrame.cgRect, pressed: pressed)
                case .emoji, .emojiCategory, .alphabet, .emoticons, .panelSearch, .delete: drawEmojiFooterKey(key, pressed: pressed)
                default: KeyboardKeyView.draw(key, pressed: pressed, traits: traitCollection)
                }
            } else {
                let showsLookup = key.action == .space && lookupMessage != nil && !lookupLabel.isHidden
                if showsLookup { lookupLabel.frame = key.visualFrame.cgRect.insetBy(dx: 2, dy: 0) }
                KeyboardKeyView.draw(key, pressed: pressed, traits: traitCollection, hideLabel: trackpadX != nil || showsLookup)
            }
        }
        let panelEchoText = layout.candidateStrip.panelEchoFrame == nil ? "" : renderedFrame?.panelEchoText ?? ""
        if emojiPanel {
            return
        }
        CandidateStripView.draw(layout.candidateStrip, traits: traitCollection,
            statusMessage: visibleStatusText, panelEchoText: panelEchoText,
            notice: CandidateStripView.notice(for: renderedFrame, in: layout.candidateStrip))
        if layout.candidateStrip.cells.isEmpty && layout.candidateStrip.diagnosticFrame == nil && layout.candidateStrip.panelEchoFrame == nil {
            let message = visibleStatusText ?? ""
            KeyboardKeyView.drawText(message, in: CGRect(x: 16, y: 0, width: max(0, bounds.width - 32), height: 44),
                font: .preferredFont(forTextStyle: .footnote), color: .secondaryLabel)
        }
    }

    private func emojiSearchRect(in layout: KeyboardLayout) -> CGRect {
        let search = layout.candidateStrip.frame.cgRect.insetBy(dx: 8, dy: 2)
        return CGRect(x: search.minX, y: search.minY + 7, width: search.width, height: search.height + 2)
    }

    @objc private func emojiSearchChanged(_ field: UITextField) {
        router.setEmojiSearchText(field.text ?? "")
    }

    private func drawEmojiHeader(in frame: CGRect) {
        let search = frame.insetBy(dx: 8, dy: 2)
        let searchFrame = CGRect(x: search.minX, y: search.minY + 7, width: search.width, height: search.height + 2)
        UIColor.systemBackground.setFill()
        UIBezierPath(roundedRect: searchFrame, cornerRadius: min(10, searchFrame.height / 2)).fill()
        KeyboardKeyView.drawSymbol("magnifyingglass", in: CGRect(x: searchFrame.minX + 8, y: searchFrame.minY,
            width: 30, height: searchFrame.height), pointSize: 20, color: .secondaryLabel)
        KeyboardKeyView.drawText("Search Emoji", in: CGRect(x: searchFrame.minX + 38, y: searchFrame.minY,
            width: searchFrame.width - 46, height: searchFrame.height), font: .systemFont(ofSize: 17), color: .secondaryLabel)
    }

    private func drawEmojiTitle(in layout: KeyboardLayout) {
        let emojiKeys = layout.keys.filter { if case .literal = $0.action { true } else { false } }
        guard let first = emojiKeys.min(by: { $0.visualFrame.y < $1.visualFrame.y }) else { return }
        let frame = CGRect(x: layout.usableBounds.x + 12, y: first.visualFrame.y - 18,
                           width: layout.usableBounds.width - 24, height: 18)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: UIColor.secondaryLabel,
            .paragraphStyle: paragraph
        ]
        if router.inputState.emojiCategory == .frequentlyUsed && router.inputState.layer == .emoji {
            ("FREQUENTLY USED" as NSString).draw(in: frame, withAttributes: attributes)
            let second = CGRect(x: layout.usableBounds.x + layout.usableBounds.width * 0.55,
                                y: frame.minY, width: layout.usableBounds.width * 0.45 - 12, height: frame.height)
            ("SMILEYS & PEOPLE" as NSString).draw(in: second, withAttributes: attributes)
            return
        }
        (router.inputState.emojiCategory.title.uppercased() as NSString).draw(in: frame, withAttributes: attributes)
    }

    private func drawEmojiFooterKey(_ key: KeyboardKeyLayout, pressed: Bool) {
        let frame = key.visualFrame.cgRect
        if pressed {
            UIColor.tertiarySystemFill.setFill()
            UIBezierPath(roundedRect: frame.insetBy(dx: 2, dy: 3), cornerRadius: 8).fill()
        }
        switch key.action {
        case .emojiCategory(let rawValue):
            guard let category = KeyboardPanelCatalog.EmojiCategory(rawValue: Int(rawValue)) else { return }
            let selected = category == router.inputState.emojiCategory
            if selected {
                UIColor.tertiarySystemFill.setFill()
                let diameter = min(frame.width, frame.height) - 4
                UIBezierPath(ovalIn: CGRect(x: frame.midX - diameter / 2, y: frame.midY - diameter / 2,
                                            width: diameter, height: diameter)).fill()
            }
            if category == .symbols {
                drawSymbolsCategoryGlyph(in: frame, color: selected ? .label : .secondaryLabel)
            } else {
                KeyboardKeyView.drawSymbol(category.symbolName, in: frame, pointSize: 19,
                                           color: selected ? .label : .secondaryLabel)
            }
        case .alphabet:
            KeyboardKeyView.drawText(key.label, in: frame, font: .systemFont(ofSize: 15), color: .label)
        case .emoticons:
            KeyboardKeyView.drawText("^_^", in: frame, font: .systemFont(ofSize: 14), color: .label)
        case .panelSearch:
            KeyboardKeyView.drawSymbol("magnifyingglass", in: frame, pointSize: 20, color: .label)
        case .emoji:
            KeyboardKeyView.drawSymbol("face.smiling", in: frame, pointSize: 19, color: .label)
        case .delete:
            KeyboardKeyView.drawSymbol("delete.left", in: frame, pointSize: 22, color: .label)
        case .hideKeyboard:
            KeyboardKeyView.drawSymbol("keyboard.chevron.compact.down", in: frame, pointSize: 20, color: .label)
        default:
            break
        }
    }

    private func drawSymbolsCategoryGlyph(in frame: CGRect, color: UIColor) {
        let glyphFrame = CGRect(x: frame.midX - min(10, frame.width / 2 - 2),
                                y: frame.midY - min(11, frame.height / 2 - 2),
                                width: min(20, frame.width - 4), height: min(22, frame.height - 4))
        let font = UIFont.systemFont(ofSize: 9, weight: .semibold)
        let cellWidth = glyphFrame.width / 2
        let cellHeight = glyphFrame.height / 2
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        for (index, glyph) in ["T", "$", "&", "%"].enumerated() {
            let cell = CGRect(x: glyphFrame.minX + CGFloat(index % 2) * cellWidth,
                              y: glyphFrame.minY + CGFloat(index / 2) * cellHeight,
                              width: cellWidth, height: cellHeight)
            let size = (glyph as NSString).size(withAttributes: attributes)
            (glyph as NSString).draw(at: CGPoint(x: cell.midX - size.width / 2,
                                                   y: cell.midY - size.height / 2),
                                     withAttributes: attributes)
        }
    }

    private func drawEmojiItem(_ value: String, in frame: CGRect, pressed: Bool) {
        if pressed {
            UIColor.tertiarySystemFill.setFill()
            UIBezierPath(roundedRect: frame.insetBy(dx: 3, dy: 3), cornerRadius: 10).fill()
        }
        let fontSize = router.inputState.layer == .emoticons
            ? min(17, max(9, 100 / CGFloat(max(1, value.count))))
            : CGFloat(34)
        let emojiFrame = router.inputState.layer == .emoji ? frame.insetBy(dx: 2, dy: -1).offsetBy(dx: 0, dy: -1) : frame.insetBy(dx: 2, dy: 0)
        KeyboardKeyView.drawText(value, in: emojiFrame,
            font: .systemFont(ofSize: fontSize), color: .label)
    }

    /// Shared value-touch path used by UIKit callbacks; no synthesized UIKit events or controls.
    func beginTouch(id: Int, at point: CGPoint, forwardInputModeList: (() -> Void)? = nil) {
        guard contacts.count < bubbles.count, trackpadX == nil else { return }
        if spaceContact != nil { stopSpaceHold() }
        let found = target(at: point)
        let used = Set(contacts.values.map(\.bubble))
        guard let index = bubbles.indices.first(where: { !used.contains($0) }) else { return }
        if found.0 != nil && found.1?.action != .shift { router.beginChordContact() }
        if case .key(.key(.globe)) = found.0, let forwardInputModeList {
            contacts[id] = Contact(start: point, last: point, target: .inputModeList, key: found.1, bubble: index)
            forwardInputModeList()
            return // Retain the full list gesture. Release must never also call advance.
        }
        contacts[id] = Contact(start: point, last: point, target: found.0, key: found.1, bubble: index,
            epoch: router.engineEpoch, inputState: router.inputState, deleteHold: found.1?.action == .delete)
        if found.1?.action == .space, contacts.count == 1 {
            spaceContact = id
            cancelSpace = scheduleDeleteRepeat(400) { [weak self] in
                guard let self, self.spaceContact == id, let held = self.contacts[id],
                      held.epoch == self.router.engineEpoch, self.router.acceptsText else { return }
                self.trackpadX = held.last.x
                self.router.dismissLookupMessage()
                self.lookupMessage = nil
                self.bubbles[held.bubble].isHidden = true
                UISelectionFeedbackGenerator().selectionChanged()
                self.setNeedsDisplay()
            }
        }
        if found.1?.action == .numbers, router.inputState.layer == .alphabet, let held = contacts[id] {
            // Changing layers publishes synchronously. Preserve only the initiating contact.
            contacts[id]?.inputState = held.inputState.replacing(layer: .numbers)
            if router.activateContact(.key(.numbers), epoch: held.epoch, state: held.inputState) {
                contacts[id]?.numberHold = true
            } else { cancelTouches(ids: [id]) }
            return
        }
        if found.1?.action == .delete {
            if repeatContact == nil, let contact = contacts[id] {
                repeatContact = id
                if router.activateContact(.key(.delete), epoch: contact.epoch, state: contact.inputState) {
                    armDeleteRepeat(id: id, delayMs: 500)
                } else { stopDeleteRepeat() }
            }
            setNeedsDisplay()
            return
        }
        if case .shift = found.0, !router.inputState.shiftHeld { router.beginShift() }
        showBubble(index, key: found.1)
        setNeedsDisplay()
    }

    private func stopSpaceHold() {
        cancelSpace?(); cancelSpace = nil
        spaceContact = nil; trackpadX = nil
    }

    private func armDeleteRepeat(id: Int, delayMs: UInt64, count: Int = 0) {
        cancelRepeat = scheduleDeleteRepeat(delayMs) { [weak self] in
            guard let self, self.repeatContact == id, let contact = self.contacts[id] else { return }
            guard self.router.activateContact(.key(.delete), epoch: contact.epoch, state: contact.inputState),
                  self.repeatContact == id else { self.stopDeleteRepeat(); return }
            self.armDeleteRepeat(id: id, delayMs: count < 6 ? 50 : (count < 18 ? 35 : 25), count: count + 1)
        }
    }

    private func stopDeleteRepeat() {
        cancelRepeat?(); cancelRepeat = nil; repeatContact = nil
    }

    func moveTouch(id: Int, to point: CGPoint, forwardInputModeList: (() -> Void)? = nil) {
        guard var contact = contacts[id] else { return }
        if case .inputModeList = contact.target {
            forwardInputModeList?()
            return
        }
        if spaceContact == id {
            if let anchor = trackpadX {
                let delta = Int((point.x - anchor) / 12)
                if delta != 0 {
                    trackpadX = anchor + CGFloat(delta) * 12
                    if !router.moveCaret(by: delta, epoch: contact.epoch) { cancelTouches(ids: [id]) }
                }
                return
            }
            if contact.key?.hitFrame.cgRect.contains(point) != true { stopSpaceHold() }
        }
        if contact.numberHold || isShiftContact(contact) {
            if !contact.slid && contact.key?.hitFrame.cgRect.contains(point) != true { contact.slid = true }
            if contact.slid {
                let key = target(at: point).1
                contact.key = key.flatMap { candidate in
                    switch candidate.action {
                    case .literal(let text, _), .input(let text):
                        return contact.numberHold || (text.count == 1 && text.first?.isLetter == true) ? candidate : nil
                    default: return nil
                    }
                }
                showBubble(contact.bubble, key: contact.key)
            }
            contact.last = point; contacts[id] = contact; setNeedsDisplay(); return
        }
        if contact.deleteHold {
            if contact.key?.hitFrame.cgRect.contains(point) != true {
                if repeatContact == id { stopDeleteRepeat() }
                contact.key = nil; contact.target = nil // Leaving cannot restart on re-entry.
            }
            contact.last = point; contacts[id] = contact; setNeedsDisplay(); return
        }
        if case .emojiGrid = contact.target {
            let dx = point.x - contact.start.x
            let dy = point.y - contact.start.y
            if abs(dx) > 8 && abs(dx) > abs(dy), !contact.scrolling {
                contact.scrolling = true
                let categories = KeyboardPanelCatalog.EmojiCategory.allCases
                if let current = categories.firstIndex(of: router.inputState.emojiCategory) {
                    let next = min(max(0, current + (dx < 0 ? 1 : -1)), categories.count - 1)
                    _ = router.activate(.key(.emojiCategory(Int16(categories[next].rawValue))))
                }
            } else if abs(dy) > 8 && abs(dy) > abs(dx), !contact.scrolling {
                contact.scrolling = true
                if let layout = keyboardLayout,
                   layout.mode == .iPadCompactPortrait || layout.mode == .iPadFullPortrait {
                    let categories = KeyboardPanelCatalog.EmojiCategory.allCases
                    if let current = categories.firstIndex(of: router.inputState.emojiCategory) {
                        let next = min(max(0, current + (dy < 0 ? 1 : -1)), categories.count - 1)
                        _ = router.activate(.key(.emojiCategory(Int16(categories[next].rawValue))))
                    }
                } else {
                    router.activate(.key(.panelPage(dy < 0 ? 1 : -1)))
                }
            }
            contact.last = point
            contacts[id] = contact
            setNeedsDisplay()
            return
        }
        if case .key(.key(.pinyinChoice)) = contact.target, let layout = keyboardLayout {
            let distance = point.x - contact.start.x
            let insideHeader = point.y >= layout.usableBounds.y && point.y < layout.candidateStripFrame.y
                && point.x >= layout.usableBounds.x && point.x < layout.usableBounds.maxX
            if abs(point.y - contact.start.y) > 8 && !insideHeader {
                contact.candidateEscaped = true
            }
            if !contact.candidateEscaped && (abs(distance) > 8 || contact.scrolling) {
                contact.scrolling = true
                let delta = contact.last.x - point.x
                contact.last = point
                contacts[id] = contact
                router.scrollPinyin(by: delta, width: layout.usableBounds.width)
                return
            }
        } else if case .candidate = contact.target {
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
        } else {
            let found = target(at: point)
            // A stationary release must retain the original digit-slot token across renders.
            if found.1?.accessibilityIdentifier != contact.key?.accessibilityIdentifier {
                if case .candidate = found.0 { contact.target = nil; contact.key = nil }
                else { contact.target = found.0; contact.key = found.1 }
            }
            showBubble(contact.bubble, key: contact.key)
        }
        contact.last = point
        contacts[id] = contact
        setNeedsDisplay()
    }

    private func isShiftContact(_ contact: Contact) -> Bool {
        if case .shift = contact.target { return true }
        return false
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
        if spaceContact == id {
            let dragging = trackpadX != nil
            stopSpaceHold()
            if dragging { setNeedsDisplay(); return }
        }
        if contact.numberHold || (isShiftContact(contact) && contact.slid) {
            if contact.slid, let action = contact.key?.action {
                _ = router.activateContact(.key(action), epoch: contact.epoch, state: contact.inputState)
            }
            if contact.numberHold {
                if contact.slid && router.inputState.layer == .numbers { router.activate(.key(.alphabet)) }
            } else if !contacts.values.contains(where: isShiftContact) { router.endShift(cancelled: true) }
            setNeedsDisplay(); return
        }
        if contact.deleteHold {
            if repeatContact == id { stopDeleteRepeat() }
            setNeedsDisplay(); return // Down/repeats already performed the Delete, never release.
        }
        if !contact.scrolling {
            switch contact.target {
            case .shift:
                if !contacts.values.contains(where: isShiftContact) { router.endShift() }
            case .key(let activation):
                if case .key(.pinyinChoice) = activation, contact.candidateEscaped { break }
                _ = router.activateContact(activation, epoch: contact.epoch, state: contact.inputState)
            case .candidate(let activation, let frame):
                guard !contact.candidateEscaped, frame.cgRect.contains(point),
                      let current = keyboardLayout?.candidateStrip.cells.first(where: {
                          KeyboardActivation.bind($0.candidate, tokens: tokens, epoch: router.engineEpoch, revision: candidateRevision) == activation
                      }),
                      current.hitFrame.width > 0, current.hitFrame.height > 0,
                      current.hitFrame.cgRect.contains(point) else { router.rejectStaleCandidate(); break }
                router.activate(activation) // Retain the original token; current geometry only revokes eligibility.
            case .emojiGrid:
                guard !contact.scrolling, let key = contact.key,
                      let binding = KeyboardActivation.bind(key.action, tokens: tokens,
                          items: keyboardLayout?.candidateStrip.cells.map(\.candidate), epoch: router.engineEpoch, revision: candidateRevision) else { break }
                _ = router.activate(binding)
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
        if let spaceContact, ids.contains(spaceContact) { stopSpaceHold() }
        if let repeatContact, ids.contains(repeatContact) { stopDeleteRepeat() }
        let cancelled = ids.compactMap { contacts.removeValue(forKey: $0) }
        if cancelled.contains(where: { if case .inputModeList = $0.target { true } else { false } }) {
            forwardInputModeList?()
        }
        for contact in cancelled { bubbles[contact.bubble].isHidden = true }
        if cancelled.contains(where: { $0.numberHold }), router.inputState.layer == .numbers {
            router.activate(.key(.alphabet))
        }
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
        if router.inputState.layer == .emoji || router.inputState.layer == .emoticons {
            let literals = layout.keys.filter { if case .literal = $0.action { true } else { false } }
            if let first = literals.first {
                let grid = literals.dropFirst().reduce(first.visualFrame.cgRect) { $0.union($1.visualFrame.cgRect) }
                let footerHit = layout.keys.contains { key in
                    if case .literal = key.action { return false }
                    return key.hitFrame.cgRect.contains(point)
                }
                if !footerHit && grid.insetBy(dx: -8, dy: -8).contains(point) {
                    return (.emojiGrid, literals.first { $0.hitFrame.cgRect.contains(point) })
                }
            }
        }
        for control in (layout.candidateStrip.toggle.map { [$0] } ?? []) + layout.candidateStrip.pageControls {
            if control.hitFrame.cgRect.contains(point) && router.acceptsText {
                return (.key(CandidateStripView.activation(control.action)), nil)
            }
        }
        for cell in layout.candidateStrip.cells where cell.hitFrame.cgRect.contains(point) && router.acceptsText {
            if let binding = KeyboardActivation.bind(cell.candidate, tokens: tokens, epoch: router.engineEpoch, revision: candidateRevision) {
                return (.candidate(binding, cell.hitFrame), nil)
            }
        }
        for key in layout.keys where key.hitFrame.cgRect.contains(point) && key.isEnabled {
            if key.action == .shift { return (.shift, key) }
            if let binding = KeyboardActivation.bind(key.action, tokens: tokens,
                items: layout.candidateStrip.cells.map(\.candidate), epoch: router.engineEpoch, revision: candidateRevision) { return (.key(binding), key) }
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

/// Keyboard extensions cannot present UIAlertController. Keep the chooser in the keyboard canvas.
@MainActor
final class KeyboardSchemeMenu: UIView {
    private let onChoose: (IOSInputScheme?) -> Bool
    private var pressedIndex: Int?
    var onLookup: (() -> Bool)?
    var lookupEnabled = false {
        didSet {
            guard oldValue != lookupEnabled else { return }
            (accessibilityElements as? [UIAccessibilityElement])?.first {
                $0.accessibilityIdentifier == "keyboard.scheme.lookup"
            }?.accessibilityTraits = lookupEnabled ? .button : [.button, .notEnabled]
            setNeedsDisplay()
        }
    }
    var labels: [String] { IOSInputScheme.allCases.map(\.displayName) + ["AI 补查", "取消"] }

    @discardableResult
    fileprivate func activate(_ index: Int) -> Bool {
        if index == 9 {
            return onLookup?() ?? false
        }
        return choose(IOSInputScheme.allCases.indices.contains(index) ? IOSInputScheme.allCases[index] : nil)
    }

    init(frame: CGRect, onChoose: @escaping (IOSInputScheme?) -> Bool) {
        self.onChoose = onChoose
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        accessibilityViewIsModal = true
    }

    required init?(coder: NSCoder) { nil }

    @discardableResult
    func choose(_ scheme: IOSInputScheme?) -> Bool { onChoose(scheme) }

    private var optionFrames: [CGRect] {
        let width = max(1, (bounds.width - 48) / 3)
        let height = min(44, max(1, (bounds.height - 56) / 4))
        let top = max(8, (bounds.height - (height * 4 + 40)) / 2) + 32
        return labels.indices.map { index in
            let cellWidth = index >= 9 ? (bounds.width - 40) / 2 : width
            return CGRect(x: 16 + CGFloat(index >= 9 ? index - 9 : index % 3) * (cellWidth + 8),
                   y: top + CGFloat(index / 3) * (height + 4),
                   width: cellWidth, height: height)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        accessibilityElements = optionFrames.enumerated().map { index, frame in
            let element = KeyboardSchemeMenuElement(accessibilityContainer: self)
            element.menu = self
            element.index = index
            let suffix = index == 9 ? "lookup" : index == 10 ? "cancel" : IOSInputScheme.allCases[index].protocolKey
            element.accessibilityLabel = labels[index]
            element.accessibilityIdentifier = "keyboard.scheme.\(suffix)"
            element.accessibilityTraits = index == 9 && !lookupEnabled ? [.button, .notEnabled] : .button
            element.accessibilityFrameInContainerSpace = frame
            return element
        }
        setNeedsDisplay()
    }

    func optionFont(for label: String, width: CGFloat, height: CGFloat) -> UIFont {
        var font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15), compatibleWith: traitCollection)
        // 系统字体缩放后的字宽并非严格等比，按实际绘制尺寸复核。
        while font.pointSize > 1 {
            let size = (label as NSString).size(withAttributes: [.font: font])
            let scale = min(width / size.width, height / max(size.height, font.lineHeight))
            guard scale < 1 else { break }
            font = font.withSize(max(1, floor(font.pointSize * scale)))
        }
        return font
    }

    override func draw(_ rect: CGRect) {
        UIColor.systemBackground.withAlphaComponent(0.98).setFill()
        UIBezierPath(rect: bounds).fill()
        let titleRect = CGRect(x: 16, y: (optionFrames.first?.minY ?? 40) - 30, width: bounds.width - 32, height: 26)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        ("拼音方案" as NSString).draw(in: titleRect, withAttributes: [
            .font: UIFont.boldSystemFont(ofSize: 17), .foregroundColor: UIColor.label, .paragraphStyle: paragraph
        ])
        for (index, frame) in optionFrames.enumerated() {
            UIColor.secondarySystemBackground.setFill()
            UIBezierPath(roundedRect: frame, cornerRadius: 8).fill()
            let font = optionFont(for: labels[index], width: frame.width - 4, height: frame.height)
            (labels[index] as NSString).draw(in: frame.insetBy(dx: 2, dy: max(0, (frame.height - font.lineHeight) / 2)),
                withAttributes: [.font: font, .foregroundColor: index == 9 && !lookupEnabled ? UIColor.tertiaryLabel : UIColor.label, .paragraphStyle: paragraph])
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        pressedIndex = optionFrames.firstIndex { $0.contains(touch.location(in: self)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { pressedIndex = nil }
        guard let index = pressedIndex, let touch = touches.first,
              optionFrames[index].contains(touch.location(in: self)) else { return }
        activate(index)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { pressedIndex = nil }
}

@MainActor
private final class KeyboardSchemeMenuElement: UIAccessibilityElement {
    weak var menu: KeyboardSchemeMenu?
    var index = 0
    override func accessibilityActivate() -> Bool { menu?.activate(index) ?? false }
}
