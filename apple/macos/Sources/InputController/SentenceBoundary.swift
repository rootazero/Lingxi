import Foundation

/// Swift 只分类已成功写入的文字；去重、合句、generation 与自产证明由 Rust ledger 负责。
enum SentenceBoundaryKind: Equatable { case period, question, exclamation, enter }
enum SentenceBoundarySource: Equatable { case committedCharacter(Character), enterConfirmation }
struct SentenceBoundary: Equatable {
    let boundaryID: UInt64
    let kind: SentenceBoundaryKind
    let source: SentenceBoundarySource
    let commitID: UInt64
    let sessionID: UInt64
    let activationID: UInt64
    let generation: UInt64
    let documentAnchor: L3DocumentAnchor
    let cursorAnchor: L3CursorAnchor
    let rawASCIIContext: String
}
struct L3SuccessfulCommitReceipt {
    let hostSucceeded: Bool
    let commitID: UInt64
    let generation: UInt64
    let text: String
    /// 成功 commit 的 Rust v1 wire/binding fingerprint，不是 host-only SHA256。
    let digest: Data
    let snapshot: L3HostSnapshot
}
enum SentenceBoundaryClassifier {
    /// 与 Rust 纯分类器相同的保守规则：看不到点号右侧时也不提前纠正 `v1.` / `host.`。
    static func classify(_ character: Character, rawASCIIContext: String) -> SentenceBoundaryKind? {
        switch character {
        case "。": return .period
        case "？", "?": return .question
        case "！", "!": return .exclamation
        case "\r", "\n", "\r\n": return .enter
        case ".":
            let internalDot = rawASCIIContext.split(whereSeparator: { $0.isWhitespace }).contains { token in
                token.contains("://") || (token.contains(".") && token.utf8.contains { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                })
            }
            return internalDot ? nil : .period
        default: return nil
        }
    }
    /// 从 receipt 的实际文本取末尾标点，因此直接宿主写入的中文标点也被识别。
    /// 不接收 keyDown/.char 的推测；失败、空回执或 passthrough 绝不发句界。
    @MainActor
    static func afterSuccessfulCommit(_ receipt: L3SuccessfulCommitReceipt, boundaryID: UInt64,
                                      rawASCIIContext: String, enterCompleted: Bool = false) -> SentenceBoundary? {
        guard receipt.hostSucceeded, receipt.commitID > 0, boundaryID > 0, receipt.generation > 0,
              receipt.snapshot.session > 0, receipt.snapshot.activation > 0,
              L3AtomicHostAdapter.bindingDigest(receipt.text) == receipt.digest,
              let last = receipt.text.last,
              let kind = enterCompleted ? .enter : classify(last, rawASCIIContext: rawASCIIContext)
        else { return nil }
        // Enter 确认 composition 不一定把换行写入文档，不能把换行塞进 canonical sentence。
        return SentenceBoundary(boundaryID: boundaryID, kind: kind,
            source: enterCompleted ? .enterConfirmation : .committedCharacter(last), commitID: receipt.commitID,
            sessionID: receipt.snapshot.session, activationID: receipt.snapshot.activation,
            generation: receipt.generation, documentAnchor: receipt.snapshot.document,
            cursorAnchor: receipt.snapshot.cursor, rawASCIIContext: rawASCIIContext)
    }
}
