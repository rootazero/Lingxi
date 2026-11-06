import LingxiIOSRustBridge
import LingxiIOSShared
import UIKit

struct KeyboardCandidateToken: Equatable, Sendable {
    let engineEpoch: UInt64
    let identity: IOSCandidateIdentity
}

enum KeyboardSessionError: Error, Equatable, Sendable {
    case inactive
    case staleCandidate
    case candidateTokenRequired
    case engine(IOSHostError)
}

/// Sole owner of engine/proxy transactions. No provider, Full Access gate or per-key I/O.
@MainActor
final class KeyboardSession {
    typealias EngineFactory = @MainActor (IOSRustHostConfiguration) throws(IOSHostError) -> any IOSRustEngine

    private let proxy: any TextDocumentProxying
    private let makeEngine: EngineFactory
    private var engine: (any IOSRustEngine)?
    private(set) var frame: IOSFrame?
    private(set) var engineEpoch: UInt64 = 0
    private var ownsMarkedText = false
    private var isWriting = false
    private var observation: ContextObservation?
    private var needsPersist = false

    var isActive: Bool { engine != nil }
    // Committed segments can still belong to an active Rust composition. Display is not state.
    var hasComposition: Bool { frame?.preedit.contains { !$0.text.isEmpty } ?? false }
    var candidateTokens: [KeyboardCandidateToken] {
        frame?.candidates.map { KeyboardCandidateToken(engineEpoch: engineEpoch, identity: $0.identity) } ?? []
    }
    var returnAction: KeyboardReturnAction {
        KeyboardActionResolver().resolveReturnAction(proxy: proxy, hasComposition: hasComposition)
    }

    init(proxy: any TextDocumentProxying, makeEngine: @escaping EngineFactory = { try RustFFIEngine(configuration: $0) }) {
        self.proxy = proxy
        self.makeEngine = makeEngine
    }

    isolated deinit { engine?.destroy() }

    func activate(configuration: IOSRustHostConfiguration, nowMs: UInt64) throws(KeyboardSessionError) {
        try deactivate()
        engineEpoch &+= 1 // ABI sessionID is intentionally not a handle-lifetime identifier.
        observation = ContextObservation(proxy)
        do {
            let created = try makeEngine(configuration)
            engine = created
            try receive(created.process(.reset(nowMs: nowMs)), writesText: false)
        } catch {
            engine?.destroy()
            engine = nil
            frame = nil
            throw .engine(error)
        }
    }

    func handle(_ event: IOSInputEvent) throws(KeyboardSessionError) {
        // All candidate clicks must pass the epoch/identity check, not this raw event entry.
        if case .select = event { throw .candidateTokenRequired }
        try contextDidChange(nowMs: event.nowMs)
        guard let engine else { throw .inactive }
        if !hasComposition {
            switch event {
            case .backspace: write { proxy.deleteBackward() }; return
            case .space: write { proxy.insertText(" ") }; return
            case .enter:
                switch returnAction {
                case .return, .search(enabled: true): write { proxy.insertText("\n") }
                case .search(enabled: false), .unsupported: break
                }
                return
            default: break
            }
        }
        do { try receive(engine.process(event)) }
        catch { throw .engine(error) }
    }

    func select(candidate: KeyboardCandidateToken, nowMs: UInt64) throws(KeyboardSessionError) {
        // Reject known stale clicks before even observing the proxy or touching Rust.
        guard isCurrent(candidate) else { throw .staleCandidate }
        try contextDidChange(nowMs: nowMs)
        guard isCurrent(candidate), let engine else { throw .staleCandidate }
        do { try receive(engine.process(.select(index: candidate.identity.absoluteIndex, nowMs: nowMs))) }
        catch { throw .engine(error) }
    }

    private func isCurrent(_ candidate: KeyboardCandidateToken) -> Bool {
        guard engine != nil, let frame else { return false }
        return candidate.engineEpoch == engineEpoch
            && candidate.identity.sessionID == frame.sessionID
            && candidate.identity.generation == frame.generation
            && candidate.identity.absoluteIndex >= frame.windowStart
            && UInt64(candidate.identity.absoluteIndex) < UInt64(frame.windowStart) + UInt64(frame.candidates.count)
    }

