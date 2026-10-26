import Foundation
import HostSupport

// Task 6 的宿主能力接缝；不是 provider API，也不构造 Rust ledger proof。
// LXR1 122–128 尚未接通，故这些值只在模块内部使用，不向 provider 暴露构造入口。
struct L3DocumentAnchor: Equatable {
    let documentID: Data
    let revision: UInt64
    // host-only SHA256 锚点，原样透传；不是 frozen wire/binding digest。
    let prefixDigest: Data
    let suffixDigest: Data
}
struct L3CursorAnchor: Equatable {
    let documentID: Data
    let utf16Offset: Int
    let selectionEmpty: Bool
    // host-only SHA256 锚点，原样透传；不是 frozen wire/binding digest。
    let surroundingDigest: Data
}
struct L3HostSnapshot: Equatable {
    let session: UInt64
    let activation: UInt64
    let document: L3DocumentAnchor
    let cursor: L3CursorAnchor
}
struct L3AutoAdmission: Equatable {
    var masterEnabled = false
    var autoSentenceEnabled = false
    var independentConsent = false
    var providerScopeMatches = false
    var safeTarget = false
    var exactTextAllowed = false
    var iosKeyboardV1 = false
    var configRevision: UInt64 = 0
    var privacyRevision: UInt64 = 0
    var capabilityRevision: UInt64 = 0
    var allowed: Bool {
        masterEnabled && autoSentenceEnabled && independentConsent && providerScopeMatches
            && safeTarget && exactTextAllowed && !iosKeyboardV1
            && configRevision > 0 && privacyRevision > 0 && capabilityRevision > 0
    }
}
/// 必须来自 Rust validated effect；Swift 不提供 sentence/range 推断算法。
struct AtomicReplaceRequest {
    let sourceSentenceID: UInt64
    let transactionID: UInt64
    let correctionGeneration: UInt64
    let range: NSRange
    let expectedText: String
    /// Rust frozen schema v1 UTF-8 binding fingerprint（不是 host-only SHA256）。
    let expectedDigest: Data
    let replacementText: String
    let preWrite: L3HostSnapshot
    let configRevision: UInt64
    let privacyRevision: UInt64
    let capabilityRevision: UInt64
}
struct AtomicReplaceReceipt {
    let sourceSentenceID: UInt64
    let transactionID: UInt64
    let correctionGeneration: UInt64
    let hostSucceeded: Bool
    let oldRange: NSRange
    let newRange: NSRange?
    let oldText: String
    let newText: String
    /// Rust frozen schema v1 UTF-8 binding fingerprint；失败时 newDigest 可为空。
    let oldDigest: Data
    let newDigest: Data
    let preWrite: L3HostSnapshot?
    let postWrite: L3HostSnapshot?
}
enum AtomicReplaceCapability: Equatable {
    case unavailable
    case exactUTF16NativeUndo(revision: UInt64)
}
struct L3AtomicWriteConfirmation {
    let newRange: NSRange
    let postWrite: L3HostSnapshot
}
/// 只有提供“失败不写入 + 一次 compare/replace + 成功回执 + 独立原生 undo group”的客户端才能实现。
/// 不提供以 `insertText` 的 Void 返回值冒充成功的通用 IMK fallback。
@MainActor
protocol L3AtomicTextClient: AnyObject {
    var supportsAtomicReplacementAndNativeUndo: Bool { get }
    func l3Snapshot(for range: NSRange) -> L3HostSnapshot?
    func attributedSubstring(from range: NSRange) -> NSAttributedString?
    /// 同步原子操作：必须在写入端再次检查 expectedSnapshot/text；失败返回 nil 且零 mutation。
    /// 只注册独立 undo group 的 callback，不调用目标应用的任意 undo 栈项。
    func replaceOneAtomicSentence(range: NSRange, expectedText: String, replacementText: String,
        expectedSnapshot: L3HostSnapshot, transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void) -> L3AtomicWriteConfirmation?
}
// 公开 cooperating-host capability ↔ 内部类型的 1:1 映射（字段布局完全一致，仅可见性不同）。
extension L3DocumentAnchor {
    init(_ value: LingxiL3DocumentAnchor) {
        self.init(documentID: value.documentID, revision: value.revision,
                  prefixDigest: value.prefixDigest, suffixDigest: value.suffixDigest)
    }
}
extension LingxiL3DocumentAnchor {
    init(_ value: L3DocumentAnchor) {
        self.init(documentID: value.documentID, revision: value.revision,
                  prefixDigest: value.prefixDigest, suffixDigest: value.suffixDigest)
    }
}
extension L3CursorAnchor {
    init(_ value: LingxiL3CursorAnchor) {
        self.init(documentID: value.documentID, utf16Offset: value.utf16Offset,
                  selectionEmpty: value.selectionEmpty, surroundingDigest: value.surroundingDigest)
    }
}
extension LingxiL3CursorAnchor {
    init(_ value: L3CursorAnchor) {
        self.init(documentID: value.documentID, utf16Offset: value.utf16Offset,
                  selectionEmpty: value.selectionEmpty, surroundingDigest: value.surroundingDigest)
    }
}
extension L3HostSnapshot {
    init(_ value: LingxiL3HostSnapshot) {
        self.init(session: value.session, activation: value.activation,
                  document: L3DocumentAnchor(value.document), cursor: L3CursorAnchor(value.cursor))
    }
}
extension LingxiL3HostSnapshot {
    init(_ value: L3HostSnapshot) {
        self.init(session: value.session, activation: value.activation,
                  document: LingxiL3DocumentAnchor(value.document), cursor: LingxiL3CursorAnchor(value.cursor))
    }
}

