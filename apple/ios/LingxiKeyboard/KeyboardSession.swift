import LingxiIOSAI
import LingxiIOSLayout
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
    case staleContact
    case candidateTokenRequired
    case compositionNotSettled
    case noCandidates
    case engine(IOSHostError)
}

/// Sole engine/proxy owner. AI shares this handle, never the document writer.
@MainActor
final class KeyboardSession {
    typealias EngineFactory = @MainActor (IOSRustHostConfiguration) throws(IOSHostError) -> any IOSRustEngine

    private let proxy: any TextDocumentProxying
    private let makeEngine: EngineFactory
    private let configurationRevisionReader: @MainActor @Sendable () -> UInt64?
    private var engine: (any IOSRustEngine)?
    private(set) var ai: KeyboardAIContext?
    private var aiRuntime: IOSAIProviderRuntime?
    var aiCoordinator: IOSAIKeyboardCoordinator? { ai?.coordinator }
    var onPresentationChange: () -> Void = {}
    private(set) var frame: IOSFrame?
    private(set) var engineEpoch: UInt64 = 0
    private var ownsMarkedText = false
    private var isWriting = false
    private var observation: ContextObservation?
    private var needsPersist = false
    private var selectionNavigated = false
    private var inputPolicy = KeyboardLiteralPolicy()
    var doubleSpacePeriod = true
    var autoCapitalization = true
    private var firstSpace: UInt64?
    private var compositionCaret: Int?
    private var selectedKeyCount = 0
    private var nineKey = false
    private var editableKeys: String? {
        guard let frame, !frame.auxiliary.active, !frame.truncated else { return nil }
        let raw = frame.preedit.filter { $0.kind != .committed }.map(\.text).joined()
        guard !raw.isEmpty, raw.utf8.allSatisfy({ byte in
            byte == 39 || (nineKey ? (50...57).contains(byte) : (97...122).contains(byte))
        }) else { return nil }
        return raw
    }

    var startsSentence: Bool {
        guard autoCapitalization, !hasComposition, proxy.permitsTypingShortcuts,
              let before = proxy.documentContextBeforeInput else { return false }
        if before.isEmpty { return !proxy.hasText || proxy.documentContextAfterInput?.isEmpty == false }
        let tail = before.suffix(64).reversed().first { $0 != " " && $0 != "\t" }
        guard let tail else { return false }
        return tail.isNewline || "。！？".contains(tail) ||
            (before.last?.isWhitespace == true && ".!?".contains(tail))
    }

    func cancelSpacePair() { firstSpace = nil }

    func typeSpace(latin: Bool, nowMs: UInt64) throws(KeyboardSessionError) {
        try contextDidChange(nowMs: nowMs)
        let previous = firstSpace
        firstSpace = nil
        guard doubleSpacePeriod, isActive, !hasComposition, proxy.permitsTypingShortcuts,
              let before = proxy.documentContextBeforeInput else {
            try handle(.space(nowMs: nowMs)); return
        }
        if let previous, nowMs >= previous, nowMs - previous <= 300, before.last == " ",
           observation?.before == String(before.suffix(64)), observation?.after == proxy.documentContextAfterInput.map({ String($0.prefix(64)) }) {
            inputPolicy.clear()
            write {
                proxy.deleteBackward()
                proxy.insertText(latin ? ". " : "。")
            }
            return
        }
        try handle(.space(nowMs: nowMs))
        let token = before.suffix(128).split(whereSeparator: { $0.isWhitespace }).last
        if let last = before.last, last.isLetter || last.isNumber || ")）】》」”".contains(last),
           token?.contains(where: { $0 == "@" || $0 == "." }) != true, token?.contains("://") != true,
           observation?.before == String((before.suffix(63) + " ").suffix(64)) {
            firstSpace = nowMs
        }
    }

