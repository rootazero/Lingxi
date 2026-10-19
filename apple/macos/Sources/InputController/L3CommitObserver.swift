import Foundation
import AIHostBridge
import InputMethodKit

/// 只读能力与 atomic/undo 能力分离。IMK 可以精确回读，但不能因此获得替换权限。
protocol L3CommitReadbackClient {
    func selectedRange() -> NSRange
    func markedRange() -> NSRange
    func documentLength() -> Int
    func exactAttributedSubstring(_ range: NSRange) -> NSAttributedString?
    /// 仅真实宿主可提供；session/client token 或本地序号不得伪装成文档事实。
    func verifiedDocumentFacts() -> (documentID: Data, revision: UInt64)?
}
struct IMKProducedSpanReadback: L3CommitReadbackClient {
    let client: any IMKTextInput
    func selectedRange() -> NSRange { client.selectedRange() }
    func markedRange() -> NSRange { client.markedRange() }
    func documentLength() -> Int { Int(client.length()) }
    func exactAttributedSubstring(_ range: NSRange) -> NSAttributedString? { client.attributedSubstring(from: range) }
    func verifiedDocumentFacts() -> (documentID: Data, revision: UInt64)? { nil }
}

/// 只有序号和传输闭包，无 spans/sentences/proofs、无 timer/provider/scheduler。
@MainActor
final class L3CommitObserver {
    typealias Send = (AIL3CommitObservation) throws -> Void
    let owner: () -> AIRequestStamp?
    let send: Send
    let invalidateRust: (AIRequestStamp, UInt32) throws -> Void
    private var sequence: UInt64 = 0

    init(owner: @escaping () -> AIRequestStamp?, send: @escaping Send,
         invalidate: @escaping (AIRequestStamp, UInt32) throws -> Void) {
        self.owner = owner; self.send = send; self.invalidateRust = invalidate
    }
    convenience init(bridge: RustAIHostBridge, owner: @escaping () -> AIRequestStamp?,
                     route: @escaping (OwnedAIBatch) -> Void) {
        self.init(owner: owner, send: { route(try bridge.observeProducedCommit($0)) },
                  invalidate: { route(try bridge.invalidateProducedSpans(owner: $0, reason: $1)) })
    }
    func invalidate(reason: UInt32) {
        guard let owner = owner() else { return }
        try? invalidateRust(owner, reason)
    }
    nonisolated static func insertionStart(_ client: any L3CommitReadbackClient) -> Int? {
        let marked = client.markedRange()
        if marked.location != NSNotFound, marked.length > 0,
           marked.location >= 0, marked.location <= Int.max - marked.length { return marked.location }
        let selected = client.selectedRange()
        guard selected.location != NSNotFound, selected.location >= 0, selected.length == 0 else { return nil }
        return selected.location
    }
    /// 只能在真实 insert/Association atomic receipt 成功后调用。先验起点、后验光标与精确文本均须匹配。
    func committed(_ receipt: OwnCommitReceipt?, expectedStart: Int?, generation: UInt64,
                   source: AIL3CommitSource = .l1, l1UTF16Length: Int? = nil,
                   enter: Bool = false, secure: Bool, client: any L3CommitReadbackClient) {
        guard !secure, let receipt, let expectedStart, expectedStart >= 0, let owner = owner(),
              generation > 0, receipt.range.location == UInt64(expectedStart),
              receipt.range.location <= UInt64(Int.max), receipt.range.length <= UInt64(Int.max),
              receipt.range.location <= UInt64(Int.max) - receipt.range.length,
              sequence < UInt64.max else { invalidate(reason: 1); return }
        let range = NSRange(location: Int(receipt.range.location), length: Int(receipt.range.length))
        let post = client.selectedRange()
        guard post == NSRange(location: NSMaxRange(range), length: 0),
              let exact = client.exactAttributedSubstring(range), exact.length == range.length,
              exact.string == receipt.text else { invalidate(reason: 1); return }
        let length = client.documentLength()
        guard length >= NSMaxRange(range), length != NSNotFound else { invalidate(reason: 1); return }
        let suffixRange = NSRange(location: NSMaxRange(range), length: min(64, length - NSMaxRange(range)))
        let suffix: String
        if suffixRange.length == 0 { suffix = "" }
        else {
            guard let read = client.exactAttributedSubstring(suffixRange), read.length == suffixRange.length else { invalidate(reason: 1); return }
            suffix = read.string
        }
        var windowRange = NSRange(location: max(0, NSMaxRange(range) - 512), length: min(NSMaxRange(range), 512))
        guard let raw = client.exactAttributedSubstring(windowRange), raw.length == windowRange.length,
              client.selectedRange() == post, client.documentLength() == length else { invalidate(reason: 1); return }
        var text = raw.string
        // 窗口不跨控制字符；不是 Swift sentence/ownership 推断。跨界 commit 不记账。
        if let lastControl = text.unicodeScalars.lastIndex(where: { CharacterSet.controlCharacters.contains($0) }) {
            let suffix = String(text.unicodeScalars[text.unicodeScalars.index(after: lastControl)...])
            windowRange.location += text.utf16.count - suffix.utf16.count
            windowRange.length = suffix.utf16.count
            text = suffix
        }
        guard windowRange.location <= range.location, !text.isEmpty,
              text.utf8.count <= 2048 else { invalidate(reason: 1); return }
        guard let facts = client.verifiedDocumentFacts(), facts.documentID.count == 32, facts.revision > 0 else {
            invalidate(reason: 1)
            return
        }
        sequence += 1
        let observation = AIL3CommitObservation(owner: owner, generation: generation, sequence: sequence,
            source: source, text: receipt.text, range: range, l1UTF16Length: l1UTF16Length ?? range.length,
            windowRange: windowRange, windowText: text, documentID: facts.documentID, suffixText: suffix, enterConfirmation: enter)
        do { try send(observation) } catch { invalidate(reason: 1) }
    }
}

/// IMKTextInput 没有 compare/replace 成功回执或宿主独立 undo-group 注册接口。
/// insertText 返回 Void，replacementRange 在不支持 TSMDocumentAccess 时可能被忽略。
/// 不探测 AX，不尝试写入，不把只读成功、自己的 UndoManager 或测试 mock 当成能力证明。
enum IMKL3AtomicCapabilityProbe {
    static let blockingReason = "IMKTextInput lacks atomic success/failure and host native undo-group acknowledgement"
    static func probe(client: (any IMKTextInput)?) -> AtomicReplaceCapability { .unavailable }
}
