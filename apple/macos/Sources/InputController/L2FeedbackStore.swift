import AIHostBridge
import CandidatePanelController
import Foundation

struct L2FeedbackContext: Equatable {
    let activation: UInt64
    let clientToken: UInt64
    let sessionID: UInt64
    let clientIdentity: ObjectIdentifier
}

struct L2FeedbackPublication: Equatable {
    let requestID: UInt64
    let frameGeneration: UInt64
    let revision: UInt64
}

/// Preference identity survives publication/token replacement; token identity never does.
struct L2FeedbackEvidence: Hashable {
    let kind: UInt32
    let reading: [String]
}

struct L2FeedbackKey: Hashable {
    let input: String
    let text: String
    let kind: UInt32
    let reading: [String]
    var evidence: L2FeedbackEvidence { L2FeedbackEvidence(kind: kind, reading: reading) }
}

struct L2FeedbackCandidate: Equatable {
    let tokenID: UInt64
    let key: L2FeedbackKey
}

struct L2FeedbackBatch: Equatable {
    let context: L2FeedbackContext
    let publication: L2FeedbackPublication
    let candidates: [L2FeedbackCandidate]
}

struct L2FeedbackTicket: Equatable {
    let id: UInt64
    let batch: L2FeedbackBatch
    let selected: L2FeedbackCandidate?
}

struct L2FeedbackAcceptedSpan: Equatable {
    let context: L2FeedbackContext
    let key: L2FeedbackKey
    let range: AIUtf16Span
}

struct L2FeedbackCounter: Equatable {
    var accepted: UInt8 = 0
    var skipped: UInt8 = 0
    var corrected: UInt8 = 0
    var score: Int { Int(accepted) * 2 - Int(skipped) - Int(corrected) * 2 }
}

struct L2FeedbackStore {
    static let maxEntries = 64
    static let maxAcceptedSpans = 8
    private var counters: [L2FeedbackKey: L2FeedbackCounter] = [:]
    private var insertionOrder: [L2FeedbackKey] = []
    private var batch: L2FeedbackBatch?
    private var pending: L2FeedbackTicket?
    private var nextTicketID: UInt64 = 1
    private var acceptedSpans: [L2FeedbackAcceptedSpan] = []

    var count: Int { counters.count }

    mutating func reset() {
        counters.removeAll(keepingCapacity: true)
        insertionOrder.removeAll(keepingCapacity: true)
        clearBatch()
        pending = nil
        acceptedSpans.removeAll(keepingCapacity: true)
    }

    // apply() may hide a successfully committed publication before its receipt is ACKed.
    mutating func clearBatch() { batch = nil }

    mutating func install(_ value: L2FeedbackBatch) {
        batch = value.candidates.isEmpty ? nil : value
        pending = nil
    }

    /// Only permute equal reading/kind positions. Other evidence and stable ties keep order.
    func rank(_ supplements: [L2SupplementCandidate], candidates: [L2FeedbackCandidate]) -> [L2SupplementCandidate] {
        var result = supplements
        let classes = Dictionary(grouping: supplements.indices) { index in
            candidates.first(where: { $0.tokenID == supplements[index].tokenID })?.key.evidence
        }
        for indices in classes.values {
            let ordered = indices.sorted { lhs, rhs in
                guard let left = candidates.first(where: { $0.tokenID == supplements[lhs].tokenID }),
                      let right = candidates.first(where: { $0.tokenID == supplements[rhs].tokenID }),
                      left.key.kind == right.key.kind else { return lhs < rhs }
                let leftScore = counters[left.key]?.score ?? 0
                let rightScore = counters[right.key]?.score ?? 0
                return leftScore == rightScore ? lhs < rhs : leftScore > rightScore
            }
            for (destination, source) in zip(indices, ordered) { result[destination] = supplements[source] }
        }
        return result
    }

