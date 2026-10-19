import Foundation
import CryptoKit
import RustHostBridge

public enum AIL3CommitSource: UInt32, Sendable { case l1 = 1, l2Candidate = 2, association = 3 }
/// 原始宿主成功后事实；不含 ProducedSpanProof、不决定 sentence，不授予写入权限。
public struct AIL3CommitObservation: Sendable {
    public let owner: AIRequestStamp
    public let generation: UInt64
    public let sequence: UInt64
    public let source: AIL3CommitSource
    public let text: String
    public let range: NSRange
    public let l1UTF16Length: Int
    public let windowRange: NSRange
    public let windowText: String
    public let documentID: Data
    public let suffixText: String
    public let enterConfirmation: Bool

    public init(owner: AIRequestStamp, generation: UInt64, sequence: UInt64, source: AIL3CommitSource,
                text: String, range: NSRange, l1UTF16Length: Int, windowRange: NSRange,
                windowText: String, documentID: Data, suffixText: String, enterConfirmation: Bool) {
        self.owner = owner; self.generation = generation; self.sequence = sequence; self.source = source
        self.text = text; self.range = range; self.l1UTF16Length = l1UTF16Length
        self.windowRange = windowRange; self.windowText = windowText; self.documentID = documentID; self.suffixText = suffixText
        self.enterConfirmation = enterConfirmation
    }
    /// LXR1/132 v1，与旧 AtomicCommitReceipt/109 完全分离。
    public func encoded() throws -> Data {
        guard generation > 0, sequence > 0, documentID.count == 32,
              range.location >= 0, range.location != NSNotFound, range.length > 0,
              range.location <= Int.max - range.length, range.length == text.utf16.count,
              l1UTF16Length > 0, l1UTF16Length <= range.length,
              windowRange.location >= 0, windowRange.location != NSNotFound,
              windowRange.length == windowText.utf16.count,
              windowRange.location <= range.location,
              windowRange.location <= Int.max - windowRange.length,
              NSMaxRange(windowRange) == NSMaxRange(range),
              (source == .association ? l1UTF16Length < range.length : l1UTF16Length == range.length)
        else { throw AIHostBridgeError.invalidDisplayNavigation }
        var w = AIL2WireResultWriter()
        w.appendU32(1); w.appendU32(0x3152584c); w.appendU32(132)
        w.appendU64(owner.identity.session_id); w.appendU64(owner.identity.activation_token); w.appendU64(generation)
        w.appendU64(sequence); w.appendU64(sequence); w.appendU32(source.rawValue)
        try w.appendString(text, cap: 4096)
        w.appendU64(UInt64(range.location)); w.appendU64(UInt64(NSMaxRange(range)))
        w.appendU64(UInt64(range.location)); w.appendU64(UInt64(range.location + l1UTF16Length))
        w.appendU32(source == .association ? 1 : 0)
        if source == .association {
            w.appendU64(UInt64(range.location + l1UTF16Length)); w.appendU64(UInt64(NSMaxRange(range)))
        }
        let hash = Array(SHA256.hash(data: Data(windowText.utf8)))
        let prefix = (windowText as NSString).substring(to: range.location - windowRange.location)
        w.appendDigest(Array(documentID)); w.appendU64(sequence) // 宿主观察 epoch，不声称原生 document revision
        w.appendDigest(Array(SHA256.hash(data: Data(prefix.utf8))))
        w.appendDigest(Array(SHA256.hash(data: Data(suffixText.utf8))))
        w.appendDigest(Array(documentID)); w.appendU64(UInt64(NSMaxRange(range))); w.appendU32(1)
        w.appendDigest(Array(SHA256.hash(data: Data((windowText + suffixText).utf8))))
        w.appendU64(UInt64(windowRange.location)); w.appendU64(UInt64(NSMaxRange(windowRange)))
        try w.appendString(windowText, cap: 4096); w.appendDigest(hash)
        // 只读回读协议 revision，不是原子写 capability，不开启 L3 admission。
        w.appendU64(1); w.appendU32(enterConfirmation ? 1 : 0)
        return Data(w.bytes)
    }
}

extension RustAIHostBridge {
    @discardableResult public func observeProducedCommit(_ value: AIL3CommitObservation) throws -> OwnedAIBatch {
        try sendProducedSpanFact(owner: value.owner, kind: 70, body: value.encoded())
    }
    @discardableResult public func invalidateProducedSpans(owner: AIRequestStamp, reason: UInt32) throws -> OwnedAIBatch {
        guard (1...8).contains(reason) else { throw AIHostBridgeError.invalidDisplayNavigation }
        var w = AIL2WireResultWriter()
        w.appendU32(1); w.appendU32(0x3152584c); w.appendU32(133); w.appendU32(reason)
        return try sendProducedSpanFact(owner: owner, kind: 71, body: Data(w.bytes))
    }
}
