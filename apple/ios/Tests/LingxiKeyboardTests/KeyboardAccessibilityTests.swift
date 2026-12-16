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
    @Test func trackpadMovesWithoutInsertingAndAcceleratedDeleteStops() throws {
        let host = UIKitProxyHost(), clock = ManualRepeatScheduler()
        host.replaceDocument("abcdefghijklmnopqrstuv")
        let session = try scriptedSession(host, ScriptedEngine())
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router, scheduleDeleteRepeat: clock.schedule)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let space = try #require(layout.keys.first { $0.action == .space }).hitFrame.cgRect
        let start = CGPoint(x: space.midX, y: space.midY)
        #expect(!root.canShowSchemeChoices(at: start))
        root.beginTouch(id: 1, at: start)
        clock.fire()
        root.endTouch(id: 1, at: CGPoint(x: start.x - 24, y: start.y - 60))
        #expect(host.textView.selectedRange.location == 20)
        #expect(host.textView.text == "abcdefghijklmnopqrstuv")
        let delete = try #require(layout.keys.first { $0.action == .delete }).hitFrame.cgRect
        root.beginTouch(id: 2, at: CGPoint(x: delete.midX, y: delete.midY))
        for _ in 0..<12 { clock.fire() }
        #expect((clock.entries.first?.delay ?? 500) < 50)
        root.cancelTouches()
        let writes = host.writes.count
        clock.fire()
        #expect(host.writes.count == writes)
        try session.deactivate()
    }

    @Test func shortcutsRespectEditorTypeTimingAndPreferences() throws {
        let host = UIKitProxyHost()
        let session = try scriptedSession(host, ScriptedEngine())
        var time: UInt64 = 1
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {}, nowMs: { time })
        router.activate(.key(.switchToLatin))
        #expect(router.typingState.letterCase == .upper)
        router.activate(.key(.shift))
        #expect(router.typingState.letterCase == .lower)
        router.activate(.key(.literal("hi", raw: true)))
        router.activate(.key(.space)); time += 301; router.activate(.key(.space))
        #expect(host.textView.text == "hi  ")
        for type in [UIKeyboardType.emailAddress, .URL, .default] {
            host.keyboardType = type
            session.autoCapitalization = type != .default
            session.doubleSpacePeriod = type != .default
            host.replaceDocument("")
            #expect(router.typingState.letterCase == .lower)
            router.activate(.key(.literal("name", raw: true)))
            router.activate(.key(.space)); router.activate(.key(.space))
            #expect(host.textView.text == "name  ")
        }
        session.doubleSpacePeriod = true
        for address in ["name@example.com", "https://example.org/path", "example.com"] {
            host.replaceDocument(address)
            router.activate(.key(.space)); router.activate(.key(.space))
            #expect(host.textView.text == address + "  ")
        }
        host.replaceDocument("one")
        router.activate(.key(.space))
        host.replaceDocument("two ")
        router.activate(.key(.space))
        #expect(host.textView.text == "two  ")
        try session.deactivate()
    }

    @Test func doubleSpacePeriodIsLanguageAwareAndDoesNotReplacePunctuation() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("你好")
        let session = try scriptedSession(host, ScriptedEngine())
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.activate(.key(.space)); router.activate(.key(.space))
        #expect(host.textView.text == "你好。")
        router.activate(.key(.space)); router.activate(.key(.space))
        #expect(host.textView.text == "你好。  ")
        router.activate(.key(.switchToLatin))
        router.activate(.key(.literal("Hello", raw: true)))
        router.activate(.key(.space)); router.activate(.key(.space))
        #expect(host.textView.text.hasSuffix("Hello. "))
        try session.deactivate()
    }

    @Test func deleteDownRepeatAndAllTerminalPathsUseOneInjectedLoop() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine(), clock = ManualRepeatScheduler()
        host.replaceDocument("abcdef")
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router, scheduleDeleteRepeat: clock.schedule)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let key = try #require(layout.rows.flatMap { $0 }.first { $0.action == .delete })
        let point = CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)
        root.beginTouch(id: 1, at: point)
        #expect(host.textView.text == "abcde" && clock.entries.map(\.delay) == [500])
        root.beginTouch(id: 2, at: point)
        #expect(clock.entries.count == 1)
        clock.fire()
        #expect(host.textView.text == "abcd" && clock.entries.map(\.delay) == [50])
        root.endTouch(id: 1, at: point)
        clock.fire()
        root.endTouch(id: 2, at: point)
        #expect(host.textView.text == "abcd")
        root.beginTouch(id: 3, at: point)
        root.moveTouch(id: 3, to: .zero)
        root.moveTouch(id: 3, to: point)
        clock.fire()
        root.endTouch(id: 3, at: point)
        #expect(host.textView.text == "abc") // leaving permanently cancels this hold
        root.beginTouch(id: 4, at: point)
        host.replaceDocument("new document")
        let writes = host.writes.count
        clock.fire()
        #expect(host.textView.text == "new document" && host.writes.count == writes)
        root.endTouch(id: 4, at: point)
        #expect(clock.entries.isEmpty)
        try session.deactivate()
    }

    @Test(arguments: [false, true])
    func deleteRepeatUsesCompositionThenProxyAndStopsOnErrorOrLifecycle(_ error: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine(), clock = ManualRepeatScheduler()
        host.replaceDocument("pre")
        let session = try scriptedSession(host, engine)
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, pending: "n"), testFrame(3)]
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router, scheduleDeleteRepeat: clock.schedule)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!)
        root.render(layout: layout, frame: session.frame!, tokens: [])
        let key = try #require(layout.rows.flatMap { $0 }.first { $0.action == .delete })
        let point = CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)
        root.beginTouch(id: 1, at: point)
        #expect(session.frame?.markedText == "n" && host.textView.text == "pren")
        if error {
            engine.failure = .destroyed
            clock.fire()
            #expect(router.lastError != nil && clock.entries.isEmpty)
            engine.failure = nil
        } else {
            clock.fire()
            #expect(!session.hasComposition && host.textView.text == "pre")
            clock.fire()
            #expect(host.textView.text == "pr")
        }
        root.cancelTouches()
        router.deactivate()
        try session.deactivate() // Removing the owned marked range here is legitimate cleanup.
        let writes = host.writes.count, events = engine.events.count
        clock.fire(); root.endTouch(id: 1, at: point)
        #expect(host.writes.count == writes && engine.events.count == events && clock.entries.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func overlappingOneShotConsumesOnlyTheFirstAcceptedPhysicalLetter(_ reverse: Bool, _ latin: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        session.autoCapitalization = false
        if latin { router.activate(.key(.switchToLatin)) }
        router.activate(.key(.shift))
        engine.frames = [testFrame(1, pending: reverse ? "q" : "w")]
        let root = KeyboardRootView(router: router)
        let refresh = {
            root.render(layout: KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, inputState: router.inputState), frame: session.frame!, tokens: [])
        }
        router.onChange = refresh; refresh()
        let activationEvents = engine.events.count
        let keys = root.keyboardLayout!.rows[0]
        let q = CGPoint(x: keys[0].hitFrame.x + 2, y: keys[0].hitFrame.y + 2)
        let w = CGPoint(x: keys[1].hitFrame.x + 2, y: keys[1].hitFrame.y + 2)
        root.beginTouch(id: 1, at: q); root.beginTouch(id: 2, at: w)
        root.endTouch(id: reverse ? 2 : 1, at: reverse ? w : q)
        root.endTouch(id: reverse ? 1 : 2, at: reverse ? q : w)
        #expect(host.textView.text == (reverse ? "Wq" : "Qw"))
        #expect(engine.events.count - activationEvents == (latin ? 0 : 1))
        #expect(host.writes.filter { $0 == "insert" }.count == (latin ? 2 : 1))
        if !latin {
            #expect(engine.events.last == .char(reverse ? 113 : 119, nowMs: 0))
            #expect(session.frame?.markedText == (reverse ? "q" : "w"))
        }
        try session.deactivate()
    }

    @Test func pendingLowercaseContactResolvesCurrentUppercaseAction() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        engine.frames = [testFrame(1, pending: "q")]
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!)
        root.render(layout: layout, frame: session.frame!, tokens: [])
        let key = layout.rows[0][0].hitFrame, point = CGPoint(x: key.x + 2, y: key.y + 2)
        let activationEvents = engine.events.count
        root.beginTouch(id: 1, at: point)
        router.activate(.key(.shift))
        root.endTouch(id: 1, at: point)
        #expect(host.textView.text == "Q" && engine.events.count == activationEvents)
        #expect(!session.hasComposition && router.inputState.letterCase == .lower)
        try session.deactivate()
    }

    @Test(arguments: [KeyboardInputState.Width.auto, .half, .full])
    func pendingLetterUsesCurrentASCIIAndWidthPolicy(_ width: KeyboardInputState.Width) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        engine.frames = [testFrame(1, pending: "q")]
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        if width != .auto { router.activate(.key(.width(.auto))) }
        if width == .full { router.activate(.key(.width(.half))) }
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, inputState: router.inputState)
        root.render(layout: layout, frame: session.frame!, tokens: [])
        let key = layout.rows[0][0].hitFrame, point = CGPoint(x: key.x + 2, y: key.y + 2)
        let activationEvents = engine.events.count
        root.beginTouch(id: 1, at: point)
        router.activate(.key(.literal("https://", raw: true)))
        #expect(session.literalPolicy.asciiActive)
        root.endTouch(id: 1, at: point)
        #expect(engine.events.count - activationEvents == (width == .full ? 1 : 0))
        #expect(session.hasComposition == (width == .full))
        try session.deactivate()
    }

    @Test(arguments: [440.0, 756, 834, 1032])
    func physicalSchemeMenuUsesEveryEffectiveLanguageKey(_ width: Double) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let traits = keyboardTraits(width: width, height: width == 440 ? 348 : (width == 1032 ? 403 : 340), idiom: width == 440 ? .phone : .pad)
        let layout = KeyboardLayout.make(traits: traits, frame: session.frame!)
        root.render(layout: layout, frame: session.frame!, tokens: [])
        let schemeAction: KeyboardKeyAction = .switchToLatin
        let space = try #require(layout.keys.first { $0.action == .space })
        #expect(!root.canShowSchemeChoices(at: CGPoint(x: space.hitFrame.x + 2, y: space.hitFrame.y + 2)))
        let key = try #require(layout.keys.first { $0.action == schemeAction })
        let point = CGPoint(x: key.hitFrame.x + 2, y: key.hitFrame.y + 2)
        var anchors: [CGRect] = []
        let activationEvents = engine.events.count
        router.onSchemeChoices = { anchors.append($0) }
        root.beginTouch(id: 1, at: point)
        #expect(root.canShowSchemeChoices(at: point)) // Shared recognizer gate.
        #expect(root.showSchemeChoices(at: point))
        root.endTouch(id: 1, at: point)
        #expect(anchors == [key.visualFrame.cgRect])
        #expect(router.inputState.language == .chinese && host.writes.isEmpty && engine.events.count == activationEvents)
        #expect(!root.showSchemeChoices(at: CGPoint(x: -1, y: -1)))
        root.render(layout: KeyboardLayout.make(traits: traits, frame: session.frame!, textEnabled: false), frame: session.frame!, tokens: [])
        #expect(!root.canShowSchemeChoices(at: point) && !root.showSchemeChoices(at: point))
        let composing = testFrame(1, pending: "ni", indices: [0])
        let expanded = KeyboardLayout.make(traits: traits, frame: composing, candidatesExpanded: true)
        root.render(layout: expanded, frame: composing, tokens: [])
        // The phone row shifts during composition. Test the current hit frame, not the old one.
        let expandedPoint: CGPoint
        if width == 440 {
            let hit = try #require(expanded.keys.first { $0.action == .switchToLatin }).hitFrame.cgRect
            expandedPoint = CGPoint(x: hit.midX, y: hit.midY)
        } else {
            expandedPoint = point
        }
        #expect(root.canShowSchemeChoices(at: expandedPoint) == (width == 440 || width == 756))
        #expect(root.showSchemeChoices(at: expandedPoint) == (width == 440 || width == 756))
        root.render(layout: KeyboardLayout.make(traits: keyboardTraits(context: .email), frame: session.frame!), frame: session.frame!, tokens: [])
        #expect(!root.canShowSchemeChoices(at: point) && !root.showSchemeChoices(at: point))
        router.deactivate()
        root.render(layout: layout, frame: session.frame!, tokens: [])
        #expect(!root.canShowSchemeChoices(at: point) && !root.showSchemeChoices(at: point))
        try session.deactivate()
    }

    @Test func heldOrdinaryContactCannotWriteIntoAChangedDocumentAtRelease() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.activate(.key(.switchToLatin))
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, inputState: router.inputState)
        root.render(layout: layout, frame: session.frame!, tokens: [])
        let key = layout.rows[0][0].hitFrame
        let point = CGPoint(x: key.x + 2, y: key.y + 2)
        root.beginTouch(id: 1, at: point)
        host.replaceDocument("changed")
        let writes = host.writes.count
        root.endTouch(id: 1, at: point)
        #expect(host.textView.text == "changed" && host.writes.count == writes)
        try session.deactivate()
    }

    @Test(arguments: [false, true])
    func cancellingOnlySiblingPreservesGlobesRemainingLifecycle(_ terminalCancel: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var advance = 0, phases: [String] = []
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { advance += 1 }, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 756, height: 340, idiom: .pad),
                                         frame: testFrame(0), inputState: .init(language: .latin))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let globe = try #require(layout.keys.first { $0.action == .globe }).hitFrame, key = layout.rows[0][0].hitFrame
        let start = CGPoint(x: globe.x + 5, y: globe.y + 5)
        let letter = CGPoint(x: key.x + 5, y: key.y + 5)
        root.beginTouch(id: 1, at: start, forwardInputModeList: { phases.append("began") })
        root.beginTouch(id: 2, at: letter)
        root.cancelTouches(ids: [2], forwardInputModeList: { phases.append("wrong-sibling-cancel") })
        root.moveTouch(id: 1, to: .zero, forwardInputModeList: { phases.append("moved") })
        if terminalCancel {
            root.cancelTouches(ids: [1], forwardInputModeList: { phases.append("cancelled") })
        } else {
            root.endTouch(id: 1, at: .zero, forwardInputModeList: { phases.append("ended") })
        }
        root.endTouch(id: 1, at: .zero, forwardInputModeList: { phases.append("late") })
        root.endTouch(id: 2, at: letter)
        #expect(phases == ["began", "moved", terminalCancel ? "cancelled" : "ended"])
        #expect(advance == 0 && host.writes.isEmpty)
        try session.deactivate()
    }

    @Test func cancellingGlobeLeavesItsSiblingKeyEligible() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var advance = 0, phases: [String] = []
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { advance += 1 }, showList: { _, _ in }), hide: {})
        router.activate(.key(.switchToLatin))
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 756, height: 340, idiom: .pad),
                                         frame: testFrame(0), inputState: router.inputState)
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let globe = try #require(layout.keys.first { $0.action == .globe }).hitFrame, key = layout.rows[0][0].hitFrame
        let start = CGPoint(x: globe.x + 5, y: globe.y + 5)
        let letter = CGPoint(x: key.x + 5, y: key.y + 5)
        root.beginTouch(id: 1, at: start, forwardInputModeList: { phases.append("began") })
        root.beginTouch(id: 2, at: letter)
        root.cancelTouches(ids: [1], forwardInputModeList: { phases.append("cancelled") })
        root.moveTouch(id: 1, to: .zero, forwardInputModeList: { phases.append("late") })
        root.endTouch(id: 2, at: letter)
        #expect(phases == ["began", "cancelled"] && advance == 0)
        #expect(host.textView.text == "Q")
        try session.deactivate()
    }

    @Test func cancellingOneShiftContactPreservesTheOtherUntilItsOwnTermination() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 1032, height: 403, idiom: .pad), frame: testFrame(0))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let shifts = layout.rows.flatMap { $0 }.filter { $0.action == .shift }
        let left = CGPoint(x: shifts[0].hitFrame.x + 5, y: shifts[0].hitFrame.y + 5)
        let right = CGPoint(x: shifts[1].hitFrame.x + 5, y: shifts[1].hitFrame.y + 5)
        root.beginTouch(id: 1, at: left); root.beginTouch(id: 2, at: right)
        root.cancelTouches(ids: [1])
        #expect(router.inputState.shiftHeld && router.inputState.letterCase == .lower)
        root.cancelTouches(ids: [2])
        #expect(!router.inputState.shiftHeld && router.inputState.letterCase == .lower)
        #expect(host.writes.isEmpty)
        try session.deactivate()
    }

    @Test func siblingCollapseRevokesCandidateReleaseOutsideCurrentGeometry() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: Array(0..<20)), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let tokens = session.candidateTokens
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let refresh = {
            root.render(layout: KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!,
                candidatesExpanded: router.candidatesExpanded), frame: session.frame!, tokens: session.candidateTokens)
        }
        router.onChange = refresh
        router.activate(.toggle)
        let panel = root.keyboardLayout!.candidateStrip
        let held = try #require(panel.cells.first { $0.hitFrame.y >= 44 && $0.hitFrame.height > 0 })
        let point = CGPoint(x: held.hitFrame.x + 5, y: held.hitFrame.y + 5)
        let toggle = try #require(panel.toggle).hitFrame
        let collapse = CGPoint(x: toggle.x + 5, y: toggle.y + 5)
        root.beginTouch(id: 1, at: point)
        root.beginTouch(id: 2, at: collapse)
        root.endTouch(id: 2, at: collapse)
        #expect(!router.candidatesExpanded)
        #expect(!root.keyboardLayout!.candidateStrip.contentFrame.cgRect.contains(point))
        let writes = host.writes.count, calls = engine.events.count
        root.endTouch(id: 1, at: point)
        #expect(host.writes.count == writes && engine.events.count == calls)
        #expect(session.candidateTokens == tokens && session.hasComposition)
        router.deactivate()
        try session.deactivate()
    }

    @Test func cancelledLetterChordDoesNotConsumeOneShot() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        router.activate(.key(.shift))
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0), inputState: router.inputState)
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let shift = layout.rows[2][0].hitFrame, letter = layout.rows[0][0].hitFrame
        root.beginTouch(id: 1, at: CGPoint(x: shift.x + 5, y: shift.y + 5))
        root.beginTouch(id: 2, at: CGPoint(x: letter.x + 5, y: letter.y + 5))
        root.cancelTouches()
        #expect(router.inputState.letterCase == .upper && !router.inputState.shiftHeld)
        #expect(host.writes.isEmpty)
        router.deactivate()
        try session.deactivate()
    }

    @Test(arguments: [false, true])
    func globeRetainsListDispatchForTheFullContactLifecycle(_ cancelled: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var advances = 0
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { advances += 1 }, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 756, height: 340, idiom: .pad), frame: testFrame(0))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let globeKey = try #require(layout.keys.first { $0.action == .globe })
        let rect = globeKey.hitFrame
        let start = CGPoint(x: rect.x + 10, y: rect.y + 10)
        let moved = CGPoint(x: start.x, y: start.y - 80)
        var forwarded: [String] = []
        // Structural evidence: the production value-contact path receives per-phase forwarders.
        // Only actual UIKit callbacks construct a forwarder carrying a real UIEvent.
        root.beginTouch(id: 1, at: start, forwardInputModeList: { forwarded.append("began") })
        root.moveTouch(id: 1, to: moved, forwardInputModeList: { forwarded.append("moved") })
        if cancelled { root.cancelTouches(forwardInputModeList: { forwarded.append("cancelled") }) }
        else { root.endTouch(id: 1, at: moved, forwardInputModeList: { forwarded.append("ended") }) }
        #expect(forwarded == ["began", "moved", cancelled ? "cancelled" : "ended"])
        root.endTouch(id: 1, at: moved, forwardInputModeList: { forwarded.append("late") })
        #expect(forwarded.count == 3 && advances == 0)
        let globe = try #require((root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityIdentifier == globeKey.accessibilityIdentifier
        })
        #expect(globe.accessibilityActivate())
        #expect(advances == 1 && host.writes.isEmpty)
        try session.deactivate()
    }

    @Test func elementFramesLabelsOrderAndActivationComeFromSharedGeometry() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var advances = 0
        let router = KeyboardInteractionRouter(session: session,
            inputModeActions: .init(advance: { advances += 1 }, showList: { _, _ in }), hide: {})
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 756, height: 340, idiom: .pad), frame: testFrame(0),
            inputState: .init(language: .latin))
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: 756, height: 340))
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
        let globeKey = try #require(keys.first { $0.action == .globe })
        let globe = try #require(elements.first { $0.accessibilityIdentifier == globeKey.accessibilityIdentifier })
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
        router.activate(.key(.switchToLatin))
        let root = KeyboardRootView(router: router)
        root.frame = CGRect(x: 0, y: 0, width: 440, height: 348)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: testFrame(0), inputState: router.inputState)
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        let q = layout.rows[0][0].hitFrame, w = layout.rows[0][1].hitFrame
        root.beginTouch(id: 1, at: CGPoint(x: q.x + 10, y: q.y + 10))
        for _ in 0..<30 { root.moveTouch(id: 1, to: CGPoint(x: w.x + 10, y: w.y + 10)) }
        root.endTouch(id: 1, at: CGPoint(x: w.x + 10, y: w.y + 10))
        #expect(host.textView.text == "W")
        root.beginTouch(id: 2, at: CGPoint(x: q.x + 10, y: q.y + 10))
        root.cancelTouches()
        root.endTouch(id: 2, at: .zero)
        #expect(host.textView.text == "W")
        #expect(root.layer.sublayers?.filter { $0 is CAShapeLayer }.count == 2)
        #expect(!root.subviews.contains { $0 is UIControl && !$0.isHidden })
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
        let layout = KeyboardLayout.make(traits: keyboardTraits(width: 756, height: 340, idiom: .pad),
                                         frame: testFrame(0), inputState: .init(language: .latin))
        root.render(layout: layout, frame: testFrame(0), tokens: [])
        root.layoutIfNeeded()
        let material = try #require(root.subviews.first as? UIVisualEffectView)
        #expect(material.isHidden)
        let visibleSubviews = root.subviews.filter { !$0.isHidden }
        #expect(visibleSubviews.count == 1)
        #expect(visibleSubviews.first?.isUserInteractionEnabled == false)
        let globe = try #require((layout.rows.flatMap { $0 } + layout.bottomActions).first { $0.action == .globe }).hitFrame
        let point = CGPoint(x: globe.x + 5, y: globe.y + 5)
        root.beginTouch(id: 1, at: point, forwardInputModeList: { lists += 1 })
        root.endTouch(id: 1, at: point, forwardInputModeList: { lists += 1 })
        #expect(lists == 2 && advances == 0)
        root.beginTouch(id: 2, at: point)
        root.endTouch(id: 2, at: point)
        #expect(lists == 2 && advances == 1)
        root.traitOverrides.preferredContentSizeCategory = .accessibilityLarge
        NotificationCenter.default.post(name: UIAccessibility.reduceTransparencyStatusDidChangeNotification, object: nil)
        root.touchesBegan([], with: nil); root.touchesMoved([], with: nil)
        root.touchesEnded([], with: nil); root.touchesCancelled([], with: nil)
        #expect(host.writes.isEmpty)
        try session.deactivate()
    }

    @Test(arguments: [(320.0, 348.0, KeyboardTraits.Idiom.phone), (440, 348, .phone),
                       (700, 340, .pad), (756, 340, .pad), (950, 403, .pad), (1032, 403, .pad)],
          [(false, false), (false, true), (true, false), (true, true)])
    func partialPunctuationRendersLegibleNonoverlappingFeedback(_ profile: (Double, Double, KeyboardTraits.Idiom),
                                                              _ options: (Bool, Bool)) throws {
        let (expanded, largeType) = options
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(), nowMs: 0)
        for byte in "nihao".utf8 { try session.handle(.char(byte, nowMs: 1)) }
        let before = session.frame!
        let prefix = try #require(before.candidates.first { $0.text == "你" && $0.keySpan < 5 })
        try session.handle(.moveSelection(delta: Int16(prefix.absoluteIndex) - Int16(before.highlight), nowMs: 2))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        #expect(!router.activate(.key(.literal("，", raw: false))))
        #expect(router.lastError == .compositionNotSettled)
        let frame = session.frame!, document = host.textView.text, tokens = session.candidateTokens
        #expect(!frame.candidates.isEmpty && session.hasComposition && !document!.contains("，"))
        let root = KeyboardRootView(router: router)
        root.frame = CGRect(x: 0, y: 0, width: profile.0, height: profile.1)
        root.overrideUserInterfaceStyle = .light
        if largeType { root.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge }
        root.statusMessage = router.diagnostic
        let traits = keyboardTraits(width: profile.0, height: profile.1, idiom: profile.2)
        let ordinary = KeyboardLayout.make(traits: traits, frame: frame, candidatesExpanded: expanded)
        let layout = KeyboardLayout.make(traits: traits, frame: frame, candidatesExpanded: expanded, showsDiagnostic: true)
        root.render(layout: layout, frame: frame, tokens: tokens)
        let diagnostic = try #require(layout.candidateStrip.diagnosticFrame)
        let measured = ("请先完成选词\n标点未插入" as NSString).boundingRect(
            with: CGSize(width: diagnostic.width - 12, height: 1000), options: .usesLineFragmentOrigin,
            attributes: [.font: UIFont.systemFont(ofSize: largeType ? 18 : 15)], context: nil)
        #expect(measured.width <= diagnostic.width - 12 && measured.height <= diagnostic.height)
        #expect(layout.rows == ordinary.rows && layout.bottomActions == ordinary.bottomActions)
        #expect(layout.candidateStrip.frame == ordinary.candidateStrip.frame)
        #expect(layout.candidateStrip.cells.map(\.candidate) == frame.candidates.map(IOSCandidatePresentation.init))
        #expect(layout.candidateStrip.cells.contains { $0.visualFrame.width >= 64 && $0.visualFrame.height >= 44 })
        let candidateRects = layout.candidateStrip.cells.flatMap { [$0.visualFrame, $0.hitFrame, $0.accessibilityFrame] }
        let controls = layout.candidateStrip.pageControls + (layout.candidateStrip.toggle.map { [$0] } ?? [])
        let rects = candidateRects + controls.flatMap { [$0.visualFrame, $0.hitFrame, $0.accessibilityFrame] } +
            (layout.rows.flatMap { $0 } + layout.bottomActions).flatMap { [$0.visualFrame, $0.hitFrame, $0.accessibilityFrame] }
        #expect(rects.allSatisfy { !$0.cgRect.intersects(diagnostic.cgRect) || $0.width == 0 || $0.height == 0 })
        root.layoutIfNeeded()
        let surface = try #require(root.subviews.first { !$0.isHidden && !$0.isUserInteractionEnabled })
        surface.layer.displayIfNeeded()
        let renderer = UIGraphicsImageRenderer(size: root.bounds.size)
        let image = renderer.image { context in
            UIColor.white.setFill(); context.fill(root.bounds)
            surface.layer.render(in: context.cgContext)
        }
        let cropped = try #require(image.cgImage?.cropping(to: CGRect(x: diagnostic.x * image.scale,
            y: diagnostic.y * image.scale, width: diagnostic.width * image.scale, height: diagnostic.height * image.scale)))
        let width = cropped.width, height = cropped.height
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let darkPixels = bytes.withUnsafeMutableBytes { buffer -> Int in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            let pixels = buffer.bindMemory(to: UInt8.self)
            return stride(from: 0, to: pixels.count, by: 4).filter {
                pixels[$0] < 100 && pixels[$0 + 1] < 100 && pixels[$0 + 2] < 100 && pixels[$0 + 3] > 200
            }.count
        }
        #expect(darkPixels > 50) // Actual canvas pixels, not status assignment or an image-size check.
        let element = try #require((root.accessibilityElements as? [UIAccessibilityElement])?.first {
            $0.accessibilityIdentifier == "keyboard-status"
        })
        #expect(element.accessibilityLabel == router.diagnostic)
        #expect(element.accessibilityTraits.contains(.staticText) && !element.accessibilityTraits.contains(.button))
        #expect(session.frame == frame && session.candidateTokens == tokens && host.textView.text == document)
        try session.deactivate()
    }

    @Test(arguments: [false, true], [false, true])
    func voiceOverScrollRevealsOriginalWindowTokensWithoutRustPaging(_ expanded: Bool, _ diagnostic: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: Array(0..<20)), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let originalTokens = session.candidateTokens
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let refresh = {
            root.render(layout: KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!,
                candidateScrollOffset: router.candidateScrollOffset, candidatesExpanded: expanded,
                showsDiagnostic: diagnostic),
                frame: session.frame!, tokens: session.candidateTokens)
        }
        router.onChange = refresh
        if expanded { router.activate(.toggle) }
        refresh()
        let labels = { (root.accessibilityElements as? [UIAccessibilityElement]) ?? [] }
        #expect(!labels().contains { $0.accessibilityIdentifier == "candidate-19" })
        #expect(!root.accessibilityScroll(expanded ? .down : .right))
        #expect(!root.accessibilityScroll(expanded ? .left : .up))
        let writes = host.writes.count, calls = engine.events.count
        #expect(root.accessibilityScroll(expanded ? .up : .left))
        #expect(router.candidateScrollOffset > 0)
        for _ in 0..<20 { _ = root.accessibilityScroll(.next) }
        #expect(!root.accessibilityScroll(.next))
        #expect(engine.events.count == calls && host.writes.count == writes)
        #expect(session.candidateTokens == originalTokens)
        let end = try #require(labels().first { $0.accessibilityIdentifier == "candidate-19" })
        let endCell = try #require(root.keyboardLayout?.candidateStrip.cells.last)
        #expect(end.accessibilityFrameInContainerSpace == endCell.accessibilityFrame.cgRect)
        #expect(root.accessibilityScroll(.previous))
        for _ in 0..<20 { _ = root.accessibilityScroll(.previous) }
        #expect(!root.accessibilityScroll(.previous))
        for _ in 0..<20 { _ = root.accessibilityScroll(.next) }
        let last = try #require(labels().first { $0.accessibilityIdentifier == "candidate-19" })
        #expect(last.accessibilityActivate())
        #expect(engine.events.last == .select(index: 19, nowMs: 0))
        #expect(host.textView.text == "你")
        router.deactivate()
        try session.deactivate()
    }

    @Test(arguments: [false, true], [false, true])
    func candidateOffAxisEscapeCannotCommitEvenIfItReturns(_ expanded: Bool, _ returnInside: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        if expanded { router.activate(.toggle) }
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, candidatesExpanded: expanded)
        root.render(layout: layout, frame: session.frame!, tokens: session.candidateTokens)
        let cell = layout.candidateStrip.cells[0].hitFrame
        let start = CGPoint(x: cell.x + 10, y: cell.y + 10)
        let outside = expanded ? CGPoint(x: -30, y: start.y) : CGPoint(x: start.x, y: 120)
        let writes = host.writes.count, events = engine.events.count
        root.beginTouch(id: 1, at: start)
        root.moveTouch(id: 1, to: outside)
        root.endTouch(id: 1, at: returnInside ? start : outside)
        #expect(host.writes.count == writes && engine.events.count == events)
        #expect(session.hasComposition && host.textView.text == "ni")
        try session.deactivate()
    }

    @Test func candidateReleaseJustOutsideItsClippedCellIsNotATap() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let layout = KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!)
        root.render(layout: layout, frame: session.frame!, tokens: session.candidateTokens)
        let cell = layout.candidateStrip.cells[0].hitFrame
        root.beginTouch(id: 1, at: CGPoint(x: cell.x + 10, y: cell.maxY - 2))
        let writes = host.writes.count
        root.endTouch(id: 1, at: CGPoint(x: cell.x + 10, y: cell.maxY + 2))
        #expect(host.writes.count == writes && session.hasComposition)
        try session.deactivate()
    }

    @Test(arguments: [false, true])
    func capsShiftLetterChordPreservesCapsInEitherReleaseOrder(_ shiftFirst: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let refresh = {
            root.render(layout: KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, inputState: router.inputState),
                        frame: session.frame!, tokens: session.candidateTokens)
        }
        router.onChange = refresh
        router.activate(.key(.shift)); router.activate(.key(.shift))
        refresh()
        let shift = root.keyboardLayout!.rows[2][0].hitFrame
        let shiftPoint = CGPoint(x: shift.x + 10, y: shift.y + 10)
        root.beginTouch(id: 1, at: shiftPoint)
        let letter = root.keyboardLayout!.rows[0][0].hitFrame
        let letterPoint = CGPoint(x: letter.x + 10, y: letter.y + 10)
        root.beginTouch(id: 2, at: letterPoint)
        if shiftFirst {
            root.endTouch(id: 1, at: shiftPoint)
            #expect(router.inputState.letterCase == .caps)
            root.endTouch(id: 2, at: letterPoint)
        } else {
            root.endTouch(id: 2, at: letterPoint)
            root.endTouch(id: 1, at: shiftPoint)
        }
        #expect(router.inputState.letterCase == .caps && !router.inputState.shiftHeld)
        #expect(host.textView.text == "Q")
        router.deactivate()
        try session.deactivate()
    }

    @Test(arguments: [false, true])
    func shiftCandidateChordNeverBecomesAnUnusedShiftTap(_ shiftFirst: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let original = session.candidateTokens[0]
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let root = KeyboardRootView(router: router)
        let refresh = {
            root.render(layout: KeyboardLayout.make(traits: keyboardTraits(), frame: session.frame!, inputState: router.inputState),
                        frame: session.frame!, tokens: session.candidateTokens)
        }
        router.onChange = refresh
        refresh()
        let shift = root.keyboardLayout!.rows[2][0].hitFrame
        let shiftPoint = CGPoint(x: shift.x + 10, y: shift.y + 10)
        root.beginTouch(id: 1, at: shiftPoint)
        let cell = root.keyboardLayout!.candidateStrip.cells[0].hitFrame
        let candidatePoint = CGPoint(x: cell.x + 10, y: cell.y + 10)
        root.beginTouch(id: 2, at: candidatePoint)
        if shiftFirst {
            root.endTouch(id: 1, at: shiftPoint)
            #expect(router.inputState.letterCase == .lower)
            root.endTouch(id: 2, at: candidatePoint)
        } else {
            root.endTouch(id: 2, at: candidatePoint)
            root.endTouch(id: 1, at: shiftPoint)
        }
        #expect(router.inputState.letterCase == .lower && !router.inputState.shiftHeld)
        #expect(host.textView.text == "你")
        #expect(engine.events.last == .select(index: original.identity.absoluteIndex, nowMs: 0))
        router.deactivate()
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