    func moveCaret(by delta: Int, epoch: UInt64, nowMs: UInt64) throws(KeyboardSessionError) {
        try validateContact(epoch: epoch, nowMs: nowMs)
        firstSpace = nil
        inputPolicy.clear()
        if hasComposition {
            guard ownsMarkedText, let marked = editableKeys else { return }
            let next = min(marked.count, max(0, (compositionCaret ?? marked.count) + delta))
            compositionCaret = next
            write { proxy.setMarkedText(marked, selectedRange: NSRange(location: marked.prefix(next).utf16.count, length: 0)) }
        } else {
            write { proxy.adjustTextPosition(byCharacterOffset: delta) }
        }
    }
    var literalPolicy: KeyboardLiteralPolicySnapshot {
        let keys = Set([";", frame?.auxiliary.trigger ?? ";"]).filter { glyph in
            guard let key = glyph.utf8.first else { return false }
            return engine?.canAcceptInputKey(key) == true
        }
        return inputPolicy.snapshot.withEngineKeys(Set(keys))
    }
    var hasPendingPersistence: Bool { needsPersist }

    var isActive: Bool { engine != nil }
    var learningAvailable: Bool { engine?.learningAvailable ?? false }
    var learningDiagnostic: String? { engine?.learningDiagnostic }
    var auxiliaryDiagnostic: String? { engine?.auxiliaryDiagnostic }
    // Committed segments can still belong to an active Rust composition. Display is not state.
    var hasComposition: Bool { frame?.preedit.contains { !$0.text.isEmpty } ?? false }
    var candidateTokens: [KeyboardCandidateToken] {
        guard ai?.acceptsCandidates != false, aiCoordinator?.promotion == nil else { return [] }
        return frame?.candidates.map { KeyboardCandidateToken(engineEpoch: engineEpoch, identity: $0.identity) } ?? []
    }
    var returnAction: KeyboardReturnAction {
        KeyboardActionResolver().resolveReturnAction(proxy: proxy, hasComposition: hasComposition)
    }

    init(
        proxy: any TextDocumentProxying,
        makeEngine: @escaping EngineFactory = {
            try RustFFIEngine(configuration: $0, statisticsDayProvider: { IOSStatisticsDay.current() })
        },
        configurationRevisionReader: @escaping @MainActor @Sendable () -> UInt64? = { nil }
    ) {
        self.proxy = proxy
        self.makeEngine = makeEngine
        self.configurationRevisionReader = configurationRevisionReader
    }

    isolated deinit { ai?.close(); engine?.destroy() }

    func connectAI(configuration: IOSConfiguration, clock: @escaping KeyboardAIContext.Clock,
                   platform: @escaping KeyboardAIContext.PlatformFacts,
                   schedule: @escaping KeyboardAIContext.Scheduler,
                   runtime: KeyboardAIContext.RuntimeFactory?) {
        ai?.close()
        guard let engine = engine as? any IOSRustAIEngine else { ai = nil; return }
        // Logical owners change; an uncancellable Local operation retains its physical slot.
        let reader: @MainActor @Sendable () -> IOSAIProviderContext = { [weak self] in self?.aiCoordinator?.providerContext ?? .init() }
        let provider = aiRuntime ?? runtime?(clock, reader) ?? IOSAIProviderRuntime(clock: clock, liveContext: reader)
        provider.setConfigurationRevisionReader(configurationRevisionReader)
        aiRuntime = provider
        ai = KeyboardAIContext(session: self, engine: engine, configuration: configuration,
            clock: clock, platform: platform, schedule: schedule, runtime: provider,
            configurationRevisionReader: configurationRevisionReader)
        ai?.restart(configuration: configuration)
    }