/// 公开 cooperating-host capability → 内部 `L3AtomicTextClient` 的 1:1 适配器。
/// 不引入任何伪造或 fallback；能力不足（方法返回 nil）即 fail-closed。
@MainActor
final class LingxiL3HostCapabilityAdapter: L3AtomicTextClient {
    let capability: any LingxiL3HostCapability

    init(_ capability: any LingxiL3HostCapability) {
        self.capability = capability
    }

    var supportsAtomicReplacementAndNativeUndo: Bool {
        capability.supportsAtomicReplacementAndNativeUndo
    }

    func l3Snapshot(for range: NSRange) -> L3HostSnapshot? {
        capability.snapshot(for: range).map(L3HostSnapshot.init(_:))
    }

    func attributedSubstring(from range: NSRange) -> NSAttributedString? {
        guard let text = capability.exactText(in: range), text.utf16.count == range.length else { return nil }
        return NSAttributedString(string: text)
    }

    func replaceOneAtomicSentence(range: NSRange, expectedText: String, replacementText: String,
        expectedSnapshot: L3HostSnapshot, transactionID: UInt64,
        nativeUndo: @escaping @MainActor () -> Void) -> L3AtomicWriteConfirmation? {
        guard let confirmation = capability.replaceOneSentence(range: range,
            expectedText: expectedText, replacementText: replacementText,
            expectedSnapshot: LingxiL3HostSnapshot(expectedSnapshot), transactionID: transactionID,
            nativeUndo: nativeUndo) else { return nil }
        return L3AtomicWriteConfirmation(newRange: confirmation.newRange,
            postWrite: L3HostSnapshot(confirmation.postWrite))
    }
}

/// MainActor 的读回与写入必须在同一同步段，不读全文、不使用 AX、不建立调度/ledger。
@MainActor
struct L3AtomicHostAdapter {
    let admission: @MainActor () -> L3AutoAdmission

    static func bindingDigest(_ text: String) -> Data? { L3WireBindingDigestV1.digestUTF8(text) }

