import Foundation
@testable import InputController
import XCTest

@MainActor
private final class L3Client: L3AtomicTextClient {
    var supportsAtomicReplacementAndNativeUndo = true
    var text = "😀飞祥。尾文"
    var reads: [NSRange] = []
    var writes = 0
    var failWrite = false
    var failRead = false
    var undoCallback: (@MainActor () -> Void)?
    var afterRead: (() -> Void)?
    var snapshot = L3HostSnapshot(session: 1, activation: 2,
        document: L3DocumentAnchor(documentID: Data(repeating: 1, count: 32), revision: 4,
            prefixDigest: Data(repeating: 2, count: 32), suffixDigest: Data(repeating: 3, count: 32)),
        cursor: L3CursorAnchor(documentID: Data(repeating: 1, count: 32), utf16Offset: 5,
            selectionEmpty: true, surroundingDigest: Data(repeating: 4, count: 32)))
    func l3Snapshot(for range: NSRange) -> L3HostSnapshot? { snapshot }
    func attributedSubstring(from range: NSRange) -> NSAttributedString? {
        reads.append(range)
        guard !failRead, let swiftRange = Range(range, in: text) else { return nil }
        let value = NSAttributedString(string: String(text[swiftRange]))
        afterRead?()
        return value
    }
    func replaceOneAtomicSentence(range: NSRange, expectedText: String, replacementText: String,
        expectedSnapshot: L3HostSnapshot, transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void) -> L3AtomicWriteConfirmation? {
        guard !failWrite, expectedSnapshot == snapshot,
              let swiftRange = Range(range, in: text), String(text[swiftRange]) == expectedText else { return nil }
        writes += 1
        text.replaceSubrange(swiftRange, with: replacementText)
        undoCallback = nativeUndo
        return L3AtomicWriteConfirmation(newRange: range, postWrite: snapshot)
    }
}
@MainActor
final class L3AtomicHostAdapterTests: XCTestCase {
    private func gate() -> L3AutoAdmission {
        L3AutoAdmission(masterEnabled: true, autoSentenceEnabled: true, independentConsent: true,
            providerScopeMatches: true, safeTarget: true, exactTextAllowed: true, iosKeyboardV1: false,
            configRevision: 1, privacyRevision: 2, capabilityRevision: 3)
    }
    private func request(_ c: L3Client, range: NSRange = NSRange(location: 0, length: 5),
                         text: String = "😀飞祥。", replacement: String = "😀飞翔。") -> AtomicReplaceRequest {
        AtomicReplaceRequest(sourceSentenceID: 7, transactionID: 8, correctionGeneration: 1,
            range: range, expectedText: text, expectedDigest: L3AtomicHostAdapter.bindingDigest(text)!,
            replacementText: replacement, preWrite: c.snapshot,
            configRevision: 1, privacyRevision: 2, capabilityRevision: 3)
    }
    func testExactUTF16ReadbackAndOneFullSentenceWriteNativeUndoCallback() {
        let c = L3Client(); let r = request(c)
        let adapter = L3AtomicHostAdapter(admission: { self.gate() })
        XCTAssertEqual(adapter.probeAtomicReplaceExactUTF16Range(r, client: c), .exactUTF16NativeUndo(revision: 3))
        XCTAssertEqual(c.writes, 0)
        var undo: [UInt64] = []
        let receipt = adapter.atomicReplaceExactUTF16Range(r, client: c) { undo.append($0) }
        XCTAssertTrue(receipt.hostSucceeded)
        XCTAssertEqual(receipt.sourceSentenceID, 7); XCTAssertEqual(receipt.transactionID, 8)
        XCTAssertEqual(receipt.oldText, "😀飞祥。"); XCTAssertEqual(receipt.newText, "😀飞翔。")
        XCTAssertEqual(receipt.newRange, NSRange(location: 0, length: 5))
        XCTAssertEqual(c.text, "😀飞翔。尾文"); XCTAssertEqual(c.writes, 1)
        XCTAssertTrue(c.reads.allSatisfy { $0 == r.range }, "不读取全文，也不按 edit 循环写入")
        XCTAssertEqual(undo, []); c.undoCallback?(); XCTAssertEqual(undo, [8])
        // callback 只回到 Rust 权限路径，不擅自调用/消费任意原生 undo。
        XCTAssertEqual(c.writes, 1)
    }
    func testEveryClosedGateAndIOSFailBeforeReadingOrWriting() {
        let mutations: [(inout L3AutoAdmission) -> Void] = [
            { $0.masterEnabled = false }, { $0.autoSentenceEnabled = false },
            { $0.independentConsent = false }, { $0.providerScopeMatches = false },
            { $0.safeTarget = false }, { $0.exactTextAllowed = false }, { $0.iosKeyboardV1 = true },
            { $0.configRevision += 1 }, { $0.privacyRevision += 1 }, { $0.capabilityRevision += 1 }
        ]
        for change in mutations {
            let c = L3Client(); var a = gate(); change(&a)
            let closedGate = a
            let adapter = L3AtomicHostAdapter(admission: { closedGate })
            XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(request(c), client: c) { _ in XCTFail() }.hostSucceeded)
            XCTAssertEqual(c.writes, 0); XCTAssertEqual(c.reads, []); XCTAssertEqual(c.text, "😀飞祥。尾文")
        }
    }
    func testUnsupportedClientsReadbackFailureStaleTextAndFailedWriteAreNoOps() {
        for field in 0..<5 {
            let c = L3Client(); let r = request(c)
            switch field {
            case 0: c.supportsAtomicReplacementAndNativeUndo = false
            case 1: c.failRead = true
            case 2: c.text = "😀别字。尾文"
            case 3: c.failWrite = true
            default: c.afterRead = { c.snapshot = L3HostSnapshot(session: 99, activation: 2,
                document: c.snapshot.document, cursor: c.snapshot.cursor) }
            }
            let original = c.text
            let adapter = L3AtomicHostAdapter(admission: { self.gate() })
            XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(r, client: c) { _ in XCTFail() }.hostSucceeded)
            XCTAssertEqual(c.text, original); XCTAssertEqual(c.writes, 0); XCTAssertNil(c.undoCallback)
        }
        let c = L3Client(); let adapter = L3AtomicHostAdapter(admission: { self.gate() })
        XCTAssertEqual(adapter.probeAtomicReplaceExactUTF16Range(request(c), client: NSObject()), .unavailable)
    }
    func testSplitSurrogateOverflowAndStaleProbeNeverWrite() {
        let c = L3Client(); let adapter = L3AtomicHostAdapter(admission: { self.gate() })
        for range in [NSRange(location: 1, length: 5), NSRange(location: Int.max - 1, length: 5)] {
            XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(request(c, range: range), client: c) { _ in XCTFail() }.hostSucceeded)
        }
        let r = request(c)
        XCTAssertNotEqual(adapter.probeAtomicReplaceExactUTF16Range(r, client: c), .unavailable)
        c.text = "😀别字。尾文"
        XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(r, client: c) { _ in XCTFail() }.hostSucceeded)
        XCTAssertEqual(c.writes, 0)
    }
    func testConsentWithdrawalDuringReadbackIsCheckedAgain() {
        let c = L3Client(); var a = gate()
        c.afterRead = { a.independentConsent = false }
        let adapter = L3AtomicHostAdapter(admission: { a })
        XCTAssertFalse(adapter.atomicReplaceExactUTF16Range(request(c), client: c) { _ in XCTFail() }.hostSucceeded)
        XCTAssertEqual(c.writes, 0)
    }
    func testDirectUnicodePunctuationAndDotClassifierOnlyFollowSuccessReceipt() {
        let c = L3Client()
        for punctuation in ["。", "！", "？", "!", "?", ".", "\n", "\r\n"] {
            let text = "飞祥" + punctuation
            let receipt = L3SuccessfulCommitReceipt(hostSucceeded: true, commitID: 1, generation: 9,
                text: text, digest: L3AtomicHostAdapter.bindingDigest(text)!, snapshot: c.snapshot)
            let e = SentenceBoundaryClassifier.afterSuccessfulCommit(receipt, boundaryID: 4, rawASCIIContext: ".")
            XCTAssertNotNil(e); XCTAssertEqual(e?.commitID, 1); XCTAssertEqual(e?.generation, 9)
        }
        for context in ["3.14", "v1.2.3", "example.com", "host.local", "https://a.b/", "1.", "host."] {
            XCTAssertNil(SentenceBoundaryClassifier.classify(".", rawASCIIContext: context))
        }
        XCTAssertNotNil(SentenceBoundaryClassifier.classify(".", rawASCIIContext: " . "))
        for context in ["3.14", "v1.2.3", "example.com", "host.local", "https://a.b/"] {
            let text = "版本" + context + "。"
            let receipt = L3SuccessfulCommitReceipt(hostSucceeded: true, commitID: 3, generation: 11,
                text: text, digest: L3AtomicHostAdapter.bindingDigest(text)!, snapshot: c.snapshot)
            let event = SentenceBoundaryClassifier.afterSuccessfulCommit(receipt, boundaryID: 6,
                rawASCIIContext: context)
            XCTAssertEqual(event?.kind, .period)
            XCTAssertEqual(event?.source, .committedCharacter("。"))
            XCTAssertNil(SentenceBoundaryClassifier.classify(".", rawASCIIContext: context))
        }
        let enter = L3SuccessfulCommitReceipt(hostSucceeded: true, commitID: 2, generation: 10,
            text: "飞祥", digest: L3AtomicHostAdapter.bindingDigest("飞祥")!, snapshot: c.snapshot)
        XCTAssertEqual(SentenceBoundaryClassifier.afterSuccessfulCommit(enter, boundaryID: 5,
            rawASCIIContext: "", enterCompleted: true)?.kind, .enter)
        XCTAssertEqual(SentenceBoundaryClassifier.afterSuccessfulCommit(enter, boundaryID: 5,
            rawASCIIContext: "", enterCompleted: true)?.source, .enterConfirmation)
        XCTAssertNil(SentenceBoundaryClassifier.afterSuccessfulCommit(enter, boundaryID: 5, rawASCIIContext: ""))
        let failed = L3SuccessfulCommitReceipt(hostSucceeded: false, commitID: 1, generation: 9,
            text: "。", digest: L3AtomicHostAdapter.bindingDigest("。")!, snapshot: c.snapshot)
        XCTAssertNil(SentenceBoundaryClassifier.afterSuccessfulCommit(failed, boundaryID: 4, rawASCIIContext: "."))
    }
}