    func selectAI(target: IOSCandidateTarget, epoch: UInt64, nowMs: UInt64) throws(KeyboardSessionError) {
        guard epoch == engineEpoch else { throw .staleCandidate }
        try contextDidChange(nowMs: nowMs)
        try prepareAcceptance()
        guard epoch == engineEpoch, let coordinator = aiCoordinator, let frame else { throw .staleCandidate }
        ai?.isUpdating = true
        defer { ai?.isUpdating = false }
        let selected: IOSFrame
        do {
            switch target {
            case .l2(let tokenID, let generation):
                selected = try coordinator.selectL2Candidate(tokenID: tokenID, generation: generation, selectionIntent: .explicit)
            case .promotion(let stableID, let revision, let generation):
                selected = try coordinator.selectPromotionTarget(stableID: stableID, displayRevision: revision,
                    generation: generation, selectionIntent: .explicit)
            case .l1: throw IOSAICoordinatorError.staleSelection
            }
        } catch { throw .staleCandidate }
        guard selected.generation > frame.generation else { throw .staleCandidate }
        inputPolicy.clear(); selectionNavigated = false
        defer { coordinator.didApplySelection(selected) }
        do { try receive(selected) } catch { throw .engine(error) }
    }

    func willRevokePromotion() {
        guard let projection = aiCoordinator?.promotion, let displayed = aiCoordinator?.promotionFrame else { return }
        let index = Int(displayed.highlight)
        if !projection.slots.indices.contains(index) || projection.slots[index].target.isL2Token {
            selectionNavigated = false
        }
    }

    func receiveAIProjection(_ next: IOSFrame, restoringL1: Bool = false) {
        guard frame?.auxiliary.active != true else { return }
        do { try receive(next, writesText: false, allowsSameGeneration: restoringL1) }
        catch { ai?.close() }
    }