    func probeAtomicReplaceExactUTF16Range(_ request: AtomicReplaceRequest, client: Any)
        -> AtomicReplaceCapability {
        guard let client = client as? any L3AtomicTextClient,
              readback(request, client: client) != nil else { return .unavailable }
        return .exactUTF16NativeUndo(revision: request.capabilityRevision)
    }

    func atomicReplaceExactUTF16Range(_ request: AtomicReplaceRequest, client: Any,
        onNativeUndo: @escaping @MainActor (UInt64) -> Void) -> AtomicReplaceReceipt {
        func failed() -> AtomicReplaceReceipt {
            receipt(request, succeeded: false, pre: nil, confirmation: nil)
        }
        guard let client = client as? any L3AtomicTextClient,
              let pre = readback(request, client: client) else { return failed() }
        // readback 内再次核对全部授权/能力；此同步调用期间不存在 await 窗口。
        guard let confirmation = client.replaceOneAtomicSentence(range: request.range,
            expectedText: request.expectedText, replacementText: request.replacementText,
            expectedSnapshot: pre, transactionID: request.transactionID,
            nativeUndo: { onNativeUndo(request.transactionID) }) else { return failed() }
        // 回执的最终权威是 Rust mark_replaced；宿主从未用 provider 文本自行颁发权限。
        return receipt(request, succeeded: true, pre: pre, confirmation: confirmation)
    }

    private func readback(_ r: AtomicReplaceRequest, client: any L3AtomicTextClient) -> L3HostSnapshot? {
        let gate = admission()
        guard gate.allowed, client.supportsAtomicReplacementAndNativeUndo,
              gate.configRevision == r.configRevision, gate.privacyRevision == r.privacyRevision,
              gate.capabilityRevision == r.capabilityRevision,
              r.sourceSentenceID > 0, r.transactionID > 0, r.correctionGeneration > 0,
              r.range.location >= 0, r.range.location != NSNotFound, r.range.length > 0,
              r.range.location <= Int.max - r.range.length,
              r.range.length == r.expectedText.utf16.count,
              r.expectedText.utf16.count == r.replacementText.utf16.count,
              r.expectedText != r.replacementText,
              Self.bindingDigest(r.expectedText) == r.expectedDigest,
              Self.bindingDigest(r.replacementText) != nil,
              r.preWrite.session > 0, r.preWrite.activation > 0,
              r.preWrite.cursor.selectionEmpty, r.preWrite.cursor.utf16Offset >= NSMaxRange(r.range),
              valid(r.preWrite),
              client.l3Snapshot(for: r.range) == r.preWrite,
              let exact = client.attributedSubstring(from: r.range),
              exact.length == r.range.length,
              exact.string.utf8.elementsEqual(r.expectedText.utf8),
              Self.bindingDigest(exact.string) == r.expectedDigest,
              client.l3Snapshot(for: r.range) == r.preWrite,
              admission() == gate else { return nil }
        return r.preWrite
    }

    private func valid(_ s: L3HostSnapshot) -> Bool {
        let values = [s.document.documentID, s.document.prefixDigest, s.document.suffixDigest,
                      s.cursor.surroundingDigest]
        return s.cursor.documentID == s.document.documentID
            && values.allSatisfy { $0.count == 32 && $0.contains(where: { $0 != 0 }) }
    }

    private func receipt(_ r: AtomicReplaceRequest, succeeded: Bool, pre: L3HostSnapshot?,
                         confirmation: L3AtomicWriteConfirmation?) -> AtomicReplaceReceipt {
        AtomicReplaceReceipt(sourceSentenceID: r.sourceSentenceID, transactionID: r.transactionID,
            correctionGeneration: r.correctionGeneration, hostSucceeded: succeeded, oldRange: r.range,
            newRange: confirmation?.newRange, oldText: r.expectedText, newText: r.replacementText,
            oldDigest: r.expectedDigest, newDigest: Self.bindingDigest(r.replacementText) ?? Data(),
            preWrite: pre, postWrite: confirmation?.postWrite)
    }
}
