import LingxiIOSLayout
import LingxiIOSShared
import Testing
import UIKit

@MainActor
struct KeyboardInteractionRouterTests {
    @Test(arguments: [KeyboardInputState.Layer.emoji, .emoticons])
    func panelEntrySettlesCandidateBeforeChangingLayer(_ layer: KeyboardInputState.Layer) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        #expect(router.activate(.key(.input("n"))))
        let action: KeyboardKeyAction = layer == .emoji ? .emoji : .emoticons
        #expect(router.activate(.key(action)))
        #expect(router.inputState.layer == layer)
        #expect(host.textView.text == "你")
        #expect(host.textView.markedTextRange == nil)
        #expect(engine.events.last == .space(nowMs: 0))
        try session.deactivate()
    }

    @Test func dictationKeyDispatchesToSpeechCallback() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        var activations = 0
        router.onDictation = { activations += 1 }
        #expect(router.activate(.key(.dictation)))
        #expect(activations == 1)
        #expect(host.textView.text.isEmpty)
        try session.deactivate()
    }


    @Test func emoticonCategoryNavigationStaysInEmoticons() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        #expect(router.activate(.key(.emoticons)))
        #expect(router.activate(.key(.panelPage(1))))
        #expect(router.activate(.key(.emojiCategory(0))))
        #expect(router.inputState.layer == .emoticons)
        #expect(router.inputState.panelPage == 0)
        #expect(router.inputState.emojiCategory == .frequentlyUsed)
        #expect(router.inputState.emojiSearchText.isEmpty)
        try session.deactivate()
    }

    @Test func numbersMoreAndPanelPagesReturnWithoutSettlingComposition() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hc", display: "hao")]

        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        #expect(router.activate(.key(.input("h"))))
        #expect(router.activate(.key(.numbers)))
        #expect(router.activate(.key(.numbersMore)))
        #expect(router.inputState.layer == .numbersMore)
        #expect(router.activate(.key(.panelPage(1))))
        #expect(router.inputState.panelPage == 1)
        #expect(router.activate(.key(.numbers)))
        #expect(router.inputState.layer == .numbers && router.inputState.panelPage == 0)
        #expect(host.writes.count == 1)
        #expect(session.hasComposition)
        try session.deactivate()
    }

    @Test func panelTransitionClearsPresentationAndRejectsOldTouchState() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let oldState = router.inputState
        router.activate(.toggle)
        router.scroll(by: 120)
        #expect(router.activate(.key(.numbersMore)))
        #expect(router.candidatesExpanded == false && router.candidateScrollOffset == 0)
        #expect(!router.activateContact(.key(.literal("1", raw: true)), epoch: session.engineEpoch, state: oldState))
        #expect(router.lastError == .staleContact)
        router.resetForSchemeChange()
        #expect(router.inputState == KeyboardInputState())
        #expect(router.pinyinScrollOffset == 0 && router.candidateScrollOffset == 0)
        try session.deactivate()
    }
    @Test func nineKeyConfirmationSelectsCandidateWhileReturnStillCommitsRawInput() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        router.activate(.key(.digit(6)))
        #expect(router.activate(.key(.confirmCandidate)))
        #expect(host.textView.text == "你")
        #expect(engine.events.last == .space(nowMs: 0))
        engine.frames = [testFrame(3, pending: "ni", indices: [0]), testFrame(4, commit: "ni")]
        router.activate(.key(.digit(6)))
        #expect(router.activate(.key(.returnAction(.return))))
        #expect(host.textView.text == "你ni")
        #expect(engine.events.last == .enter(nowMs: 0))
        try session.deactivate()
    }

    @Test(arguments: [false, true])
    func confirmationIsActiveOnlyAfterChangedNavigationAndRevealsHighlight(_ changed: Bool) throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hao", indices: [0, 1]),
                         testFrame(2, pending: "hao", indices: [0, 1], highlight: changed ? 1 : 0),
                         testFrame(3, commit: "好")]
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.activate(.key(.input("h")))
        router.scroll(by: 1000)
        router.activate(.key(.tab))
        #expect(router.revealHighlight)
        router.activate(.key(.space))
        #expect(engine.selectionIntents.last == (changed ? .explicit : .passive))
        let before = engine.events.count
        router.activate(.key(.tab))
        #expect(host.textView.text == "好\t" && engine.events.count == before)
        try session.deactivate()
    }

    @Test func explicitCandidateAndResetSchemeContextCannotLeakNavigationIntent() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        engine.frames = [testFrame(1, pending: "ni", indices: [0, 1]),
                         testFrame(2, pending: "ni", indices: [0, 1], highlight: 1), testFrame(3, commit: "ni")]
        try session.handle(.char(110, nowMs: 1))
        try session.perform(.tab(reverse: false), nowMs: 2)
        try session.setScheme(.xiaohe, nowMs: 3)
        #expect(engine.selectionIntents.last == .passive) // Raw Enter is not confirmation.
        engine.frames = [testFrame(4, pending: "hc", indices: [0]), testFrame(5, commit: "好")]
        try session.handle(.char(104, nowMs: 4))
        try session.select(candidate: session.candidateTokens[0], nowMs: 5)
        #expect(engine.selectionIntents.last == .explicit)
        engine.frames = [testFrame(6, pending: "ni", indices: [0, 1]), testFrame(7, pending: "ni", indices: [0, 1], highlight: 1)]
        try session.handle(.char(110, nowMs: 6)); try session.perform(.tab(reverse: false), nowMs: 7)
        host.replaceDocument("different")
        try session.contextDidChange(nowMs: 8)
        engine.frames = [testFrame(8, pending: "ni", indices: [0]), testFrame(9, commit: "你")]
        try session.handle(.char(110, nowMs: 9)); try session.handle(.space(nowMs: 10))
        #expect(engine.selectionIntents.last == .passive)
        try session.deactivate()
    }

    @Test func lettersEditingReturnAndLiteralActionsReachSessionExactlyOnce() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "n"), testFrame(2, commit: "n")]
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        #expect(router.activate(.key(.input("n"))))
        #expect(router.activate(.key(.literal("A", raw: true))))
        #expect(host.textView.text == "nA")
        #expect(engine.events == [.reset(nowMs: 0), .char(110, nowMs: 0), .enter(nowMs: 0)])
        #expect(router.activate(.key(.delete)))
        #expect(router.activate(.key(.space)))
        #expect(router.activate(.key(.returnAction(.return))))
        #expect(host.textView.text == "n \n")
        try session.deactivate()
    }

    @Test func shiftDoubleTapCapsAndHeldShiftShareStateWithoutLanguageSwitches() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        var now: UInt64 = 100
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {}, nowMs: { now })
        router.activate(.key(.shift))
        #expect(router.inputState.letterCase == .upper)
        now = 400
        router.activate(.key(.shift))
        #expect(router.inputState.letterCase == .caps)
        router.activate(.key(.shift))
        #expect(router.inputState.letterCase == .lower)
        router.beginShift()
        router.activate(.key(.literal("A", raw: true)))
        router.endShift()
        #expect(router.inputState.letterCase == .lower && !router.inputState.shiftHeld)
        #expect(router.inputState.language == .chinese)
        #expect(host.textView.text == "A")
        now = 800
        router.activate(.key(.shift))
        router.activate(.key(.literal("B", raw: true)))
        now = 850
        router.activate(.key(.shift))
        #expect(router.inputState.letterCase == .upper)
        #expect(host.textView.text == "AB")
        try session.deactivate()
    }

    @Test func languageLayerAndWidthTransitionsAreRealAndLayerChangesDoNotSettle() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hc", display: "hao"), testFrame(2, commit: "hc")]
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.activate(.key(.input("h")))
        let before = host.writes.count
        router.activate(.key(.numbers)); router.activate(.key(.symbols))
        router.activate(.key(.width(.auto)))
        #expect(router.inputState.width == .half)
        router.activate(.key(.width(.half)))
        #expect(router.inputState.width == .full)
        router.activate(.key(.width(.full)))
        router.activate(.key(.alphabet))
        #expect(host.writes.count == before && session.hasComposition)
        router.activate(.key(.shift))
        #expect(router.activate(.key(.switchToLatin)))
        #expect(host.textView.text == "hc")
        #expect(router.inputState.language == .latin && router.inputState.layer == .alphabet && router.inputState.letterCase == .lower)
        router.activate(.key(.switchToLatin))
        #expect(router.inputState.language == .chinese)
        try session.deactivate()
    }

    @Test func renderedDigitAndCandidateCallbacksKeepOldEpochAndNeverRebindByIndex() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [9, 10], windowStart: 9),
                         testFrame(2, pending: "ni", indices: [9, 10], windowStart: 9)]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        let old = try #require(KeyboardActivation.bind(.candidateSlot(1), tokens: session.candidateTokens))
        try session.handle(.char(105, nowMs: 2))
        host.replaceDocument("新焦点")
        let count = engine.events.count
        #expect(!router.activate(old))
        #expect(router.lastError == .staleCandidate)
        #expect(engine.events.count == count && session.engineEpoch == 1)
        #expect(host.textView.text == "新焦点")
        #expect(KeyboardActivation.bind(.candidateSlot(9), tokens: session.candidateTokens) == nil)
        try session.deactivate()
    }

    @Test func tabPagesAndExpansionDoNotInventTextOrCandidateSelections() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0, 1]),
                         testFrame(2, pending: "ni", indices: [0, 1]), testFrame(3, pending: "ni", indices: [0, 1]),
                         testFrame(4, pending: "ni", indices: [0, 1])]
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.activate(.key(.tab)); #expect(host.textView.text == "\t")
        router.activate(.key(.input("n")))
        router.activate(.key(.tab))
        router.beginShift(); router.activate(.key(.tab)); router.endShift()
        router.activate(.key(.page(1)))
        #expect(engine.events.suffix(3) == [.moveSelection(delta: 1, nowMs: 0), .moveSelection(delta: -1, nowMs: 0), .movePage(delta: 1, nowMs: 0)])
        let calls = engine.events.count
        router.activate(.toggle); #expect(router.candidatesExpanded)
        router.scroll(by: 40); #expect(router.candidateScrollOffset == 40)
        router.activate(.toggle); #expect(!router.candidatesExpanded && router.revealHighlight)
        #expect(engine.events.count == calls)
        try session.deactivate()
    }

    @Test func failedPartialSettlementPreservesOneShotAndDeactivatedCallbacksAreInert() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "nihao"), testFrame(2, pending: "hao", committedPreedit: "你")]
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.activate(.key(.input("n"))); router.activate(.key(.shift))
        #expect(!router.activate(.key(.literal("，", raw: false))))
        #expect(router.lastError == .compositionNotSettled && router.inputState.letterCase == .upper)
        #expect(!host.textView.text.contains("，"))
        router.deactivate()
        let calls = engine.events.count
        #expect(!router.activate(.key(.delete)))
        #expect(engine.events.count == calls)
        try session.deactivate()
    }

    @Test func heldShiftLayerAndLanguageActionsDoNotAlsoProduceAShiftTap() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        let session = try scriptedSession(host, engine)
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: {}, showList: { _, _ in }), hide: {})
        router.beginShift(); router.activate(.key(.numbers)); router.endShift()
        #expect(router.inputState.letterCase == .lower)
        router.beginShift(); router.activate(.key(.switchToLatin)); router.endShift()
        #expect(router.inputState.language == .latin && router.inputState.letterCase == .lower)
        #expect(router.inputState.layer == .alphabet && !router.inputState.shiftHeld)
        try session.deactivate()
    }

    @Test func inactiveEngineKeepsSystemActionsButRefusesText() {
        let host = UIKitProxyHost(), session = KeyboardSession(proxy: TextDocumentProxyAdapter { UIKitProxyHost() })
        var advance = 0, hidden = 0
        let router = KeyboardInteractionRouter(session: session, inputModeActions: .init(advance: { advance += 1 }, showList: { _, _ in }), hide: { hidden += 1 })
        #expect(!router.activate(.key(.literal("A", raw: true))))
        #expect(router.activate(.key(.globe)))
        #expect(router.activate(.key(.hideKeyboard)))
        #expect(advance == 1 && hidden == 1 && host.writes.isEmpty)
    }
}
