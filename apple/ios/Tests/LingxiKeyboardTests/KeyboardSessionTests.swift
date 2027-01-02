import Foundation
import LingxiIOSLayout
import LingxiIOSRustBridge
import LingxiIOSShared
import Testing
import UIKit
import XCTest

@MainActor
struct KeyboardSessionTests {
    @Test func testRepeatedTextRejectedAtUnchangedCursor() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("前🙂后")
        host.textView.selectedRange = NSRange(location: 3, length: 0)
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, commit: "你"),
                         testFrame(3, pending: "ni"), testFrame(4, commit: "你")]
        let session = try scriptedSession(host, engine)
        for step: UInt64 in [1, 3] {
            host.dropsInsertions = step == 3
            try session.handle(.char(110, nowMs: step))
            try session.handle(.space(nowMs: step + 1))
            #expect(host.textView.text == "前🙂你后")
        }
        #expect(host.writes.filter { $0 == "insert" }.count == 2)
        #expect(engine.confirmations.map(\.0) == [2, 4])
        #expect(engine.confirmations.map(\.1) == [true, false])
        let secondReceipt = engine.confirmations.first { $0.0 == 4 && $0.1 }
        XCTAssertNil(secondReceipt)
    }

    @Test func failedSelectionConfirmationKeepsSingleWriteAndSkipsPersistenceHint() throws {
        for error in [IOSHostError.ffi(.init(stage: 1, code: 4, recoverable: true, userVisible: false, detail: "stale")), .destroyed] {
            let host = UIKitProxyHost()
            host.replaceDocument("前")
            let engine = ScriptedEngine()
            engine.frames = [testFrame(1, pending: "ni"), testFrame(2, commit: "你", hint: 1)]
            let session = try scriptedSession(host, engine)
            try session.handle(.char(110, nowMs: 1))
            engine.confirmationFailure = error
            #expect(throws: KeyboardSessionError.engine(error)) { try session.handle(.space(nowMs: 2)) }
            #expect(host.textView.text == "前你")
            #expect(host.writes.filter { $0 == "insert" }.count == 1)
            #expect(engine.confirmations.map(\.0) == [2])
            #expect(engine.confirmations.map(\.1) == [true])
            #expect(!session.hasComposition && !session.hasPendingPersistence)
            try session.performIdleMaintenance(nowMs: 3)
            #expect(engine.persistCount == 0)
        }
    }

    @Test func collapsedClippedStarLeavesTextAndHitBoxSeparate() throws {
        let item = IOSCandidatePresentation(text: "很长的候选词", target: .l2(tokenID: 7, generation: 1), isAI: true)
        let strip = CandidateStripLayout.make(frame: testFrame(1),
            bounds: KeyboardRect(x: 0, y: 0, width: 144, height: 46), expanded: false,
            items: [item], itemTextWidths: [280], manualSupplements: true)
        let cell = try #require(strip.cells.first)
        let text = CandidateStripView.labelFrame(for: cell)
        #expect(text.maxX <= cell.textFrame.maxX - 10)
        #expect(cell.hitFrame == cell.visualFrame)
        #expect(cell.accessibilityFrame == cell.hitFrame)
    }

    @Test(arguments: ["/", "@"]) func auxiliaryTriggersDoNotStartASCIIStructure(_ trigger: String) throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [
            testFrame(1, pending: "nihao"),
            testFrame(2, pending: "nihao").withAuxiliary(
                .init(enabled: true, available: true, active: true, trigger: trigger), annotations: []),
            testFrame(3, pending: "nihao").withAuxiliary(
                .init(enabled: true, available: true, active: true, trigger: trigger, code: "h"), annotations: [])
        ]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        try session.handle(.char(try #require(trigger.utf8.first), nowMs: 2))
        #expect(KeyboardInputState().letterAction("h", policy: session.literalPolicy) == .input("h"))
        try session.handle(.char(104, nowMs: 3))
        #expect(session.frame?.auxiliary.code == "h")
        #expect(host.textView.text == "nihao")
    }
    @Test func candidateOnlySettlementCommitsCandidateWithoutLiteralWrite() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        try session.perform(.settleCandidate, nowMs: 2)
        #expect(host.textView.text == "你")
        #expect(host.textView.markedTextRange == nil)
        #expect(engine.events.last == .space(nowMs: 2))
        try session.deactivate()
    }
    @Test func commitReplacesOwnedMarkedTextExactlyOnceThenMarksOnlyRemainingPreedit() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("前🙂后")
        host.textView.selectedRange = NSRange(location: 3, length: 0)
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "nihao", display: "ni hao"),
                         testFrame(2, pending: "hao", committedPreedit: "你", display: "hao", commit: "你"),
                         testFrame(2, pending: "hao", commit: "你"), testFrame(1, commit: "旧")]
        let session = try scriptedSession(host, engine)
        // A host may partially select its marked segment while processing setMarkedText.
        host.onWrite = {
            if let mark = host.textView.markedTextRange, host.textView.text(in: mark) == "ni hao" {
                host.textView.setMarkedText("ni hao", selectedRange: NSRange(location: 1, length: 2))
            }
        }
        try session.handle(.char(110, nowMs: 1))
        #expect(host.textView.text == "前🙂ni hao后")
        try session.handle(.space(nowMs: 2))
        #expect(host.textView.text == "前🙂你hao后")
        let mark = try #require(host.textView.markedTextRange)
        #expect(host.textView.text(in: mark) == "hao")
        let writes = host.writes.count
        try session.handle(.char(97, nowMs: 3))
        try session.handle(.char(98, nowMs: 4))
        #expect(host.textView.text == "前🙂你hao后")
        #expect(host.writes.count == writes)
    }

    @Test func errorFrameAndThrownFailureLeaveDocumentAndCurrentFrameUntouched() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        let failure = IOSFrameError(stage: 1, code: 2, recoverable: true, userVisible: true, detail: "")
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, pending: "bad", commit: "错", error: failure)]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let original = session.frame
        #expect(throws: KeyboardSessionError.engine(.ffi(failure))) { try session.handle(.space(nowMs: 2)) }
        engine.failure = .destroyed
        #expect(throws: KeyboardSessionError.engine(.destroyed)) { try session.handle(.space(nowMs: 3)) }
        #expect(session.frame == original)
        #expect(host.textView.text == "ni")
    }

    @Test func escapeRemovesOnlyOwnUnicodeMarkedSegmentAndDoesNotCommitIt() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("保留🙂")
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "nǐ👨‍👩‍👧"), testFrame(2)]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        try session.handle(.escape(nowMs: 2))
        #expect(host.textView.text == "保留🙂")
        #expect(host.textView.markedTextRange == nil)
        #expect(!host.writes.contains("delete"))
    }

    @Test func idleEditingUsesHostWhileCompositionKeysUseRust() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("甲🙂")
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, pending: "n"), testFrame(3, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.backspace(nowMs: 1))
        try session.handle(.space(nowMs: 2))
        try session.handle(.enter(nowMs: 3))
        #expect(host.textView.text == "甲 \n")
        #expect(engine.events == [.reset(nowMs: 0)])
        try session.handle(.char(110, nowMs: 4))
        try session.handle(.backspace(nowMs: 5))
        try session.handle(.space(nowMs: 6))
        #expect(host.textView.text == "甲 \n你")
        #expect(engine.events.suffix(3) == [.char(110, nowMs: 4), .backspace(nowMs: 5), .space(nowMs: 6)])
    }

    @Test func disabledSearchAndUnsupportedReturnDoNotSubmitButComposingEnterAlwaysUsesRust() throws {
        let host = UIKitProxyHost()
        host.returnKeyType = .search
        host.enablesReturnKeyAutomatically = true
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "hc", display: "hao"), testFrame(2, commit: "hc")]
        let session = try scriptedSession(host, engine)
        try session.handle(.enter(nowMs: 1))
        #expect(host.textView.text == "")
        host.returnKeyType = .send
        try session.handle(.enter(nowMs: 2))
        #expect(host.textView.text == "")
        try session.handle(.char(104, nowMs: 3))
        try session.handle(.enter(nowMs: 4))
        #expect(host.textView.text == "hc")
        host.returnKeyType = .search
        try session.handle(.enter(nowMs: 5))
        #expect(host.textView.text == "hc\n")
    }

    @Test func goHonorsAutoEnableAndComposingEnterDoesNotSubmit() throws {
        let host = UIKitProxyHost(), engine = ScriptedEngine()
        host.returnKeyType = .go
        host.enablesReturnKeyAutomatically = true
        engine.frames = [testFrame(1, pending: "hc", display: "hao"), testFrame(2, commit: "hc")]
        let session = try scriptedSession(host, engine)
        try session.handle(.enter(nowMs: 1))
        #expect(host.textView.text == "")
        #expect(host.writes.isEmpty)
        try session.handle(.char(104, nowMs: 2))
        try session.handle(.enter(nowMs: 3))
        #expect(host.textView.text == "hc")
        #expect(!session.hasComposition)
        #expect(engine.events.suffix(2) == [.char(104, nowMs: 2), .enter(nowMs: 3)])
        let writes = host.writes.count
        try session.handle(.enter(nowMs: 4))
        #expect(host.textView.text == "hc\n")
        #expect(host.writes.count == writes + 1)
    }

    @Test func ownCallbacksIncludingSynchronousWritesDoNotResetComposition() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "n"), testFrame(2, pending: "ni")]
        let session = try scriptedSession(host, engine)
        host.onWrite = { try? session.contextDidChange(nowMs: 1) }
        try session.handle(.char(110, nowMs: 1))
        try session.contextDidChange(nowMs: 2)
        try session.handle(.char(105, nowMs: 3))
        try session.contextDidChange(nowMs: 4)
        #expect(host.textView.text == "ni")
        #expect(session.engineEpoch == 1)
        #expect(engine.events == [.reset(nowMs: 0), .char(110, nowMs: 1), .char(105, nowMs: 3)])
    }

    @Test func documentReplacementInvalidatesTokensWithoutWritingOldMarkIntoNewDocument() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0])]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let old = try #require(session.candidateTokens.first)
        host.replaceDocument("新文档")
        let writes = host.writes.count
        try session.contextDidChange(nowMs: 2)
        #expect(host.textView.text == "新文档")
        #expect(host.writes.count == writes)
        #expect(!session.hasComposition)
        #expect(session.engineEpoch == 2)
        #expect(throws: KeyboardSessionError.staleCandidate) { try session.select(candidate: old, nowMs: 3) }
    }

    @Test func sameDocumentCursorMovementResetsWithoutDeletingUnrelatedText() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("前后")
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.textView.selectedRange = NSRange(location: 0, length: 0)
        try session.contextDidChange(nowMs: 2)
        #expect(session.engineEpoch == 2)
        #expect(!session.hasComposition)
        #expect(host.textView.text == "前后ni")
    }

    @Test func nilContextsStillAllowLocalCompositionAndDocumentIdentityChanges() throws {
        let host = UIKitProxyHost()
        host.hideContext = true
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        try session.contextDidChange(nowMs: 2)
        try session.handle(.space(nowMs: 3))
        #expect(host.textView.text == "你")
        host.replaceDocument("另一处")
        try session.contextDidChange(nowMs: 4)
        #expect(session.engineEpoch == 2)
        #expect(host.textView.text == "另一处")
    }

    @Test(arguments: [false, true], [false, true])
    func availabilityOnlyTransitionPreservesCompositionAndRustSubmission(_ initiallyHidden: Bool, _ useEnter: Bool) throws {
        let host = UIKitProxyHost()
        host.replaceDocument("前🙂")
        host.hideContext = initiallyHidden
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, commit: useEnter ? "ni" : "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.hideContext = !initiallyHidden
        try session.contextDidChange(nowMs: 2)
        #expect(session.engineEpoch == 1)
        #expect(session.hasComposition)
        let submit: IOSInputEvent = useEnter ? .enter(nowMs: 3) : .space(nowMs: 3)
        try session.handle(submit)
        #expect(host.textView.text == (useEnter ? "前🙂ni" : "前🙂你"))
        #expect(engine.events == [.reset(nowMs: 0), .char(110, nowMs: 1), submit])
    }

    @Test func hideThenRestoreSameContextKeepsCompositionUntilRustCommit() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni"), testFrame(2, commit: "你")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.hideContext = true
        try session.contextDidChange(nowMs: 2)
        host.hideContext = false
        try session.contextDidChange(nowMs: 3)
        #expect(session.engineEpoch == 1)
        #expect(session.hasComposition)
        try session.handle(.space(nowMs: 4))
        #expect(host.textView.text == "你")
        #expect(engine.events.last == .space(nowMs: 4))
    }

    @Test(arguments: [false, true])
    func unavailableSideDoesNotMaskEstablishedChangeOnOtherSide(_ hideBefore: Bool) throws {
        let host = UIKitProxyHost()
        host.replaceDocument("前后")
        host.textView.selectedRange = NSRange(location: 1, length: 0)
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.hideBeforeContext = hideBefore
        host.hideAfterContext = !hideBefore
        host.textView.text = hideBefore ? "前ni变" : "变ni后"
        host.textView.selectedRange = NSRange(location: 3, length: 0)
        let writes = host.writes.count
        try session.contextDidChange(nowMs: 2)
        #expect(session.engineEpoch == 2)
        #expect(!session.hasComposition)
        #expect(host.textView.text == (hideBefore ? "前ni变" : "变ni后"))
        #expect(host.writes.count == writes)
    }

    @Test func newlyAvailableContextEstablishesEvidenceForLaterChange() throws {
        let host = UIKitProxyHost()
        host.hideContext = true
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.hideContext = false
        try session.contextDidChange(nowMs: 2)
        #expect(session.engineEpoch == 1)
        #expect(session.hasComposition)
        host.textView.selectedRange = NSRange(location: 0, length: 0)
        try session.contextDidChange(nowMs: 3)
        #expect(session.engineEpoch == 2)
        #expect(!session.hasComposition)
        #expect(host.textView.text == "ni")
    }

    @Test func restoredChangedContextInvalidatesEstablishedEvidenceAcrossAvailabilityGap() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("前")
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.hideContext = true
        try session.contextDidChange(nowMs: 2)
        #expect(session.engineEpoch == 1)
        host.textView.text = "变ni"
        host.textView.selectedRange = NSRange(location: 3, length: 0)
        host.hideContext = false
        try session.contextDidChange(nowMs: 3)
        #expect(session.engineEpoch == 2)
        #expect(!session.hasComposition)
        #expect(host.textView.text == "变ni")
    }

    @Test func changedDocumentIdentityInvalidatesCompositionEvenWithUnknownContext() throws {
        let host = UIKitProxyHost()
        host.hideContext = true
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.documentIdentifier = UUID()
        try session.contextDidChange(nowMs: 2)
        #expect(session.engineEpoch == 2)
        #expect(!session.hasComposition)
        #expect(host.textView.text == "ni")
    }

    @Test(arguments: [false, true])
    func deactivationAvailabilityChangeStillCancelsOnlyOwnedMark(_ initiallyHidden: Bool) throws {
        let host = UIKitProxyHost()
        host.replaceDocument("保留🙂")
        host.hideContext = initiallyHidden
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.hideContext = !initiallyHidden
        try session.deactivate()
        #expect(host.textView.text == "保留🙂")
        #expect(host.textView.markedTextRange == nil)
        #expect(engine.persistCount == 1)
        #expect(engine.destroyCount == 1)
    }

    @Test func deactivationChangedDocumentIdentityDoesNotRemoveUncertainMark() throws {
        let host = UIKitProxyHost()
        host.hideContext = true
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        host.documentIdentifier = UUID()
        let writes = host.writes.count
        try session.deactivate()
        #expect(host.textView.text == "ni")
        #expect(host.writes.count == writes)
        #expect(engine.destroyCount == 1)
    }

    @Test func recreatedEngineRepeatingABISessionGenerationAndIndexRejectsOldHostToken() throws {
        let host = UIKitProxyHost()
        let first = ScriptedEngine()
        let second = ScriptedEngine()
        first.frames = [testFrame(1, pending: "ni", indices: [0])]
        second.frames = [testFrame(1, pending: "ni", indices: [0]), testFrame(2, commit: "你")]
        var creations = 0
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host }, makeEngine: { _ in
            creations += 1
            return creations == 1 ? first : second
        })
        let configuration = try testConfiguration()
        try session.activate(configuration: configuration, nowMs: 0)
        try session.handle(.char(110, nowMs: 1))
        let old = try #require(session.candidateTokens.first)
        try session.activate(configuration: configuration, nowMs: 2)
        try session.handle(.char(110, nowMs: 3))
        let fresh = try #require(session.candidateTokens.first)
        #expect(old.identity == fresh.identity)
        #expect(old.engineEpoch != fresh.engineEpoch)
        let events = second.events.count
        let writes = host.writes.count
        #expect(throws: KeyboardSessionError.staleCandidate) { try session.select(candidate: old, nowMs: 4) }
        #expect(second.events.count == events)
        #expect(host.writes.count == writes)
        try session.select(candidate: fresh, nowMs: 5)
        #expect(host.textView.text == "你")
        #expect(first.destroyCount == 1)
    }

    @Test func candidateChecksAllIdentityFieldsAndVisibleWindowBeforeEngineOrProxy() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(3, sessionID: 7, pending: "ni", indices: [9, 10], windowStart: 9)]
        let session = try scriptedSession(host, engine)
        // Initial scripted reset uses session zero; a different-session publication is ignored.
        try session.handle(.char(110, nowMs: 1))
        #expect(session.frame?.sessionID == 0)
        engine.frames = [testFrame(3, pending: "ni", indices: [9, 10], windowStart: 9)]
        try session.handle(.char(110, nowMs: 2))
        for id in [IOSCandidateIdentity(sessionID: 1, generation: 3, absoluteIndex: 9),
                   IOSCandidateIdentity(sessionID: 0, generation: 2, absoluteIndex: 9),
                   IOSCandidateIdentity(sessionID: 0, generation: 3, absoluteIndex: 8),
                   IOSCandidateIdentity(sessionID: 0, generation: 3, absoluteIndex: 11)] {
            #expect(throws: KeyboardSessionError.staleCandidate) {
                try session.select(candidate: KeyboardCandidateToken(engineEpoch: session.engineEpoch, identity: id), nowMs: 3)
            }
        }
        #expect(throws: KeyboardSessionError.candidateTokenRequired) { try session.handle(.select(index: 9, nowMs: 4)) }
        #expect(engine.events.count == 3)
        #expect(host.textView.text == "ni")
    }

    @Test func knownStaleCandidateCannotResetANewerSessionEvenWhenContextHasChanged() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", indices: [0])]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        let stale = KeyboardCandidateToken(engineEpoch: 0,
            identity: IOSCandidateIdentity(sessionID: 0, generation: 1, absoluteIndex: 0))
        host.replaceDocument("新焦点")
        let calls = engine.events.count
        #expect(throws: KeyboardSessionError.staleCandidate) { try session.select(candidate: stale, nowMs: 2) }
        #expect(engine.events.count == calls)
        #expect(session.engineEpoch == 1)
        #expect(host.textView.text == "新焦点")
    }

    @Test func committedPreeditStillRoutesToRustEvenWhenDisplayIsEmpty() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, committedPreedit: "你", display: ""), testFrame(2, commit: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        #expect(session.hasComposition)
        try session.handle(.enter(nowMs: 2))
        #expect(host.textView.text == "ni")
        #expect(engine.events.last == .enter(nowMs: 2))
    }

    @Test func persistenceIsCoalescedOffKeyPathAndMaintenanceNeverReplaysCommit() throws {
        let host = UIKitProxyHost()
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni", hint: 1), testFrame(2, commit: "你", hint: 1)]
        engine.maintenanceFrame = testFrame(3, commit: "你", hint: 1)
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        try session.performIdleMaintenance(nowMs: 2)
        #expect(engine.maintainCount == 0)
        try session.handle(.space(nowMs: 3))
        #expect(engine.persistCount == 0)
        try session.performIdleMaintenance(nowMs: 4)
        #expect(host.textView.text == "你")
        #expect(engine.persistCount == 1)
        engine.maintenanceFrame = nil
        try session.performIdleMaintenance(nowMs: 5)
        #expect(engine.persistCount == 1)
        try session.deactivate()
        #expect(engine.persistCount == 2)
        #expect(engine.destroyCount == 1)
        #expect(throws: KeyboardSessionError.inactive) { try session.handle(.space(nowMs: 6)) }
    }

    @Test func deactivationCancelsOwnPreeditAndDestroysEvenIfSavingFails() throws {
        let host = UIKitProxyHost()
        host.replaceDocument("保留")
        let engine = ScriptedEngine()
        engine.frames = [testFrame(1, pending: "ni")]
        let session = try scriptedSession(host, engine)
        try session.handle(.char(110, nowMs: 1))
        engine.failure = .destroyed
        #expect(throws: KeyboardSessionError.engine(.destroyed)) { try session.deactivate() }
        #expect(host.textView.text == "保留")
        #expect(engine.destroyCount == 1)
        #expect(!session.isActive)
        try session.deactivate()
        #expect(engine.destroyCount == 1)
    }

    @Test func realRustXiaoheRawEnterAndCandidateCommitWorkWithoutLearningStorage() throws {
        let host = UIKitProxyHost()
        let session = KeyboardSession(proxy: TextDocumentProxyAdapter { host })
        try session.activate(configuration: testConfiguration(scheme: .xiaohe), nowMs: 0)
        try session.handle(.char(104, nowMs: 1))
        try session.handle(.char(99, nowMs: 2))
        #expect(session.frame?.displayPinyin == "hao")
        try session.handle(.enter(nowMs: 3))
        #expect(host.textView.text == "hc")
        try session.handle(.char(104, nowMs: 4))
        try session.handle(.char(99, nowMs: 5))
        let candidate = try #require(session.candidateTokens.first)
        try session.select(candidate: candidate, nowMs: 6)
        #expect(host.textView.text == "hc好")
        try session.performIdleMaintenance(nowMs: 7)
        #expect(host.textView.text == "hc好")
        try session.deactivate()
    }
}
