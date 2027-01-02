public struct IOSPreeditSegment: Equatable, Sendable {
    public enum Kind: UInt32, Sendable {
        case committed = 0
        case pending = 1
        case raw = 2
    }

    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

/// A tap must retain all three fields until the session validates it.
public struct IOSCandidateIdentity: Equatable, Sendable {
    public let sessionID: UInt64
    public let generation: UInt64
    public let absoluteIndex: UInt32

    public init(sessionID: UInt64, generation: UInt64, absoluteIndex: UInt32) {
        self.sessionID = sessionID
        self.generation = generation
        self.absoluteIndex = absoluteIndex
    }
}

public struct IOSCandidate: Equatable, Sendable {
    public enum Kind: UInt32, Sendable {
        case sentence = 0
        case word = 1
        case char = 2
        case raw = 3
        case completion = 4
        case emoji = 5
        case personalExpression = 6
    }

    public enum Source: UInt32, Sendable {
        case `static` = 0
        case owned = 1
    }

    public let text: String
    public let keySpan: UInt32
    public let kind: Kind
    public let source: Source
    public let flags: UInt32
    public let identity: IOSCandidateIdentity
    public let auxiliaryCode: String?
    public var displayText: String { auxiliaryCode.map { text + " [" + $0 + "]" } ?? text }
    public var absoluteIndex: UInt32 { identity.absoluteIndex }
    public var isEmoji: Bool { kind == .emoji }

    public init(
        text: String, keySpan: UInt32, kind: Kind, source: Source, flags: UInt32,
        identity: IOSCandidateIdentity, auxiliaryCode: String? = nil
    ) {
        self.text = text
        self.keySpan = keySpan
        self.kind = kind
        self.source = source
        self.flags = flags
        self.identity = identity
        self.auxiliaryCode = auxiliaryCode
    }
}

public struct IOSPinyinChoice: Equatable, Sendable {
    public let text: String
    public let keySpan: UInt32
    public let generation: UInt64
    public let sessionID: UInt64
    public let stableID: UInt64

    public init(text: String, keySpan: UInt32, generation: UInt64, sessionID: UInt64, stableID: UInt64) {
        self.text = text
        self.keySpan = keySpan
        self.generation = generation
        self.sessionID = sessionID
        self.stableID = stableID
    }
}

public struct IOSFrame: Equatable, Sendable {
    public let generation: UInt64
    public let sessionID: UInt64
    public let preedit: [IOSPreeditSegment]
    public let candidates: [IOSCandidate]
    public let pinyinChoices: [IOSPinyinChoice]
    public let windowStart: UInt32
    public let highlight: UInt32
    public let displayPinyin: String?
    /// The only text to commit. Never derive a commit from displayPinyin.
    public let commit: String?
    public let selectionToken: UInt64
    public let hasMore: Bool
    public let truncated: Bool
    public let persistHint: UInt32
    public let error: IOSFrameError?
    public let auxiliary: IOSAuxiliaryState

    public var markedText: String {
        displayPinyin ?? preedit.filter { $0.kind != .committed }.map(\.text).joined()
    }

    public var panelEchoText: String {
        let base = displayPinyin.map { value in
            preedit.filter { $0.kind == .committed }.map(\.text).joined() + value
        } ?? preedit.map(\.text).joined()
        return base + auxiliary.displaySegment
    }

    /// Whether a typed auxiliary code leaves no candidate, which the candidate strip says.
    public var matchesNothing: Bool {
        candidates.isEmpty && auxiliary.active && !auxiliary.code.isEmpty
    }

    public var highlightedRow: Int? {
        guard highlight >= windowStart else { return nil }
        let relative = Int(highlight - windowStart)
        return relative < candidates.count ? relative : nil
    }

    public init(
        generation: UInt64, sessionID: UInt64,
        preedit: [IOSPreeditSegment], candidates: [IOSCandidate],
        pinyinChoices: [IOSPinyinChoice] = [],
        windowStart: UInt32 = 0, highlight: UInt32 = 0, displayPinyin: String? = nil,
        commit: String?, selectionToken: UInt64 = 0, hasMore: Bool, truncated: Bool, persistHint: UInt32,
        error: IOSFrameError?, auxiliary: IOSAuxiliaryState = IOSAuxiliaryState()
    ) {
        self.generation = generation
        self.sessionID = sessionID
        self.preedit = preedit
        self.candidates = candidates
        self.pinyinChoices = pinyinChoices
        self.windowStart = windowStart
        self.highlight = highlight
        self.displayPinyin = displayPinyin
        self.commit = commit
        self.selectionToken = selectionToken
        self.hasMore = hasMore
        self.truncated = truncated
        self.persistHint = persistHint
        self.error = error
        self.auxiliary = auxiliary
    }

    /// Called only after the frame bytes and the display getter bytes have been copied.
    public func withDisplayPinyin(_ value: String) -> IOSFrame {
        IOSFrame(
            generation: generation, sessionID: sessionID, preedit: preedit, candidates: candidates,
            pinyinChoices: pinyinChoices,
            windowStart: windowStart, highlight: highlight, displayPinyin: value,
            commit: commit, selectionToken: selectionToken, hasMore: hasMore, truncated: truncated, persistHint: persistHint, error: error,
            auxiliary: auxiliary
        )
    }

    public func withAuxiliary(_ state: IOSAuxiliaryState, annotations: [String]) -> IOSFrame {
        IOSFrame(
            generation: generation, sessionID: sessionID, preedit: preedit,
            candidates: zip(candidates, annotations).map { candidate, code in
                IOSCandidate(text: candidate.text, keySpan: candidate.keySpan, kind: candidate.kind,
                    source: candidate.source, flags: candidate.flags, identity: candidate.identity,
                    auxiliaryCode: code.isEmpty ? nil : code)
            },
            pinyinChoices: pinyinChoices,
            windowStart: windowStart, highlight: highlight, displayPinyin: displayPinyin,
            commit: commit, selectionToken: selectionToken, hasMore: hasMore, truncated: truncated, persistHint: persistHint, error: error,
            auxiliary: state
        )
    }
}