    /// Called from text/selection callbacks and before events. Synchronous callbacks from our
    /// writes are ignored; subsequent callbacks compare only identity and bounded context.
    /// Nil context is unknown. Equal/unknown context cannot prove every arbitrary host edit.
    func contextDidChange(nowMs: UInt64) throws(KeyboardSessionError) {
        guard !isWriting, let engine else { return }
        let current = ContextObservation(proxy)
        guard let observation else { return }
        guard current.provesChange(from: observation) else {
            self.observation = current.retainingKnownContext(from: observation)
            return
        }
        self.observation = current
        ownsMarkedText = false // Never touch a marked range whose ownership is now uncertain.
        frame = nil
        engineEpoch &+= 1
        do { try receive(engine.process(.reset(nowMs: nowMs)), writesText: false) }
        catch {
            engine.destroy()
            self.engine = nil
            throw .engine(error)
        }
    }

    /// Host-driven idle point, never called by handle/select. Dirty hints coalesce until here.
    func performIdleMaintenance(nowMs: UInt64) throws(KeyboardSessionError) {
        try contextDidChange(nowMs: nowMs)
        guard let engine else { throw .inactive }
        guard !hasComposition else { return }
        do {
            if let maintained = try engine.maintain(nowMs: nowMs) {
                try receive(maintained, writesText: false)
            }
            if needsPersist { try engine.persist(); needsPersist = false }
        } catch { throw .engine(error) }
    }

    /// Best-effort flush at actual deactivation. Destruction still occurs on failure; iOS does
    /// not promise this callback before jetsam, so this is not a lossless-save guarantee.
    func deactivate() throws(KeyboardSessionError) {
        guard let engine else { return }
        if let observation, ContextObservation(proxy).provesChange(from: observation) { ownsMarkedText = false }
        write { removeOwnedMark() }
        defer {
            engine.destroy()
            self.engine = nil
            frame = nil
            observation = nil
            needsPersist = false
        }
        do { try engine.persist() }
        catch { throw .engine(error) }
    }

    private func receive(_ next: IOSFrame, writesText: Bool = true) throws(IOSHostError) {
        if let error = next.error { throw .ffi(error) }
        if let frame {
            guard next.sessionID == frame.sessionID, next.generation > frame.generation else { return }
        }
        frame = next
        needsPersist = needsPersist || next.persistHint != 0
        guard writesText else { return } // Maintenance/publication must never replay a commit.
        write {
            if let commit = next.commit, !commit.isEmpty {
                // insertText operates on selection; unmarkText alone leaves preedit in place.
                // First replace our whole marked range, even if its selection is partial.
                removeOwnedMark()
                proxy.insertText(commit)
            }
            let marked = next.markedText
            if marked.isEmpty {
                removeOwnedMark()
            } else {
                proxy.setMarkedText(marked, selectedRange: NSRange(location: marked.utf16.count, length: 0))
                ownsMarkedText = true
            }
        }
    }

    private func removeOwnedMark() {
        guard ownsMarkedText else { return }
        proxy.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        proxy.unmarkText()
        ownsMarkedText = false
    }

    private func write(_ body: () -> Void) {
        isWriting = true
        body()
        observation = ContextObservation(proxy)
        isWriting = false
    }
}

private struct ContextObservation {
    let documentID: UUID
    let before: String?
    let after: String?
    private static let contextLimit = 64

    @MainActor init(_ proxy: any TextDocumentProxying) {
        documentID = proxy.documentIdentifier
        before = proxy.documentContextBeforeInput.map { String($0.suffix(Self.contextLimit)) }
        after = proxy.documentContextAfterInput.map { String($0.prefix(Self.contextLimit)) }
    }

    private init(documentID: UUID, before: String?, after: String?) {
        self.documentID = documentID
        self.before = before
        self.after = after
    }

    // Availability is not an edit. Each side supplies independent evidence only when known.
    func provesChange(from previous: Self) -> Bool {
        if documentID != previous.documentID { return true }
        if let before, let oldBefore = previous.before, before != oldBefore { return true }
        if let after, let oldAfter = previous.after, after != oldAfter { return true }
        return false
    }

    // Called only without a proved change. Retain bounded evidence across callbacks so a
    // later restored context can expose a change. Own writes take a fresh snapshot instead.
    func retainingKnownContext(from previous: Self) -> Self {
        Self(documentID: documentID, before: before ?? previous.before, after: after ?? previous.after)
    }
}

private extension IOSInputEvent {
    var nowMs: UInt64 {
        switch self {
        case let .char(_, nowMs), let .backspace(nowMs), let .space(nowMs), let .enter(nowMs),
             let .escape(nowMs), let .select(_, nowMs), let .moveSelection(_, nowMs),
             let .movePage(_, nowMs), let .reset(nowMs): nowMs
        }
    }
}
