import AIHostBridge
import AppKit
import CandidatePanelController
import CloudAI
import Foundation
import HostSupport
@testable import InputController
import XCTest

@MainActor
final class L2FeedbackTests: XCTestCase {
    private let owner = NSObject()
    private var context: L2FeedbackContext {
        L2FeedbackContext(activation: 1, clientToken: 2, sessionID: 3, clientIdentity: ObjectIdentifier(owner))
    }
    private func candidate(_ token: UInt64, _ text: String, input: String = "ni", kind: UInt32 = 0) -> L2FeedbackCandidate {
        L2FeedbackCandidate(tokenID: token, key: L2FeedbackKey(input: input, text: text, kind: kind, reading: [input]))
    }
    private func batch(_ candidates: [L2FeedbackCandidate], request: UInt64 = 1) -> L2FeedbackBatch {
        L2FeedbackBatch(context: context, publication: L2FeedbackPublication(requestID: request, frameGeneration: 1, revision: 1),
                        candidates: candidates)
    }
    private func receipt(_ text: String) throws -> OwnCommitReceipt {
        let document = text as NSString
        return try XCTUnwrap(OwnCommitReceipt.verify(text: text, postInsertSelection: NSRange(location: document.length, length: 0),
            readback: { NSMaxRange($0) <= document.length ? document.substring(with: $0) : nil }))
    }