    func activate(configuration: IOSRustHostConfiguration, nowMs: UInt64) throws(KeyboardSessionError) {
        try deactivate()
        engineEpoch &+= 1 // ABI sessionID is intentionally not a handle-lifetime identifier.
        observation = ContextObservation(proxy)
        nineKey = configuration.scheme == .nineKey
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

    func validateContact(epoch: UInt64, nowMs: UInt64) throws(KeyboardSessionError) {
        try contextDidChange(nowMs: nowMs)
        guard isActive, epoch == engineEpoch else { throw .staleContact }
    }

    func handle(_ event: IOSInputEvent) throws(KeyboardSessionError) {
        // All candidate clicks must pass the epoch/identity check, not this raw event entry.
        if case .select = event { throw .candidateTokenRequired }
        try contextDidChange(nowMs: event.nowMs)
        guard let engine else { throw .inactive }
        switch event {
        case .backspace, .space, .enter, .escape, .reset: inputPolicy.clear()
        default: break
        }
        if !hasComposition {
            switch event {
            case .backspace: write { proxy.deleteBackward() }; return
            case .space: write { proxy.insertText(" ") }; return
            case .enter:
                switch returnAction {
                case .return, .search(enabled: true), .go(enabled: true): write { proxy.insertText("\n") }
                case .search(enabled: false), .go(enabled: false), .unsupported: break
                }
                return
            default: break
            }
        }
        if let caret = compositionCaret, let keys = editableKeys, caret < keys.count {
            switch event {
            case .backspace where caret == 0: return
            case .char, .digit, .backspace:
                try editPending(event, keys: keys, caret: caret, engine: engine)
                return
            default: break
            }
        }
        let auxiliaryWasActive = frame?.auxiliary.active == true
        try process(event, engine: engine)
        if case .char(let byte, _) = event, hasComposition,
           !auxiliaryWasActive, frame?.auxiliary.active != true {
            inputPolicy.record(String(UnicodeScalar(byte)))
        }
    }

    // Replay only the suffix on the tail-editing engine. Intermediate frames must never
    // write marked text, publish candidates or trigger AI requests.
    private func editPending(_ event: IOSInputEvent, keys: String, caret: Int,
                             engine: any IOSRustEngine) throws(KeyboardSessionError) {
        let deleting = event == .backspace(nowMs: event.nowMs)
        guard deleting || selectedKeyCount + keys.count < 48 else { return }
        let suffix = keys.utf8.dropFirst(caret)
        let nextCaret = caret + (deleting ? -1 : 1)
        ai?.close()
        defer { ai?.restart() }
        inputPolicy.clear()
        selectionNavigated = false
        do {
            for _ in suffix { _ = try engine.process(.backspace(nowMs: event.nowMs)) }
            var result = try engine.process(event)
            for byte in suffix {
                let key: IOSInputEvent = nineKey ? .digit(byte == 39 ? 1 : byte - 48, nowMs: event.nowMs)
                    : .char(byte, nowMs: event.nowMs)
                result = try engine.process(key)
            }
            try receive(result, caret: nextCaret)
        } catch { throw .engine(error) }
    }

    private func prepareAcceptance() throws(KeyboardSessionError) {
        guard frame?.auxiliary.active != true else { return }
        do { try ai?.prepareAcceptance() }
        catch { throw .engine(error) }
    }

    private func process(_ event: IOSInputEvent, engine: any IOSRustEngine) throws(KeyboardSessionError) {
        switch event {
        case .space, .enter: try prepareAcceptance()
        default: break
        }
        let previous = frame
        let intent: IOSSelectionIntent
        switch event {
        case .space: intent = selectionNavigated ? .explicit : .passive
        case .select: intent = .explicit
        default: intent = .passive
        }
        do {
            let next = try engine.process(event, selectionIntent: intent)
            switch event {
            case .space, .select:
                if next.sessionID == previous?.sessionID, next.generation == previous?.generation,
                   next.commit?.isEmpty != false, previous?.candidates.isEmpty == false, previous?.auxiliary.active == false {
                    willRevokePromotion()
                    try receive(next, writesText: false, allowsSameGeneration: true)
                    ai?.observe(event)
                    return
                }
            default: break
            }
            try receive(next)
        } catch {
            selectionNavigated = false
            // A failed settlement can leave the document and frame ahead of the AI projection.
            if self.engine === engine, let frame, frame.generation != previous?.generation, frame.selectionToken != 0 {
                ai?.observe(event)
            }
            throw .engine(error)
        }
        switch event {
        case .moveSelection:
            if frame?.highlight != previous?.highlight || frame?.windowStart != previous?.windowStart {
                selectionNavigated = true
            }
        default: selectionNavigated = false
        }
        if !hasComposition { selectionNavigated = false }
        ai?.observe(event)
    }

    /// One context observation and at most one Rust settlement. Void proxy writes are not acknowledgements.
    /// Settle the old scheme exactly once before changing the engine's decoding scheme.
    func setScheme(_ scheme: IOSInputScheme, nowMs: UInt64) throws(KeyboardSessionError) {
        ai?.close()
        try perform(.settleRaw, nowMs: nowMs)
        guard let engine else { throw .inactive }
        engineEpoch &+= 1
        do throws(IOSHostError) { try receive(engine.setScheme(scheme)) }
        catch { throw .engine(error) }
        nineKey = scheme == .nineKey
        ai?.changeScheme(scheme)
    }

    func perform(_ command: KeyboardHostCommand, nowMs: UInt64) throws(KeyboardSessionError) {
        try contextDidChange(nowMs: nowMs)
        guard let engine else { throw .inactive }
        switch command {
        case .tab(let reverse):
            if !hasComposition { write { proxy.insertText("\t") }; inputPolicy.clear(); return }
            guard frame?.candidates.isEmpty == false else { throw .noCandidates }
            try process(.moveSelection(delta: reverse ? -1 : 1, nowMs: nowMs), engine: engine)
        case .settleRaw:
            try settle(.raw, engine: engine, nowMs: nowMs)
            inputPolicy.clear()
        case .settleCandidate:
            try settle(.candidate, engine: engine, nowMs: nowMs)
        case .literal(let text, let settlement):
            if frame?.auxiliary.active == true {
                try process(.escape(nowMs: nowMs), engine: engine)
            }
            let confirmedCandidate = settlement == .candidate && hasComposition
            try settle(settlement, engine: engine, nowMs: nowMs)
            if confirmedCandidate { inputPolicy.clear() }
            write { proxy.insertText(text) }
            inputPolicy.record(text)
        }
    }

    private func settle(_ settlement: KeyboardHostCommand.Settlement, engine: any IOSRustEngine,
                        nowMs: UInt64) throws(KeyboardSessionError) {
        guard hasComposition else { return }
        try process(settlement == .raw ? .enter(nowMs: nowMs) : .space(nowMs: nowMs), engine: engine)
        guard !hasComposition else { throw .compositionNotSettled }
    }

    func selectPinyin(_ choice: IOSPinyinChoice, nowMs: UInt64) throws(KeyboardSessionError) {
        guard let currentFrame = frame, engine != nil, currentFrame.pinyinChoices.contains(choice) else { throw .staleCandidate }
        try contextDidChange(nowMs: nowMs)
        guard let latestFrame = frame, latestFrame.pinyinChoices.contains(choice), let engine,
              let index = UInt32(exactly: choice.stableID) else { throw .staleCandidate }
        inputPolicy.clear()
        selectionNavigated = false
        do {
            try receive(engine.process(.selectPinyin(index: index, generation: choice.generation,
                sessionID: choice.sessionID, nowMs: nowMs), selectionIntent: .explicit))
        } catch { throw .engine(error) }
        ai?.observe(.selectPinyin(index: index, generation: choice.generation, sessionID: choice.sessionID, nowMs: nowMs))
    }

    func select(candidate: KeyboardCandidateToken, nowMs: UInt64) throws(KeyboardSessionError) {
        // Reject known stale clicks before even observing the proxy or touching Rust.
        guard isCurrent(candidate) else { throw .staleCandidate }
        try contextDidChange(nowMs: nowMs)
        try prepareAcceptance()
        guard isCurrent(candidate), let engine else { throw .staleCandidate }
        if let projection = aiCoordinator?.promotion {
            guard let slot = projection.slots.first(where: { $0.target == .l1Base(index: candidate.identity.absoluteIndex) }) else {
                throw .staleCandidate
            }
            try selectAI(target: .promotion(stableID: slot.stableID, displayRevision: projection.displayRevision,
                generation: projection.frameGeneration), epoch: candidate.engineEpoch, nowMs: nowMs)
            return
        }
        inputPolicy.clear()
        try process(.select(index: candidate.identity.absoluteIndex, nowMs: nowMs), engine: engine)
    }

    private func isCurrent(_ candidate: KeyboardCandidateToken) -> Bool {
        guard ai?.acceptsCandidates != false, engine != nil, let frame else { return false }
        if aiCoordinator?.promotion != nil {
            return candidate.engineEpoch == engineEpoch && candidate.identity.generation == frame.generation
                && ai?.baselineFrame?.candidates.contains(where: { $0.identity == candidate.identity }) == true
        }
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
        ai?.close()
        firstSpace = nil
        compositionCaret = nil
        self.observation = current
        ownsMarkedText = false // Never touch a marked range whose ownership is now uncertain.
        frame = nil
        inputPolicy.clear()
        engineEpoch &+= 1
        selectionNavigated = false
        do {
            try receive(engine.process(.reset(nowMs: nowMs)), writesText: false)
            ai?.observe(.reset(nowMs: nowMs))
            ai?.restart()
        }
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
        firstSpace = nil
        compositionCaret = nil
        ai?.close(); ai = nil
        guard let engine else { return }
        if let observation, ContextObservation(proxy).provesChange(from: observation) { ownsMarkedText = false }
        write { removeOwnedMark() }
        defer {
            engine.destroy()
            self.engine = nil
            frame = nil
            observation = nil
            needsPersist = false
            selectionNavigated = false
            inputPolicy.clear()
        }
        do { try engine.persist() }
        catch { throw .engine(error) }
    }

    private func receive(_ next: IOSFrame, writesText: Bool = true, allowsSameGeneration: Bool = false, caret: Int? = nil) throws(IOSHostError) {
        let selectionHost = engine
        func finishSelection(accepted: Bool) throws(IOSHostError) {
            guard next.selectionToken != 0 else { return }
            guard let selectionHost else { throw .destroyed }
            try selectionHost.finishSelection(token: next.selectionToken, accepted: accepted)
        }
        if let error = next.error {
            try finishSelection(accepted: false)
            throw .ffi(error)
        }
        if let frame {
            guard next.sessionID == frame.sessionID,
                  next.generation > frame.generation || (allowsSameGeneration && next.generation == frame.generation) else {
                try finishSelection(accepted: false)
                return
            }
        }
        // The engine's 48-key limit includes the raw keys behind partial choices.
        if !next.preedit.contains(where: { $0.kind == .committed }) {
            selectedKeyCount = 0
        } else if let previous = frame,
                  previous.preedit.filter({ $0.kind == .committed }) != next.preedit.filter({ $0.kind == .committed }) {
            func pendingCount(_ value: IOSFrame) -> Int {
                value.preedit.reduce(0) { $0 + ($1.kind == .committed ? 0 : $1.text.utf8.count) }
            }
            selectedKeyCount = max(0, selectedKeyCount + pendingCount(previous) - pendingCount(next))
        }
        frame = next
        if next.selectionToken == 0 && next.persistHint != 0 { needsPersist = true }
        guard writesText else {
            try finishSelection(accepted: false)
            return
        }
        var accepted = false
        let editing = caret == nil ? nil : editableKeys
        compositionCaret = editing.flatMap { keys in caret.map { min(keys.count, $0) } }
        write {
            if let commit = next.commit, !commit.isEmpty {
                // insertText operates on selection; unmarkText alone leaves preedit in place.
                // First replace our whole marked range, even if its selection is partial.
                let target = observation?.documentID
                removeOwnedMark()
                let before = next.selectionToken == 0 ? nil : ContextObservation(proxy)
                let readable = before != nil && target != nil && proxy.readableDocumentID == target
                proxy.insertText(commit)
                if readable, let before, proxy.readableDocumentID == target, selectionHost === engine {
                    accepted = ContextObservation(proxy).verifiesInsertion(commit, from: before)
                }
            }
            let marked = editing ?? next.markedText
            if marked.isEmpty {
                removeOwnedMark()
            } else {
                proxy.setMarkedText(marked, selectedRange: NSRange(location: compositionCaret ?? marked.utf16.count, length: 0))
                ownsMarkedText = true
            }
        }
        // The frame and document have already advanced. Never replay the write on a settlement error.
        try finishSelection(accepted: accepted)
        if accepted && next.persistHint != 0 { needsPersist = true }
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
    func verifiesInsertion(_ text: String, from previous: Self) -> Bool {
        guard documentID == previous.documentID, let before, let left = previous.before,
              let after, let right = previous.after, after.utf8.elementsEqual(right.utf8),
              !before.utf8.elementsEqual(left.utf8), text.count <= Self.contextLimit else { return false }
        return before.utf8.elementsEqual((left + text).suffix(Self.contextLimit).utf8)
    }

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
        case let .char(_, nowMs), let .digit(_, nowMs), let .backspace(nowMs), let .space(nowMs), let .enter(nowMs),
             let .escape(nowMs), let .selectPinyin(_, _, _, nowMs), let .select(_, nowMs), let .moveSelection(_, nowMs),
             let .movePage(_, nowMs), let .reset(nowMs): nowMs
        }
    }
}
