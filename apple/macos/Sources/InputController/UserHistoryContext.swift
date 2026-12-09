import AIHostBridge
import Foundation
import HostSupport

/// A bounded chain of contiguous, byte-verified commits owned by the current IMK target.
struct UserHistoryContext {
    static let maxSegments = 8
    static let maxTotalBytes = 512
    static let maxSegmentBytes = maxTotalBytes
    static let ttlMilliseconds: UInt64 = 300_000

    struct Target: Equatable {
        let session: UInt64
        let activation: UInt64
        let client: UInt64
    }

    private struct Entry {
        let id: UInt64
        let receipt: OwnCommitReceipt
        let timestamp: UInt64
        let startsSentence: Bool
        let endsSentence: Bool
    }

    private var target: Target?
    private var entries: [Entry] = []
    private var nextID: UInt64 = 1
    private var closedReceipt: OwnCommitReceipt?
    private(set) var revoked = false

    var isEmpty: Bool { entries.isEmpty }
    var entryCount: Int { entries.count }
    var segmentTexts: [String] { entries.map { $0.receipt.text } }
    var expiresAt: UInt64? { entries.first.map { $0.timestamp + Self.ttlMilliseconds } }

    var evidence: OwnCommitReceipt? { Self.join(entries[...]) }

    mutating func bind(target: Target) {
        guard self.target != target else { return }
        self.target = target
        clear()
    }

    mutating func clear() {
        entries.removeAll()
        closedReceipt = nil
    }

    mutating func breakChain() { clear() }

    @discardableResult
    mutating func accept(_ receipt: OwnCommitReceipt, now: UInt64) -> Bool {
        expire(now: now)
        revoked = false
        if entries.contains(where: { $0.receipt == receipt }) { return false }
        if let tail = entries.last?.receipt.range, tail.location + tail.length != receipt.range.location {
            revoked = true
            clear()
        }
        let text = receipt.text
        guard text.utf8.count <= Self.maxSegmentBytes,
              InputPrivacyPolicy.sensitiveKinds(in: text).isEmpty,
              InputPrivacyPolicy.sensitiveKinds(in: segmentTexts.joined() + text).isEmpty,
              Self.isAdmissible(text) else {
            revoked = true
            clear()
            return false
        }

        let end = text.last.flatMap {
            SentenceBoundaryClassifier.classify($0, rawASCIIContext: String(text.dropLast()))
        } != nil
        entries.append(Entry(id: nextID, receipt: receipt, timestamp: now,
                             startsSentence: entries.last?.endsSentence ?? true, endsSentence: end))
        nextID &+= 1
        var bytes = entries.reduce(0) { $0 + $1.receipt.text.utf8.count }
        while bytes > Self.maxTotalBytes {
            bytes -= entries.removeFirst().receipt.text.utf8.count
        }
        if end, let start = entries.lastIndex(where: \.startsSentence) {
            closedReceipt = Self.join(entries[start...])
        }
        return true
    }

    mutating func takeClosedReceipt() -> OwnCommitReceipt? {
        defer { closedReceipt = nil }
        return closedReceipt
    }

    func snapshot(mode: L2ProviderMode) -> AIContextRecord {
        if mode == .local {
            return AIContextRecord(segments: entries.suffix(Self.maxSegments).map {
                AIContextSegment(segment_id: $0.id, text: $0.receipt.text)
            })
        }
        var segments: [AIContextSegment] = []
        var start: Int?
        for index in entries.indices {
            if entries[index].startsSentence { start = index }
            if entries[index].endsSentence || index == entries.count - 1 {
                guard let first = start else { continue }
                segments.append(AIContextSegment(segment_id: entries[first].id,
                    text: entries[first...index].map { $0.receipt.text }.joined()))
                start = nil
            }
        }
        return AIContextRecord(segments: Array(segments.suffix(Self.maxSegments)))
    }

    mutating func expire(now: UInt64) {
        guard let expiresAt, now >= expiresAt else { return }
        entries.removeAll { now >= $0.timestamp + Self.ttlMilliseconds }
        closedReceipt = nil
    }

    private static func join(_ entries: ArraySlice<Entry>) -> OwnCommitReceipt? {
        guard let first = entries.first, let last = entries.last else { return nil }
        let start = first.receipt.range.location
        let end = last.receipt.range.location + last.receipt.range.length
        return OwnCommitReceipt(text: entries.map { $0.receipt.text }.joined(),
                                range: AIUtf16Span(location: start, length: end - start))
    }

    private static func isAdmissible(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF,
                 0x20000...0x2A6DF, 0x2A700...0x2EBEF:
                return true
            default:
                return scalar == " " || punctuation.contains(scalar)
            }
        }
    }

    private static let punctuation = Set("，。？！、；：‘’“”（）《》〈〉【】「」『』…—～·,.?!;:()[]".unicodeScalars)
}
