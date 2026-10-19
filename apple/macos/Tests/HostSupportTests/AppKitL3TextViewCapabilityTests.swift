import AppKit
import CryptoKit
import HostSupport
import XCTest

/// 真实 NSTextView + 原生 UndoManager；delegate 仅提供宿主持有的撤销管理器与拒绝策略。
@MainActor
private final class CooperatingTextHost: NSObject, NSTextViewDelegate {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 200))
    let manager = UndoManager()
    var rejectReplacement = false

    override init() {
        super.init()
        manager.groupsByEvent = false
        textView.delegate = self
        textView.allowsUndo = true
        textView.string = "前😀飞祥。尾文"
        textView.setSelectedRange(NSRange(location: 6, length: 0))
        manager.removeAllActions()
    }

    func undoManager(for view: NSTextView) -> UndoManager? { manager }
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                  replacementString: String?) -> Bool { !rejectReplacement }

    func capability(documentID: Data = Data(repeating: 7, count: 32), revision: UInt64 = 40)
        -> AppKitL3TextViewCapability {
        AppKitL3TextViewCapability(textView: textView, documentID: documentID,
                                  initialRevision: revision, session: 9, activation: 3)
    }
}

@MainActor
final class AppKitL3TextViewCapabilityTests: XCTestCase {
    private let range = NSRange(location: 1, length: 5)
    private func digest(_ value: String) -> Data { Data(SHA256.hash(data: Data(value.utf8))) }

    private func replace(_ capability: AppKitL3TextViewCapability, snapshot: LingxiL3HostSnapshot,
                         expected: String = "😀飞祥。", replacement: String = "😀飞翔。",
                         undo: @escaping @MainActor () -> Void = {}) -> LingxiL3AtomicWriteConfirmation? {
        capability.replaceOneSentence(range: range, expectedText: expected, replacementText: replacement,
                                      expectedSnapshot: snapshot, transactionID: 11, nativeUndo: undo)
    }