    func testRepeatedInputUsesStablePreferenceRatherThanEphemeralTokens() throws {
        var store = L2FeedbackStore()
        let first = candidate(1, "倪"), second = candidate(2, "妮")
        store.install(batch([first, second]))
        let ticket = try XCTUnwrap(store.prepareL2(candidate: second, context: context))
        XCTAssertEqual(store.counter(for: second.key).accepted, 0)
        store.clearBatch() // The committed frame hides the panel before the receipt returns.
        XCTAssertTrue(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("妮")))
        XCTAssertFalse(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("妮")))
        XCTAssertEqual(store.counter(for: first.key).skipped, 1)
        XCTAssertEqual(store.counter(for: second.key).accepted, 1)
        let repeated = [candidate(101, "倪"), candidate(102, "妮")]
        let cells = repeated.map { L2SupplementCandidate(text: $0.key.text, tokenID: $0.tokenID) }
        XCTAssertEqual(store.rank(cells, candidates: repeated).map(\.text), ["妮", "倪"])
        XCTAssertEqual(store.rank(cells, candidates: repeated).map(\.tokenID), [102, 101])
        let mixed = [cells[0], L2SupplementCandidate(english: "hello", composition: "hello"), cells[1]]
        XCTAssertEqual(store.rank(mixed, candidates: repeated).map(\.text), ["妮", "hello", "倪"])
    }

    func testReplacementCancellationAndUnknownCommitNeverCountAsSkipping() throws {
        var store = L2FeedbackStore()
        let item = candidate(1, "倪")
        store.install(batch([item]))
        let ticket = try XCTUnwrap(store.prepareL2(candidate: item, context: context))
        store.install(batch([candidate(2, "妮")], request: 2))
        XCTAssertFalse(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("倪")))
        store.clearBatch()
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.prepareL2(candidate: item, context: context))
    }

    func testActualCompetingL1ReceiptSkipsOnlyItsPublishedBatch() throws {
        var store = L2FeedbackStore()
        let item = candidate(1, "倪")
        store.install(batch([item]))
        XCTAssertNil(store.prepareCompetingL1(context: context, generation: 99))
        let ticket = try XCTUnwrap(store.prepareCompetingL1(context: context, generation: 1))
        XCTAssertTrue(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("你")))
        XCTAssertEqual(store.counter(for: item.key), L2FeedbackCounter(accepted: 0, skipped: 1, corrected: 0))
    }

    func testKindAndReadingEvidenceCannotBeOverriddenByPreference() throws {
        var store = L2FeedbackStore()
        let exact = candidate(1, "倪"), correction = candidate(2, "妮", kind: 2)
        store.install(batch([correction]))
        let ticket = try XCTUnwrap(store.prepareL2(candidate: correction, context: context))
        XCTAssertTrue(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("妮")))
        let cells = [exact, correction].map { L2SupplementCandidate(text: $0.key.text, tokenID: $0.tokenID) }
        XCTAssertEqual(store.rank(cells, candidates: [exact, correction]).map(\.text), ["倪", "妮"])
    }

    func testCountersAndHistoryAreBoundedAndResetInvalidatesPendingReceipts() throws {
        var store = L2FeedbackStore()
        for index in 0..<80 {
            let item = candidate(UInt64(index + 1), "倪", input: "key\(index)")
            store.install(batch([item], request: UInt64(index + 1)))
            let ticket = try XCTUnwrap(store.prepareL2(candidate: item, context: context))
            XCTAssertTrue(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("倪")))
        }
        XCTAssertEqual(store.count, L2FeedbackStore.maxEntries)
        let item = candidate(100, "妮")
        for _ in 0..<260 {
            store.install(batch([item]))
            let ticket = try XCTUnwrap(store.prepareL2(candidate: item, context: context))
            XCTAssertTrue(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("妮")))
        }
        XCTAssertEqual(store.counter(for: item.key).accepted, 255)
        store.install(batch([item]))
        let pending = try XCTUnwrap(store.prepareL2(candidate: item, context: context))
        store.reset()
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.activeSpan(for: context))
        XCTAssertFalse(store.acknowledge(pending, context: context, frameGeneration: 2, receipt: try receipt("妮")))
    }

    func testCorrectionRequiresExplicitIntersectionAndBeforeAndAfterProof() throws {
        var store = L2FeedbackStore()
        let item = candidate(1, "倪")
        store.install(batch([item]))
        let ticket = try XCTUnwrap(store.prepareL2(candidate: item, context: context))
        XCTAssertTrue(store.acknowledge(ticket, context: context, frameGeneration: 2, receipt: try receipt("倪")))
        let span = try XCTUnwrap(store.activeSpan(for: context))
        XCTAssertNil(L2FeedbackEdit.capture(span: span, selection: NSRange(location: 2, length: 0), documentLength: 2,
                                           backspace: true, readback: { _ in "倪" }))
        XCTAssertNil(L2FeedbackEdit.capture(span: span, selection: NSRange(location: 1, length: 0), documentLength: 1,
                                           backspace: true, readback: { _ in "你" }))
        let replacement = try XCTUnwrap(L2FeedbackEdit.capture(span: span, selection: NSRange(location: 0, length: 1),
            documentLength: 1, backspace: false, readback: { _ in "倪" }))
        XCTAssertFalse(replacement.verify(context: context, selection: NSRange(location: 1, length: 0),
            documentLength: 1, receipt: nil, readback: { _ in "你" }))
        XCTAssertTrue(replacement.verify(context: context, selection: NSRange(location: 1, length: 0),
            documentLength: 1, receipt: try receipt("你"), readback: { _ in "你" }))
        let edit = try XCTUnwrap(L2FeedbackEdit.capture(span: span, selection: NSRange(location: 1, length: 0),
            documentLength: 1, backspace: true, readback: { _ in "倪" }))
        XCTAssertFalse(edit.verify(context: context, selection: NSRange(location: 0, length: 0), documentLength: 1,
                                   receipt: nil, readback: { _ in "倪" }))
        XCTAssertTrue(edit.verify(context: context, selection: NSRange(location: 0, length: 0), documentLength: 0,
                                  receipt: nil, readback: { _ in "" }))
        store.corrected(span)
        store.corrected(span)
        XCTAssertEqual(store.counter(for: item.key).corrected, 1)
        XCTAssertNil(store.activeSpan(for: context))
    }
}

