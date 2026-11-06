import LingxiIOSLayout
import LingxiIOSShared
import Testing
import UIKit

func keyboardTraits(width: Double = 440, height: Double = 348,
                    idiom: KeyboardTraits.Idiom = .phone, context: KeyboardTraits.InputContext = .text) -> KeyboardTraits {
    .init(idiom: idiom, hostViewport: .init(width: width, height: 1400), canvasWidth: width,
          availableHeight: height, safeArea: .init(bottom: idiom == .phone ? 34 : 20),
          appearance: .light, contrast: .normal, contentSize: .large, inputContext: context, returnAction: .return)
}

@MainActor
struct KeyboardAccessibilityTests {
    @Test func elementFramesLabelsOrderAndActivationComeFromSharedGeometry() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var advances = 0
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { advances += 1 }, showList: { _, _ in }), hide: {})
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0),
            inputState: .init(language: .latin))
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 440, height: 348))
        let elements = KeyboardAccessibility.makeElements(from: layout, in: canvas, router: router, tokens: [])
        let keys = layout.rows.flatMap { $0 } + layout.bottomActions
        #expect(elements.count == keys.count)
        for (element, key) in zip(elements, keys) {
            #expect(element.accessibilityLabel == key.accessibilityLabel)
            #expect(element.accessibilityFrameInContainerSpace == CGRect(x: key.accessibilityFrame.x,
                y: key.accessibilityFrame.y, width: key.accessibilityFrame.width, height: key.accessibilityFrame.height))
            #expect(element.accessibilityIdentifier == key.accessibilityIdentifier)
            #expect(element.accessibilityTraits.contains(.button))
        }
        #expect(elements[0].accessibilityActivate())
        #expect(host.textView.text == "q")
        let globe = try #require(elements.first { $0.accessibilityIdentifier == "system-globe" })
        #expect(globe.accessibilityActivate())
        #expect(advances == 1)
        try session.deactivate()
    }

    @Test func oldVoiceOverCandidateCannotActOnANewerFrameAndDisabledKeysCannotWrite() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, pending: "ni", indices: [0])]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!)
        let canvas = UIView()
        let old = KeyboardAccessibility.makeElements(from: layout, in: canvas, router: router, tokens: session.candidateTokens)[0]
        #expect(old.accessibilityLabel == "你")
        try session.handle(.char(105, nowMs: 2))
        #expect(!old.accessibilityActivate())
        #expect(router.lastError == .staleCandidate)
        let disabled = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, textEnabled: false)
        let elements = KeyboardAccessibility.makeElements(from: disabled, in: canvas, router: router, tokens: [])
        let q = try #require(elements.first { $0.accessibilityLabel == "q" })
        #expect(q.accessibilityTraits.contains(.notEnabled))
        let writes = host.writes.count
        #expect(!q.accessibilityActivate())
        #expect(host.writes.count == writes)
        try session.deactivate()
    }

    @Test func canvasTouchUsesSameBindingsAndPoolsBubblesAcrossSlidesAndCancellation() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        root.frame = CGRect(x: 0, y: 0, width: 440, height: 348)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0), inputState: .init(language: .latin))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let q = layout.rows[0][0].hitFrame, w = layout.rows[0][1].hitFrame
        root.beginTouch(id: 1, at: CGPoint(x: q.x + 10, y: q.y + 10))
        for _ in 0..<30 { root.moveTouch(id: 1, to: CGPoint(x: w.x + 10, y: w.y + 10)) }
        root.endTouch(id: 1, at: CGPoint(x: w.x + 10, y: w.y + 10))
        #expect(host.textView.text == "w")
        root.beginTouch(id: 2, at: CGPoint(x: q.x + 10, y: q.y + 10))
        root.cancelTouches()
        root.endTouch(id: 2, at: .zero)
        #expect(host.textView.text == "w")
        #expect(root.layer.sublayers?.filter { $0 is CAShapeLayer }.count == 2)
        #expect(!root.subviews.contains { $0 is UIControl })
        let image = UIGraphicsImageRenderer(size: root.bounds.size).image { root.layer.render(in: $0.cgContext) }
        #expect(image.size.width == 440)
        try session.deactivate()
    }

    @Test func materialBackgroundCannotCoverTheSingleDrawingSurfaceAndGlobeChoosesOnePath() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var lists = 0, advances = 0
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { advances += 1 }, showList: { _, _ in lists += 1 }), hide: {})
        let root = KeyboardRootView(router: router)
        root.frame = CGRect(x: 0, y: 0, width: 440, height: 348)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0), inputState: .init(language: .latin))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        root.layoutIfNeeded()
        let material = try #require(root.subviews.first as? UIVisualEffectView)
        #expect(root.subviews.count == 2)
        #expect(root.subviews.last !== material)
        #expect(root.subviews.last?.isUserInteractionEnabled == false)
        let globe = layout.bottomActions[0].hitFrame
        let point = CGPoint(x: globe.x + 5, y: globe.y + 5)
        root.beginTouch(id: 1, at: point, event: UIEvent())
        root.endTouch(id: 1, at: point)
        #expect(lists == 1 && advances == 0)
        root.beginTouch(id: 2, at: point)
        root.endTouch(id: 2, at: point)
        #expect(lists == 1 && advances == 1)
        root.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        NotificationCenter.default.post(name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        root.touchesBegan([], with: nil); root.touchesMoved([], with: nil)
        root.touchesEnded([], with: nil); root.touchesCancelled([], with: nil)
        #expect(host.writes.isEmpty)
        try session.deactivate()
    }

    @Test func sharedLeftAndRightShiftStayHeldUntilLastContactEnds() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 1032, height: 403, idiom: .pad), frame: testFrame(0))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let shifts = layout.rows.flatMap { $0 }.filter { $0.action == .shift }
        let left = CGPoint(x: shifts[0].hitFrame.x + 5, y: shifts[0].hitFrame.y + 5)
        let right = CGPoint(x: shifts[1].hitFrame.x + 5, y: shifts[1].hitFrame.y + 5)
        root.beginTouch(id: 1, at: left)
        root.beginTouch(id: 2, at: right)
        root.endTouch(id: 1, at: left)
        #expect(router.inputState.shiftHeld)
        root.cancelTouches()
        #expect(!router.inputState.shiftHeld && router.inputState.letterCase == .lower)
        #expect(host.writes.isEmpty)
        try session.deactivate()
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func materialAndBoundedTypeDrawingNeverChangesTheL1Frame(_ style: UIUserInterfaceStyle) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: Array(0..<20))]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        root.frame = CGRect(x: 0, y: 0, width: 440, height: 348)
        root.overrideUserInterfaceStyle = style
        root.traitOverrides.accessibilityContrast = .high
        root.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        router.activate(.toggle)
        let frame = session.frame!
        let widths = CandidateStripView.measuredWidths(frame: frame, traits: root.traitCollection)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: frame, candidateTextWidths: widths, candidatesExpanded: true)
        root.render(layout: layout, frame: frame, tokens: session.candidateTokens)
        root.layoutIfNeeded()
        _ = UIGraphicsImageRenderer(size: root.bounds.size).image { root.layer.render(in: $0.cgContext) }
        #expect(KeyboardKeyView.font(for: root.traitCollection, candidates: true).pointSize <= 32)
        #expect(session.frame == frame && engine.events.count == 2)
        let cell = layout.candidateStrip.cells[0].hitFrame
        root.beginTouch(id: 1, at: CGPoint(x: cell.x + 5, y: cell.y + 10))
        root.moveTouch(id: 1, to: CGPoint(x: cell.x + 5, y: cell.y - 40))
        root.endTouch(id: 1, at: CGPoint(x: cell.x + 5, y: cell.y - 40))
        #expect(engine.events.count == 2) // Candidate drag only scrolls the pure viewport.
        try session.deactivate()
    }

    @Test func pressedDigitKeepsItsOriginalTokenWhenANewerFrameRendersBeforeRelease() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, pending: "ni", indices: [0]), testFrame(3, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let traits = keyboardTraits(width: 1032, height: 403, idiom: .pad)
        let old = KeyboardLayout.make(traits: traits, frame: session.frame!)
        root.render(layout: old, frame: session.frame!, tokens: session.candidateTokens)
        let digit = old.rows[0][1].hitFrame
        let point = CGPoint(x: digit.x + 5, y: digit.y + 5)
        root.beginTouch(id: 1, at: point)
        try session.handle(.char(105, nowMs: 2))
        root.render(layout: KeyboardLayout.make(traits: traits, frame: session.frame!), frame: session.frame!, tokens: session.candidateTokens)
        let calls = engine.events.count
        root.endTouch(id: 1, at: point)
        #expect(router.lastError == .staleCandidate)
        #expect(engine.events.count == calls && session.hasComposition)
        try session.deactivate()
    }

    @Test func expandedAccessibilityExcludesCoveredKeysAndExposesOnePageAction() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: Array(0..<20)), testFrame(2, pending: "ni", indices: [1, 2], windowStart: 1)]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, candidatesExpanded: true)
        let elements = KeyboardAccessibility.makeElements(from: layout, in: UIView(), router: router, tokens: session.candidateTokens)
        #expect(!elements.contains { $0.accessibilityLabel == "q" })
        #expect(elements.filter { $0.accessibilityLabel == "你" }.count < 20)
        let next = try #require(elements.first { $0.accessibilityLabel == "下一页" })
        #expect(next.accessibilityActivate())
        #expect(engine.events.last == .movePage(delta: 1, nowMs: 0))
        try session.deactivate()
    }
}