    func testHostSuccessExactUTF16AndRealDigests() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        XCTAssertTrue(capability.supportsAtomicReplacementAndNativeUndo)
        XCTAssertEqual(capability.exactText(in: range), "😀飞祥。")
        XCTAssertNil(capability.exactText(in: NSRange(location: 2, length: 1)))
        XCTAssertNil(capability.exactText(in: NSRange(location: Int.max, length: 2)))
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        XCTAssertEqual(pre.session, 9)
        XCTAssertEqual(pre.activation, 3)
        XCTAssertEqual(pre.document.revision, 40)
        XCTAssertEqual(pre.document.prefixDigest, digest("前"))
        XCTAssertEqual(pre.document.suffixDigest, digest("尾文"))
        XCTAssertEqual(pre.cursor.surroundingDigest, digest(host.textView.string))
        let result = try XCTUnwrap(replace(capability, snapshot: pre))
        XCTAssertEqual(host.textView.string, "前😀飞翔。尾文")
        XCTAssertEqual(result.newRange, range)
        XCTAssertEqual(capability.exactText(in: result.newRange), "😀飞翔。")
        XCTAssertGreaterThan(result.postWrite.document.revision, pre.document.revision)
        XCTAssertEqual(result.postWrite.document.documentID, pre.document.documentID)
        XCTAssertEqual(result.postWrite.cursor.utf16Offset, 6)
        XCTAssertTrue(result.postWrite.cursor.selectionEmpty)
        XCTAssertEqual(result.postWrite.document.prefixDigest, pre.document.prefixDigest)
        XCTAssertEqual(result.postWrite.document.suffixDigest, pre.document.suffixDigest)
        XCTAssertEqual(result.postWrite.cursor.surroundingDigest, digest(host.textView.string))
    }

    func testHostStaleRevisionCursorAndExpectedTextAreZeroWrite() throws {
        for failure in 0..<4 {
            let host = CooperatingTextHost(), capability = host.capability()
            let pre = try XCTUnwrap(capability.snapshot(for: range))
            switch failure {
            case 0:
                // 真实 AppKit 编辑发出 didChange；不是直接修改 adapter 的计数器。
                host.manager.beginUndoGrouping()
                XCTAssertTrue(host.textView.performValidatedReplacement(in: NSRange(location: 6, length: 2),
                                                                         with: NSAttributedString(string: "新文")))
                host.manager.endUndoGrouping()
                XCTAssertGreaterThan(try XCTUnwrap(capability.snapshot(for: range)).document.revision, 40)
            case 1: host.textView.setSelectedRange(NSRange(location: 5, length: 0))
            case 2: host.textView.setSelectedRange(NSRange(location: 1, length: 5))
            default: break
            }
            let before = host.textView.string
            XCTAssertNil(replace(capability, snapshot: pre, expected: failure == 3 ? "😀飞详。" : "😀飞祥。"))
            XCTAssertEqual(host.textView.string, before)
        }
    }

    func testHostValidatedReplacementRefusalIsZeroWriteAndNoUndoCallback() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        host.rejectReplacement = true
        XCTAssertFalse(host.manager.canUndo)
        var undoCount = 0
        XCTAssertNil(replace(capability, snapshot: pre, undo: { undoCount += 1 }))
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        XCTAssertEqual(capability.snapshot(for: range), pre)
        XCTAssertFalse(host.manager.canUndo)
        XCTAssertEqual(undoCount, 0)
    }

    func testHostNativeUndoRestoresOneGroupAndOnlyThenCallsBack() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        var undoCount = 0
        _ = try XCTUnwrap(replace(capability, snapshot: pre, undo: {
            XCTAssertTrue(host.manager.isUndoing)
            XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
            undoCount += 1
        }))
        XCTAssertEqual(undoCount, 0)
        XCTAssertTrue(host.manager.canUndo)
        host.manager.undo()
        XCTAssertEqual(undoCount, 1)
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        XCTAssertFalse(host.manager.canUndo)
        XCTAssertTrue(host.manager.canRedo)
        host.manager.redo()
        XCTAssertEqual(host.textView.string, "前😀飞翔。尾文")
        XCTAssertEqual(undoCount, 1)
        XCTAssertGreaterThan(try XCTUnwrap(capability.snapshot(for: range)).document.revision, 41)
    }

    func testHostDifferentLengthReplacementAndIndependentNativeUndoGroups() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        host.manager.beginUndoGrouping()
        XCTAssertTrue(host.textView.performValidatedReplacement(in: NSRange(location: 6, length: 2),
                                                                 with: NSAttributedString(string: "新文")))
        host.manager.endUndoGrouping()
        host.textView.setSelectedRange(NSRange(location: 6, length: 0))
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        var calls = 0
        let result = try XCTUnwrap(replace(capability, snapshot: pre, replacement: "飞翔。", undo: { calls += 1 }))
        XCTAssertEqual(host.textView.string, "前飞翔。新文")
        XCTAssertEqual(result.newRange, NSRange(location: 1, length: 3))
        XCTAssertEqual(result.postWrite.cursor.utf16Offset, 4)
        XCTAssertEqual(result.postWrite.document.suffixDigest, digest("新文"))
        host.manager.undo()
        XCTAssertEqual(host.textView.string, "前😀飞祥。新文")
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(host.manager.canUndo)
        host.manager.undo()
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        XCTAssertEqual(calls, 1)
    }

    func testHostSnapshotDigestAndCanonicalEquivalentExpectedTextCannotBypassCompare() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        let forged = LingxiL3HostSnapshot(session: pre.session, activation: pre.activation,
            document: LingxiL3DocumentAnchor(documentID: pre.document.documentID, revision: pre.document.revision,
                prefixDigest: digest("伪造"), suffixDigest: pre.document.suffixDigest), cursor: pre.cursor)
        XCTAssertNil(replace(capability, snapshot: forged))
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        host.textView.string = "Å。"
        host.textView.didChangeText()
        host.textView.setSelectedRange(NSRange(location: 2, length: 0))
        let r = NSRange(location: 0, length: 2)
        let snapshot = try XCTUnwrap(capability.snapshot(for: r))
        XCTAssertEqual("Å。", "Å。", "Swift String 相等不等于 UTF-16 完全一致")
        XCTAssertNil(capability.replaceOneSentence(range: r, expectedText: "Å。", replacementText: "啊。",
            expectedSnapshot: snapshot, transactionID: 12, nativeUndo: { XCTFail() }))
        XCTAssertTrue(host.textView.string.utf16.elementsEqual("Å。".utf16))
    }

    func testHostUnavailableDuringOpenUndoGroupDisabledRegistrationAndStorageReplacement() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        host.manager.beginUndoGrouping()
        XCTAssertFalse(capability.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(replace(capability, snapshot: pre))
        host.manager.endUndoGrouping()
        host.manager.disableUndoRegistration()
        XCTAssertFalse(capability.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(replace(capability, snapshot: pre))
        host.manager.enableUndoRegistration()
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        host.textView.layoutManager?.replaceTextStorage(NSTextStorage(string: host.textView.string))
        XCTAssertFalse(capability.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(capability.snapshot(for: range))
    }

    func testHostNativeEventGroupingAndRefusalPreservePriorUndoHistory() throws {
        let host = CooperatingTextHost(), capability = host.capability()
        host.manager.groupsByEvent = true
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        var calls = 0
        _ = try XCTUnwrap(replace(capability, snapshot: pre, undo: { calls += 1 }))
        XCTAssertTrue(host.manager.groupsByEvent)
        XCTAssertEqual(host.manager.groupingLevel, 0)
        host.manager.undo()
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        host.manager.redo()
        let afterRedo = try XCTUnwrap(capability.snapshot(for: range))
        host.rejectReplacement = true
        XCTAssertNil(replace(capability, snapshot: afterRedo, expected: "😀飞翔。", replacement: "😀飞详。"))
        XCTAssertEqual(host.textView.string, "前😀飞翔。尾文")
        XCTAssertEqual(capability.snapshot(for: range), afterRedo)
        XCTAssertTrue(host.manager.canUndo)
        XCTAssertTrue(host.manager.groupsByEvent)
        XCTAssertEqual(host.manager.groupingLevel, 0)
        host.manager.undo()
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
        XCTAssertEqual(calls, 1)
    }

    func testHostEveryDidChangeNotificationAdvancesInjectedRevision() throws {
        let host = CooperatingTextHost(), capability = host.capability(revision: 500)
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        host.textView.didChangeText()
        let first = try XCTUnwrap(capability.snapshot(for: range))
        host.textView.didChangeText()
        let second = try XCTUnwrap(capability.snapshot(for: range))
        XCTAssertEqual(first.document.revision, pre.document.revision + 1)
        XCTAssertEqual(second.document.revision, first.document.revision + 1)
        XCTAssertNil(replace(capability, snapshot: pre))
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
    }

    func testHostInvalidDocumentIdentityAndUnavailableUndoFailClosed() throws {
        let host = CooperatingTextHost()
        for id in [Data(), Data(repeating: 1, count: 31), Data(repeating: 0, count: 32)] {
            let capability = host.capability(documentID: id)
            XCTAssertFalse(capability.supportsAtomicReplacementAndNativeUndo)
            XCTAssertNil(capability.snapshot(for: range))
        }
        let capability = host.capability()
        let pre = try XCTUnwrap(capability.snapshot(for: range))
        host.textView.allowsUndo = false
        XCTAssertFalse(capability.supportsAtomicReplacementAndNativeUndo)
        XCTAssertNil(replace(capability, snapshot: pre))
        XCTAssertEqual(host.textView.string, "前😀飞祥。尾文")
    }
}