@MainActor
final class L2FeedbackHostTests: XCTestCase {
    private func published() async throws -> CloudL2HostHarness {
        let response = #"{"schema_version":1,"words":[{"text":"倪","pinyin":"ni","type":"exact","confidence":0.9},{"text":"妮","pinyin":"ni","type":"exact","confidence":0.9}]}"#
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "finish_reason": "stop", "message": ["role": "assistant", "content": response]
        ]]])
        let settings = L2Settings(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
                                 l2AssociationEnabled: false, l2ReplacementSlots: 2)
        let host = try CloudL2HostHarness(test: self, settings: settings, consent: CloudL2Fixtures.consent,
            behavior: .respond(status: 200, body: body), seed: false)
        XCTAssertNoThrow(try host.bridge.snapshot())
        host.type("ni")
        host.wake()
        await host.settle { host.panel.l2Supplements.count == 2 }
        XCTAssertEqual(cloudHostStubProtocol.recorded.count, 1,
            "Events: \(host.bridge.events.map { String(describing: $0).prefix(200) }); effects: \(host.bridge.batches.flatMap(\.effects).map { String(describing: $0).prefix(250) })")
        XCTAssertEqual(host.panel.l2Supplements.map(\.text), ["倪", "妮"])
        return host
    }
    private func key(_ host: CloudL2HostHarness, text: String) throws -> L2FeedbackKey {
        let overlay = try XCTUnwrap(host.controller.validatedL2Overlay)
        return L2FeedbackKey(input: overlay.stamp.normalized_key_digest.map { String(format: "%02x", $0) }.joined(),
                             text: text, kind: 0, reading: ["ni"])
    }

    func testRealL2SelectionRequiresReceiptAndReordersNextEqualEvidenceBatch() async throws {
        let host = try await published()
        let preference = try key(host, text: "妮")
        let payload = try XCTUnwrap(host.panel.l2SelectionPayload(at: 1))
        XCTAssertTrue(host.controller.selectCandidate(payload: payload))
        XCTAssertEqual(host.client.insertions.last, "妮")
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).accepted, 1)
        host.type("ni")
        host.wake()
        await host.settle { host.panel.l2Supplements.count == 2 }
        XCTAssertEqual(host.panel.l2Supplements.map(\.text), ["妮", "倪"])
        host.client.dropsInsertions = true
        XCTAssertTrue(host.controller.selectCandidate(payload: try XCTUnwrap(host.panel.l2SelectionPayload(at: 0))))
        XCTAssertEqual(host.client.insertions.last, "妮", "The reordered slot must still select its original Rust token")
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).accepted, 1,
                       "A matching older word behind an unchanged caret is not a fresh insertion receipt")
    }

    func testDroppedInsertionDoesNotAcceptAndKeyboardL1SelectionSkips() async throws {
        let host = try await published()
        let preference = try key(host, text: "倪")
        host.type(" ")
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).skipped, 1)
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).accepted, 0)
        try host.controller.clearLearningStatistics()
        XCTAssertEqual(host.controller.l2Feedback.count, 0)

        let dropped = try await published()
        let rejected = try key(dropped, text: "妮")
        dropped.client.dropsInsertions = true
        XCTAssertTrue(dropped.controller.selectCandidate(payload: try XCTUnwrap(dropped.panel.l2SelectionPayload(at: 1))))
        XCTAssertEqual(dropped.controller.l2Feedback.counter(for: rejected).accepted, 0)
        XCTAssertEqual(dropped.controller.l2Feedback.count, 0)
    }

    func testUnrelatedBackspaceDoesNotCorrectAndSecureActivationClearsPreferences() async throws {
        let host = try await published()
        let preference = try key(host, text: "妮")
        XCTAssertTrue(host.controller.selectCandidate(payload: try XCTUnwrap(host.panel.l2SelectionPayload(at: 1))))
        host.type("ni ")
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
            isARepeat: false, keyCode: 51))
        XCTAssertFalse(host.controller.handle(event, client: host.client))
        host.client.deleteDocumentRange(NSRange(location: 1, length: 1))
        host.type("n")
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).accepted, 1)
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).corrected, 0)
        host.controller.activatePrediction(session: 2, activation: 2, clientToken: 3, secure: true)
        XCTAssertEqual(host.controller.l2Feedback.count, 0)
    }

    func testNativeBackspaceOnlyCorrectsTheActuallyEditedAcceptedSpan() async throws {
        let host = try await published()
        let preference = try key(host, text: "妮")
        XCTAssertTrue(host.controller.selectCandidate(payload: try XCTUnwrap(host.panel.l2SelectionPayload(at: 1))))
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
            isARepeat: false, keyCode: 51))
        XCTAssertFalse(host.controller.handle(event, client: host.client))
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).corrected, 0)
        host.client.deleteDocumentRange(NSRange(location: 0, length: 1))
        let release = try XCTUnwrap(NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}",
            isARepeat: false, keyCode: 51))
        XCTAssertFalse(host.controller.handle(release, client: host.client))
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).corrected, 1)
        host.type("n")
        XCTAssertEqual(host.controller.l2Feedback.counter(for: preference).corrected, 1)
    }
}
