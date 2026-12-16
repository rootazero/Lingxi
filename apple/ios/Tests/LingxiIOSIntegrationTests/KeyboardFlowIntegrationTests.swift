import Foundation
import LingxiIOSLayout
import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import UIKit

@MainActor
private final class FlowKeyboardController: LingxiKeyboardViewController {
    let host = UIKitProxyHost()
    var fullAccessOverride = false
    override var textDocumentProxy: any UITextDocumentProxy { host }
    override var hasFullAccess: Bool { fullAccessOverride }
}

/// Cross-boundary tests, not installed-keyboard E2E. Text is synthetic original sample data.
@MainActor
struct KeyboardFlowIntegrationTests {
    @Test func trackpadInsertionRespectsKeysConsumedByPartialChoice() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        try flow.type("nihao")
        let partial = try #require(flow.session.frame?.candidates.first { $0.text == "你" && $0.keySpan < 5 })
        let token = try #require(flow.session.candidateTokens.first { $0.identity == partial.identity })
        #expect(flow.router.activate(.candidate(token)))
        try flow.type(String(repeating: "a", count: 42) + "b")
        let before = flow.session.frame?.preedit.map(\.text).joined()
        #expect(flow.router.moveCaret(by: -1, epoch: flow.router.engineEpoch))
        try flow.tapLabel("c")
        #expect(flow.session.frame?.preedit.map(\.text).joined() == before)
    }

    @Test func trackpadEditsPendingKeysInsteadOfCommittingOrAppending() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        try flow.type("nhao")
        #expect(flow.router.moveCaret(by: -3, epoch: flow.router.engineEpoch))
        try flow.tapLabel("i")
        #expect(flow.session.frame?.preedit.map(\.text).joined() == "nihao")
        #expect(flow.host.textView.markedTextRange != nil)
        try flow.tap(.delete)
        #expect(flow.session.frame?.preedit.map(\.text).joined() == "nhao")
        try flow.tap(.returnAction(.return))
        #expect(flow.host.textView.text == "nhao")
    }

    @Test func slideModifiersReturnToLettersAndDoNotRepeatOnCancel() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        func point(_ action: KeyboardKeyAction) throws -> CGPoint {
            let rect = try #require(flow.root.keyboardLayout?.keys.first { $0.action == action }).hitFrame.cgRect
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        let root = flow.root
        root.beginTouch(id: 3, at: try point(.shift))
        root.endTouch(id: 3, at: try point(.literal("Q", raw: true)))
        #expect(flow.host.textView.text == "Q")
        #expect(!flow.router.inputState.shiftHeld && flow.router.inputState.letterCase == .lower)
        root.beginTouch(id: 4, at: try point(.numbers))
        root.endTouch(id: 4, at: try point(.literal("7", raw: true)))
        #expect(flow.host.textView.text == "Q7")
        #expect(flow.router.inputState.layer == .alphabet)
        root.beginTouch(id: 5, at: try point(.numbers))
        root.cancelTouches()
        #expect(flow.router.inputState.layer == .alphabet && flow.host.textView.text == "Q7")
    }

    @Test func nineKeyCanvasRoutesDigitsChoicesAndRejectsStaleChoiceBindings() throws {
        let flow = try CanvasFlowFixture(scheme: .nineKey)
        defer { flow.close() }
        for digit in [5, 2, 4, 3, 2] { try flow.tap(.digit(UInt8(digit))) }
        #expect(flow.session.frame?.displayPinyin == "52432")
        #expect(flow.session.frame?.candidates.isEmpty == false)
        #expect(flow.session.frame?.pinyinChoices.isEmpty == false)
        #expect(flow.engine.processed.contains { if case .digit = $0 { true } else { false } })

        try flow.session.handle(.reset(nowMs: 100))
        flow.render()
        for digit in [6, 4, 4, 2, 2, 6] { try flow.tap(.digit(UInt8(digit))) }
        #expect(flow.session.frame?.candidates.isEmpty == false)
        let choice = try #require(flow.session.frame?.pinyinChoices.first)
        try flow.tap(.pinyinChoice(choice))
        #expect(flow.engine.processed.contains {
            if case .selectPinyin(let index, let generation, let sessionID, _) = $0 {
                return index == UInt32(choice.stableID) && generation == choice.generation && sessionID == choice.sessionID
            }
            return false
        })

        let stale = choice
        try flow.tap(.digit(2))
        #expect(!flow.router.activate(.key(.pinyinChoice(stale))))
        #expect(flow.router.lastError == .staleCandidate)
    }

    @Test func nineKeyPinsMiKeepsMarkedInputAndClearsTheSelectedChoices() throws {
        let flow = try CanvasFlowFixture(scheme: .nineKey)
        defer { flow.close() }
        try flow.tap(.digit(6))
        try flow.tap(.digit(4))
        let before = try #require(flow.session.frame)
        let choice = try #require(before.pinyinChoices.first { $0.text == "mi" })
        #expect(!before.markedText.isEmpty)
        #expect(flow.host.textView.markedTextRange != nil)
        #expect(!flow.host.writes.contains("insert"))
        try flow.tap(.pinyinChoice(choice))
        let after = try #require(flow.session.frame)
        #expect(after.markedText == "mi'")
        #expect(after.displayPinyin == "mi'")
        #expect(after.pinyinChoices.isEmpty)
        #expect(flow.host.textView.markedTextRange != nil)
        #expect(!flow.host.writes.contains("insert"))
    }


    @Test(arguments: IOSInputScheme.allCases)
    func numericPanelDigitExtendsMarkedCompositionAndEmojiCommitsIt(_ scheme: IOSInputScheme) throws {
        let flow = try CanvasFlowFixture(scheme: scheme)
        defer { flow.close() }
        if scheme == .nineKey {
            try flow.tap(.digit(6))
            try flow.tap(.digit(4))
            let ni = try #require(flow.session.frame?.pinyinChoices.first { $0.text == "ni" })
            try flow.tap(.pinyinChoice(ni))
        } else {
            try flow.type("ni")
        }
        let candidate = try #require(flow.session.frame?.candidates.first?.text)
        try flow.tap(.numbers)
        try flow.tap(.literal("1", raw: true))
        let frame = try #require(flow.session.frame)
        #expect(frame.markedText.hasSuffix("1"))
        #expect(flow.host.textView.markedTextRange != nil)
        #expect(!flow.host.writes.contains("insert"))
        #expect(frame.candidates.contains { $0.text == candidate + "1" })
        try flow.tap(.emoji)
        #expect(!flow.session.hasComposition)
        #expect(flow.host.textView.text == candidate + "1")
    }

    @Test(arguments: [false, true])
    func idleNumericPanelStillInsertsDirectly(_ latin: Bool) throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        if latin {
            #expect(flow.router.activate(.key(.switchToLatin)))
            flow.render()
        }
        try flow.tap(.numbers)
        try flow.tap(.literal("1", raw: true))
        #expect(flow.host.textView.text == "1")
        #expect(flow.host.textView.markedTextRange == nil)
        #expect(!flow.session.hasComposition)
        #expect(flow.host.writes.contains("insert"))
    }

    @Test(arguments: [IOSInputScheme.quanpin, .xiaohe, .ziranma, .microsoft, .sogou, .abc, .jiajia, .ziguang, .nineKey])
    func panelNavigationKeepsVoiceOverElementsBoundToVisibleProductionKeys(_ scheme: IOSInputScheme) throws {
        let flow = try CanvasFlowFixture(scheme: scheme)
        defer { flow.close() }
        try flow.tap(.numbers)
        try flow.tap(.emoji)
        for _ in 0..<10 where flow.root.keyboardLayout?.keys.contains(where: { $0.action == .panelPage(1) }) == true {
            try flow.tap(.panelPage(1))
        }
        try flow.tap(.emojiCategory(Int16(KeyboardPanelCatalog.EmojiCategory.smileysAndPeople.rawValue)))
        let elements = try #require(flow.root.accessibilityElements as? [UIAccessibilityElement])
        let identifiers = elements.compactMap { $0.accessibilityIdentifier }
        #expect(!elements.isEmpty)
        #expect(Set(identifiers).count == identifiers.count)
        #expect(elements.allSatisfy { !($0.accessibilityLabel ?? "").isEmpty })
        let bounds = flow.root.bounds.insetBy(dx: -1, dy: -1)
        #expect(elements.allSatisfy { bounds.contains($0.accessibilityFrameInContainerSpace) })
    }


    @Test(arguments: IOSInputScheme.allCases)
    func emojiFooterEntersEmoticons(_ scheme: IOSInputScheme) throws {
        let flow = try CanvasFlowFixture(scheme: scheme)
        defer { flow.close() }
        try flow.tap(.emoji)
        #expect(flow.root.keyboardLayout?.keys.contains { $0.action == .emoticons } == true)
        try flow.tap(.emoticons)
        #expect(flow.router.inputState.layer == .emoticons)
        #expect(flow.root.keyboardLayout?.keys.contains { key in
            if case .literal = key.action { return true }
            return false
        } == true)
    }


    @Test(arguments: ["iphone", "ipadmini", "ipad11", "ipad13"], [false, true])
    func realCanvasCommitsDeletesAndResetsAcrossProfiles(_ profile: String, _ dark: Bool) throws {
        let flow = try CanvasFlowFixture(profile: profile, dark: dark)
        defer { flow.close() }
        try flow.type("nihao")
        #expect(flow.session.frame?.candidates.first?.text == "你好")
        let originalOrder = flow.session.frame!.candidates.map(\.identity)
        #expect(flow.root.keyboardLayout?.candidateStrip.cells.map { $0.candidate.identity } == originalOrder)
        try flow.tapCandidate()
        #expect(flow.host.textView.text == "你好" && !flow.session.hasComposition)
        try flow.tap(.delete)
        #expect(flow.host.textView.text == "你")
        try flow.type("hao")
        flow.host.replaceDocument("新字段")
        try flow.session.contextDidChange(nowMs: 20)
        flow.render()
        #expect(!flow.session.hasComposition && flow.session.candidateTokens.isEmpty)
        #expect(flow.host.textView.text == "新字段")
        #expect(flow.engine.processed.contains { if case .select = $0 { true } else { false } })
    }

    @Test(arguments: [false, true])
    func actualPartialPrefixRemainsVisibleAndAccessibleWithoutDuplicatingHostText(_ rawEnter: Bool) throws {
        let flow = try CanvasFlowFixture(profile: "ipad13")
        defer { flow.close() }
        try flow.type("nihao")
        let partial = try #require(flow.session.frame?.candidates.first { $0.text == "你" && $0.keySpan < 5 })
        let token = try #require(flow.session.candidateTokens.first { $0.identity == partial.identity })
        #expect(flow.router.activate(.candidate(token)))
        let frame = try #require(flow.session.frame)
        #expect(frame.panelEchoText.hasPrefix("你") && !frame.markedText.contains("你"))
        #expect(flow.root.keyboardLayout?.candidateStrip.panelEchoFrame != nil)
        let echo = (flow.root.accessibilityElements as? [UIAccessibilityElement])?.first { $0.accessibilityIdentifier == "panel-echo" }
        #expect(echo?.accessibilityLabel == frame.panelEchoText)
        let mark = try #require(flow.host.textView.markedTextRange)
        #expect(flow.host.textView.text(in: mark) == frame.markedText)
        if rawEnter {
            try flow.tap(.delete)
            #expect(flow.session.frame?.panelEchoText.hasPrefix("你") == true)
            try flow.tap(.returnAction(.return))
            #expect(flow.host.textView.text == "你ha")
        } else {
            try flow.tap(.space)
            #expect(flow.host.textView.text == "你好")
        }
        #expect(!flow.session.hasComposition)
    }

    @Test(arguments: [(IOSInputScheme.quanpin, "nihao"), (.xiaohe, "uurufa")])
    func returnUsesRawKeysThroughRenderedActionNotDisplay(_ sample: (IOSInputScheme, String)) throws {
        let flow = try CanvasFlowFixture(scheme: sample.0)
        defer { flow.close() }
        try flow.type(sample.1)
        if sample.0 == .xiaohe {
            #expect(flow.session.frame?.displayPinyin != sample.1)
            #expect(flow.host.textView.text != sample.1)
        }
        try flow.tap(.returnAction(.return))
        #expect(flow.host.textView.text == sample.1)
        #expect(!flow.session.hasComposition && flow.host.textView.markedTextRange == nil)
    }

    @Test func partialPunctuationRefusalTravelsBackToVisibleCanvasWithoutRetry() throws {
        let flow = try CanvasFlowFixture(profile: "ipad13")
        defer { flow.close() }
        try flow.type("nihao")
        let partial = try #require(flow.session.frame?.candidates.first { $0.text == "你" && $0.keySpan < 5 })
        let steps = Int(partial.absoluteIndex - flow.session.frame!.highlight)
        for _ in 0..<steps { try flow.tap(.tab) }
        #expect(flow.session.frame?.highlight == partial.absoluteIndex)
        try flow.tap(.numbers)
        let before = flow.engine.processed.count
        try flow.tapLabel("，")
        #expect(flow.router.lastError == .compositionNotSettled)
        #expect(flow.root.keyboardLayout?.candidateStrip.diagnosticFrame != nil)
        #expect(flow.engine.processed.count == before + 1)
        #expect(flow.session.hasComposition && !flow.host.textView.text.contains("，"))
        try flow.tap(.numbers)
        try flow.tap(.returnAction(.return))
        #expect(flow.host.textView.text == "你hao")
    }

    @Test func layerCaseWidthAndLanguageChangesUseCurrentSessionWithoutReset() throws {
        let flow = try CanvasFlowFixture(profile: "ipad11")
        defer { flow.close() }
        try flow.type("ni")
        let epoch = flow.session.engineEpoch, generation = flow.session.frame!.generation
        try flow.tap(.numbers)
        try flow.tap(.symbols)
        try flow.tap(.numbers)
        try flow.tap(.numbers)
        try flow.tap(.shift)
        #expect(flow.session.frame?.generation == generation && flow.session.engineEpoch == epoch)
        try flow.tapLabel("A")
        #expect(flow.host.textView.text == "niA")
        try flow.tap(.switchToLatin)
        try flow.tapLabel("b")
        #expect(flow.host.textView.text == "niAb")
        try flow.tap(.switchToLatin)
        try flow.tap(.numbers)
        try flow.tapLabel("1")
        try flow.tap(.symbols)
        try flow.tapLabel(".") // Own numeric evidence selects intelligent halfwidth.
        #expect(flow.host.textView.text == "niAb1.")
        // Native iPad panels do not render width controls; exercise the shared state action.
        #expect(flow.router.activate(.key(.width(.auto))))
        #expect(flow.router.activate(.key(.width(.half))))
        try flow.tapLabel("。") // Explicit fullwidth overrides own ASCII evidence.
        #expect(flow.host.textView.text == "niAb1.。")
        #expect(flow.session.engineEpoch == epoch)
    }

    @Test func numericFooterReturnsToAlphabetAndSymbolFooterReturnsToNumbers() throws {
        let flow = try CanvasFlowFixture(profile: "ipad11")
        defer { flow.close() }
        try flow.tap(.numbers)
        #expect(flow.router.inputState.layer == .numbers)
        try flow.tapBottomAction(.numbers)
        #expect(flow.router.inputState.layer == .alphabet)
        try flow.tap(.numbers)
        try flow.tap(.symbols)
        #expect(flow.router.inputState.layer == .symbols)
        try flow.tapBottomAction(.numbers)
        #expect(flow.router.inputState.layer == .numbers)
        try flow.tapBottomAction(.numbers)
        #expect(flow.router.inputState.layer == .alphabet)
    }

    @Test func expandedRealCandidatesKeepOrderAndOriginalTokensAfterRecreationAreRejected() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        try flow.type("nihao")
        let stale = try #require(flow.session.candidateTokens.first)
        #expect(flow.router.activate(.toggle))
        let panel = try #require(flow.root.keyboardLayout?.candidateStrip)
        #expect(panel.cells.map { $0.candidate.identity } == flow.session.frame?.candidates.map(\.identity))
        #expect(panel.cells.allSatisfy { panel.contentFrame.contains($0.hitFrame) })
        try flow.session.deactivate()
        try flow.session.activate(configuration: testConfiguration(), nowMs: 30)
        #expect(flow.router.activate(.toggle))
        try flow.type("nihao")
        let writes = flow.host.writes.count
        #expect(!flow.router.activate(.candidate(stale)))
        #expect(flow.router.lastError == .staleCandidate && flow.host.writes.count == writes)
        #expect(flow.session.hasComposition)
    }

    @Test(arguments: [false, true], [false, true])
    func actualControllerUsesLocalEngineForSyntheticSearchWithFullAccessOverride(_ fullAccess: Bool, _ search: Bool) throws {
        let controller = FlowKeyboardController()
        controller.fullAccessOverride = fullAccess
        controller.host.returnKeyType = search ? .search : .default
        controller.host.enablesReturnKeyAutomatically = search
        controller.configurationStore = AppGroupStore(sharedDirectoryURL: nil)
        let paths = try IOSResourcePaths(dictionaryPath: testConfiguration().dictionaryPath)
        controller.resourcePaths = { paths }
        var constructions = 0
        controller.engineFactory = { configuration throws(IOSHostError) in
            constructions += 1
            return try RustFFIEngine(configuration: configuration)
        }
        controller.loadViewIfNeeded()
        defer { controller.viewWillDisappear(false) }
        let session = try #require(controller.session), router = try #require(controller.interactionRouter)
        #expect(constructions == 1 && session.isActive)
        #expect(router.activate(.key(.returnAction(session.returnAction))))
        #expect(controller.host.textView.text == (search ? "" : "\n"))
        for value in ["n", "i", "h", "a", "o"] { #expect(router.activate(.key(.input(value)))) }
        #expect(router.activate(.candidate(try #require(session.candidateTokens.first))))
        #expect(router.activate(.key(.returnAction(session.returnAction))))
        #expect(controller.host.textView.text.hasSuffix("你好\n"))
        #expect(constructions == 1) // Only injected local Rust factory; not runtime network interception.
        controller.viewWillDisappear(false)
        controller.viewWillAppear(false)
        #expect(constructions == 2 && controller.session?.isActive == true)
    }

    @Test func schemeReactivationPersistsAndDestroysRealHandleBeforeNewHandle() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        try flow.type("nihao")
        try flow.tapCandidate()
        try flow.session.deactivate()
        #expect(flow.engine.persistCount == 1 && flow.engine.destroyCount == 1)
        let stale = flow.session.engineEpoch
        try flow.session.activate(configuration: testConfiguration(scheme: .xiaohe), nowMs: 40)
        #expect(flow.session.engineEpoch != stale)
        try flow.type("nihc")
        #expect(flow.session.frame?.candidates.first?.text == "你好")
        try flow.tapCandidate()
        #expect(flow.host.textView.text == "你好你好")
    }

    @Test func scriptedStaleFrameCannotWriteOrReplaceRealCanvasSnapshot() throws {
        let engine = ScriptedEngine()
        engine.frames = [testFrame(2, pending: "ni", indices: [0]),
                         testFrame(1, pending: "wrong", commit: "wrong", indices: [1])]
        let flow = try CanvasFlowFixture(scripted: engine)
        defer { flow.close() }
        try flow.type("ni")
        #expect(flow.session.frame?.generation == 2)
        #expect(flow.host.textView.text == "ni")
        #expect(flow.root.keyboardLayout?.candidateStrip.cells.map { $0.candidate.absoluteIndex } == [0])
        engine.failure = .invalidConfiguration("synthetic unavailable engine")
        try flow.tap(.delete)
        #expect(flow.router.lastError != nil && flow.host.textView.text == "ni")
        engine.failure = nil
    }

    @Test func unsupportedGeometryKeepsSystemEscapeWithoutTouchingComposition() throws {
        let flow = try CanvasFlowFixture()
        defer { flow.close() }
        try flow.type("ni")
        let frame = flow.session.frame
        flow.traits = keyboardTraits(width: 600, height: 348, idiom: .phone, context: .number)
        flow.render()
        #expect(flow.root.keyboardLayout?.mode == .unsupported)
        try flow.tap(.globe)
        try flow.tap(.hideKeyboard)
        #expect(flow.advances == 1 && flow.hides == 1 && flow.session.frame == frame)
    }
}
