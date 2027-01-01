import LingxiIOSShared

/// Display identity is not an L1 index. All authority is captured at publication time.
public enum IOSCandidateTarget: Equatable, Sendable {
    case l1(IOSCandidateIdentity)
    case l2(tokenID: UInt64, generation: UInt64)
    case promotion(stableID: UInt64, displayRevision: UInt64, generation: UInt64)
}

public struct IOSCandidatePresentation: Equatable, Sendable {
    public let text: String
    public let target: IOSCandidateTarget
    public let isAI: Bool
    public let isEmoji: Bool
    public var identity: IOSCandidateIdentity? {
        if case .l1(let identity) = target { identity } else { nil }
    }
    public var absoluteIndex: UInt32? { identity?.absoluteIndex }
    public init(text: String, target: IOSCandidateTarget, isAI: Bool = false, isEmoji: Bool = false) {
        self.text = text
        self.target = target
        self.isAI = isAI
        self.isEmoji = isEmoji
    }
    public static func localItems(in frame: IOSFrame) -> [Self] {
        frame.candidates.map(Self.init)
    }

    public init(_ candidate: IOSCandidate) {
        self.init(text: candidate.displayText, target: .l1(candidate.identity), isEmoji: candidate.isEmoji)
    }
}
