/// Action intent is host-owned metadata, never a candidate/provider field.
public enum SelectionIntent: UInt32, Equatable, Sendable {
    case passive = 0
    case explicit = 1
}

public enum CandidateConfirmationOrigin: Sendable {
    /// Number key, pointer or accessibility selection, including the first candidate.
    case direct
    /// Confirmation of the current highlight, usually Space.
    case keyboard
}

/// A composition-local navigation fact, independent of candidate index and AI domain.
public struct SelectionIntentTracker: Sendable {
    private var didNavigate = false

    public init() {}
    public mutating func navigated() { didNavigate = true }
    public func intent(for origin: CandidateConfirmationOrigin) -> SelectionIntent {
        switch origin {
        case .direct: .explicit
        case .keyboard: didNavigate ? .explicit : .passive
        }
    }
    public mutating func invalidate() { didNavigate = false }
}
