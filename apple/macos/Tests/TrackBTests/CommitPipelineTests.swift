import Foundation
import RustHostBridge
@testable import InputController
import XCTest

@MainActor
final class CommitPipelineTests: XCTestCase {
    private func plan(_ text: String, origin: String = "translation", target: UInt64 = 7) -> UtilityFrameSnapshot.CommitPlan {
        .init(id: 1, targetToken: target, text: text, origin: origin, format: "eligible")
    }

    func testFormattedReceiptUsesActualUTF16AndSingleInsertion() throws {
        let client = cloudClient()
        let context = CommitContext(client: client, targetToken: 7, adjacent: .unknown(targetToken: 7, selection: client.selectedRange()), secure: false)
        let outcome = CommitPipeline().insert(plan("你好 Linux"), context: context)
        guard case .inserted(let receipt) = outcome else { return XCTFail("expected insertion") }
        XCTAssertEqual(client.insertions, ["你好 Linux"])
        XCTAssertEqual(receipt?.text, "你好 Linux")
        XCTAssertEqual(receipt?.range.length, 8)
    }

    func testRejectedInsertionCannotConfirmAnIdenticalMarkedRange() {
        let client = cloudClient()
        client.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        client.insertions.removeAll()
        client.markedRangeOverride = NSRange(location: 0, length: 1)
        client.dropsInsertions = true
        let context = CommitContext(client: client, targetToken: 7,
            adjacent: .unknown(targetToken: 7, selection: client.selectedRange()), secure: false)
        guard case .inserted(let receipt) = CommitPipeline().insert(plan("你"), context: context) else {
            return XCTFail("expected one insertion attempt")
        }
        XCTAssertNil(receipt)
        XCTAssertEqual(client.markedRange(), NSRange(location: 0, length: 1))
        XCTAssertEqual(client.selectedRange(), NSRange(location: 1, length: 0))
        XCTAssertEqual(client.insertions, ["你"])
        XCTAssertEqual(client.document, "你")
    }

    func testRepeatedTextRejectedAtUnchangedCursor() {
        let client = cloudClient()
        func insert() -> OwnCommitReceipt? {
            let context = CommitContext(client: client, targetToken: 7,
                adjacent: .unknown(targetToken: 7, selection: client.selectedRange()), secure: false)
            guard case .inserted(let receipt) = CommitPipeline().insert(plan("你好"), context: context) else {
                XCTFail("expected one insertion attempt")
                return nil
            }
            return receipt
        }
        XCTAssertNotNil(insert())
        client.dropsInsertions = true
        let secondReceipt = insert()
        XCTAssertNil(secondReceipt)
        XCTAssertEqual(client.document, "你好")
        XCTAssertEqual(client.insertions, ["你好", "你好"])
    }

    func testUnavailableReadbackDoesNotRetryInsertionOrInventProof() {
        let client = cloudClient()
        client.reportsSelection = false
        let context = CommitContext(client: client, targetToken: 7, adjacent: .unknown(targetToken: 7, selection: client.selectedRange()), secure: false)
        guard case .inserted(let receipt) = CommitPipeline().insert(plan("文字"), context: context) else { return XCTFail("expected insertion attempt") }
        XCTAssertNil(receipt)
        XCTAssertEqual(client.insertions, ["文字"])
    }

    func testSecureInputKeepsOrdinaryL1WorkingWithoutReadbackProof() {
        let client = cloudClient()
        let context = CommitContext(client: client, targetToken: 7,
            adjacent: .unknown(targetToken: 7, selection: client.selectedRange()), secure: true)
        guard case .inserted(let receipt) = CommitPipeline().insert(plan("原文", origin: "l1"), context: context) else {
            return XCTFail("secure input must retain ordinary L1 commits")
        }
        XCTAssertEqual(client.insertions, ["原文"])
        XCTAssertNil(receipt)
        XCTAssertEqual(CommitPipeline().insert(plan("AI", origin: "l2"), context: context), .rejected)
    }

    func testTargetAndPrivacyRejectBeforeInsertion() {
        let client = cloudClient()
        let adjacent = AdjacentTextSnapshot.unknown(targetToken: 7, selection: client.selectedRange())
        XCTAssertEqual(CommitPipeline().insert(plan("文字", target: 8), context: .init(client: client, targetToken: 7, adjacent: adjacent, secure: false)), .rejected)
        XCTAssertEqual(CommitPipeline().insert(plan("文字"), context: .init(client: client, targetToken: 7, adjacent: adjacent, secure: true)), .rejected)
        XCTAssertTrue(client.insertions.isEmpty)
    }

    func testCrossCommitSnapshotRequiresExactCaretTargetAndReadback() throws {
        let client = cloudClient()
        client.insertText("前文你好", replacementRange: NSRange(location: NSNotFound, length: 0))
        let receipt = try XCTUnwrap(OwnCommitReceipt.capture(text: "前文你好", client: client, secure: false))
        let tracker = AdjacentTextTracker()
        tracker.record(receipt, targetToken: 7)
        XCTAssertEqual(tracker.snapshot(client: client, targetToken: 7, secure: false).left, "好")
        XCTAssertNil(tracker.snapshot(client: client, targetToken: 8, secure: false).left)
        client.deleteDocumentRange(NSRange(location: 3, length: 1))
        XCTAssertNil(tracker.snapshot(client: client, targetToken: 7, secure: false).left)
        tracker.invalidate()
        XCTAssertNil(tracker.snapshot(client: client, targetToken: 7, secure: false).left)
    }

    func testExternalSourcesNeverRegisterProducedSentence() {
        for origin in ["translation", "clipboard", "phrase", "emoji", "symbol", "date_time", "calculator", "number", "raw", "english_direct"] {
            XCTAssertFalse(plan("内容", origin: origin).registersProducedSentence)
        }
        XCTAssertTrue(plan("内容", origin: "l1").registersProducedSentence)
        XCTAssertTrue(plan("内容", origin: "l2").registersProducedSentence)
    }

    func testReceiptCannotMatchEarlierIdenticalTextAtDifferentCaret() {
        let document = "你好.." as NSString
        XCTAssertNil(OwnCommitReceipt.verify(text: "你好", postInsertSelection: NSRange(location: 4, length: 0)) { range in
            NSMaxRange(range) <= document.length ? document.substring(with: range) : nil
        })
    }
}