    mutating func prepareL2(candidate: L2FeedbackCandidate, context: L2FeedbackContext) -> L2FeedbackTicket? {
        prepare(selected: candidate, context: context, generation: nil)
    }

    mutating func prepareCompetingL1(context: L2FeedbackContext, generation: UInt64) -> L2FeedbackTicket? {
        prepare(selected: nil, context: context, generation: generation)
    }

    private mutating func prepare(selected: L2FeedbackCandidate?, context: L2FeedbackContext,
                                   generation: UInt64?) -> L2FeedbackTicket? {
        pending = nil
        guard let batch, batch.context == context,
              generation == nil || generation == batch.publication.frameGeneration,
              selected.map({ batch.candidates.contains($0) }) ?? true else { return nil }
        let ticket = L2FeedbackTicket(id: nextTicketID, batch: batch, selected: selected)
        nextTicketID &+= 1
        pending = ticket
        return ticket
    }

    mutating func acknowledge(_ ticket: L2FeedbackTicket, context: L2FeedbackContext,
                              frameGeneration: UInt64, receipt: OwnCommitReceipt) -> Bool {
        defer { if pending == ticket { pending = nil } }
        guard pending == ticket, ticket.batch.context == context,
              frameGeneration >= ticket.batch.publication.frameGeneration,
              receipt.range.length == UInt64(receipt.text.utf16.count), !receipt.text.isEmpty,
              ticket.selected.map({ receipt.text.hasSuffix($0.key.text) }) ?? true else { return false }
        ticket.batch.candidates.forEach { candidate in
            increment(candidate.key, outcome: candidate == ticket.selected ? .accepted : .skipped)
        }
        batch = nil
        if let selected = ticket.selected {
            let length = UInt64(selected.key.text.utf16.count)
            acceptedSpans.append(L2FeedbackAcceptedSpan(context: context, key: selected.key,
                range: AIUtf16Span(location: receipt.range.location + receipt.range.length - length, length: length)))
            if acceptedSpans.count > Self.maxAcceptedSpans {
                acceptedSpans.removeFirst(acceptedSpans.count - Self.maxAcceptedSpans)
            }
        }
        return true
    }

    mutating func cancel(_ ticket: L2FeedbackTicket?) {
        if pending == ticket { pending = nil }
    }

    func activeSpan(for context: L2FeedbackContext, selection: NSRange? = nil) -> L2FeedbackAcceptedSpan? {
        acceptedSpans.last { span in
            guard span.context == context else { return false }
            guard let selection else { return true }
            let end = Int(span.range.location + span.range.length)
            return selection.length == 0 ? selection.location == end
                : selection.location >= Int(span.range.location) && NSMaxRange(selection) <= end
        }
    }

    func isTracking(_ span: L2FeedbackAcceptedSpan) -> Bool { acceptedSpans.contains(span) }

    /// Caller proves the explicit edit and both readbacks; remove once to prevent repeats.
    mutating func corrected(_ span: L2FeedbackAcceptedSpan) {
        guard let index = acceptedSpans.firstIndex(of: span) else { return }
        increment(span.key, outcome: .corrected)
        acceptedSpans.remove(at: index)
    }

    func counter(for key: L2FeedbackKey) -> L2FeedbackCounter { counters[key] ?? L2FeedbackCounter() }

    private enum Outcome { case accepted, skipped, corrected }
    private mutating func increment(_ key: L2FeedbackKey, outcome: Outcome) {
        if counters[key] == nil {
            if insertionOrder.count == Self.maxEntries {
                counters.removeValue(forKey: insertionOrder.removeFirst())
            }
            insertionOrder.append(key)
        }
        var value = counters[key] ?? L2FeedbackCounter()
        switch outcome {
        case .accepted: value.accepted = value.accepted == .max ? .max : value.accepted + 1
        case .skipped: value.skipped = value.skipped == .max ? .max : value.skipped + 1
        case .corrected: value.corrected = value.corrected == .max ? .max : value.corrected + 1
        }
        counters[key] = value
    }
}
