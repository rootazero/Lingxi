import LingxiIOSAI
import LingxiIOSLayout
import LingxiIOSRustBridge
import LingxiIOSShared

/// Session-owned scheduling/presentation, not another host or document writer.
@MainActor final class KeyboardAIContext {
    typealias Clock = @MainActor @Sendable () -> UInt64
    typealias PlatformFacts = @MainActor () -> (secure: Bool, fullAccess: Bool)
    typealias Scheduler = @MainActor (UInt64, @escaping @MainActor () -> Void) -> () -> Void
    typealias RuntimeFactory = @MainActor (@escaping Clock, @escaping @MainActor @Sendable () -> IOSAIProviderContext) -> IOSAIProviderRuntime
    private weak var session: KeyboardSession?
    private let engine: any IOSRustAIEngine
    private var configuration: IOSConfiguration
    private let clock: Clock
    private let platform: PlatformFacts
    private let schedule: Scheduler
    private let runtime: IOSAIProviderRuntime
    private let configurationRevisionReader: @MainActor @Sendable () -> UInt64?
    private var cancelTimer: (() -> Void)?
    private var lastSecure: Bool?
    private var lastFullAccess: Bool?
    private var acceptanceFailure: IOSHostError?
    private var isClosing = false
    var acceptsCandidates: Bool { acceptanceFailure == nil && !isClosing && !isUpdating }
    var isUpdating = false
    private(set) var coordinator: IOSAIKeyboardCoordinator?
    private(set) var lastError: IOSAICoordinatorError?
    private(set) var baselineFrame: IOSFrame?

    init(session: KeyboardSession, engine: any IOSRustAIEngine, configuration: IOSConfiguration,
         clock: @escaping Clock, platform: @escaping PlatformFacts, schedule: @escaping Scheduler,
         runtime: IOSAIProviderRuntime,
         configurationRevisionReader: @escaping @MainActor @Sendable () -> UInt64? = { nil }) {
        self.session = session; self.engine = engine; self.configuration = configuration
        self.clock = clock; self.platform = platform; self.schedule = schedule; self.runtime = runtime
        self.configurationRevisionReader = configurationRevisionReader
    }

    static func scheduleTimer(_ delay: UInt64, action: @escaping @MainActor () -> Void) -> () -> Void {
        let task = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            if !Task.isCancelled { action() }
        }
        return { task.cancel() }
    }

    func restart(configuration: IOSConfiguration? = nil) {
        close()
        if let configuration { self.configuration = configuration }
        guard acceptanceFailure == nil, refreshExternalConfiguration(),
              let session, session.isActive, let frame = session.frame else { return }
        baselineFrame = frame
        let facts = platform()
        lastSecure = facts.secure; lastFullAccess = facts.fullAccess
        let epoch = session.engineEpoch
        do {
            let owner = try IOSAIKeyboardCoordinator(engine: engine, configuration: self.configuration, hostEpoch: epoch,
                clock: clock, liveContext: { [weak self, weak session] in
                    guard let self, let session, session.isActive else { return .init() }
                    let facts = self.platform()
                    return .init(active: self.coordinator != nil, hostEpoch: session.engineEpoch,
                        sessionID: session.engineEpoch, activationID: session.engineEpoch,
                        generation: session.frame?.generation ?? 0, secureInput: facts.secure, fullAccess: facts.fullAccess)
                }, runtime: runtime)
            coordinator = owner
            owner.candidatesExpanded = candidatesExpanded
            owner.publicationDidChange = { [weak self, weak owner] in
                guard let self, let owner, self.coordinator === owner, !self.isUpdating else { return }
                self.session?.onPresentationChange()
            }
            owner.projectionDidChange = { [weak self, weak owner] frame in
                guard let self, let owner, self.coordinator === owner else { return }
                self.session?.receiveAIProjection(frame, restoringL1: owner.promotion == nil)
            }
            owner.scheduleDidChange = { [weak self] in self?.reschedule() }
            try owner.activate(frame: frame)
        } catch { lastError = error; close() }
    }

    func changeScheme(_ scheme: IOSInputScheme) { restart(configuration: configuration.withScheme(scheme)) }

    private var auxiliarySuspended = false

    func observe(_ event: IOSInputEvent) {
        switch event {
        case .char, .digit, .selectPinyin, .backspace, .enter, .escape, .reset:
            acceptanceFailure = nil
            baselineFrame = session?.frame
        default: break
        }
        if session?.frame?.auxiliary.active == true {
            auxiliarySuspended = true
            // Track A has already invalidated the old projection at the auxiliary revision.
            close(restoringPromotion: false)
            return
        }
        if auxiliarySuspended {
            auxiliarySuspended = false
            restart()
            return
        }
        guard refreshExternalConfiguration(), let frame = session?.frame, let coordinator else { return }
        isUpdating = true
        defer { isUpdating = false; reschedule() }
        do {
            try coordinator.observe(event, frame: frame)
            if coordinator.promotion == nil {
                baselineFrame = frame
                let facts = platform()
                lastSecure = facts.secure; lastFullAccess = facts.fullAccess
            }
        } catch { lastError = error }
    }

    /// Installed AI can be consumed synchronously by Space/Select, before ordinary post-Track-A observation.
    func prepareAcceptance() throws(IOSHostError) {
        guard !isClosing, !isUpdating else { throw .invalidFrame("AI candidate restoration in progress") }
        _ = refreshExternalConfiguration()
        if let acceptanceFailure { throw acceptanceFailure }
        guard let coordinator, coordinator.promotion != nil, !coordinator.providerContext.active else { return }
        try withdrawForContext()
    }

    private func withdrawForContext() throws(IOSHostError) {
        guard let coordinator, let frame = session?.frame else { return }
        let wasUpdating = isUpdating
        isUpdating = true
        defer { isUpdating = wasUpdating }
        do {
            session?.willRevokePromotion()
            try coordinator.invalidate(.context, frame: frame)
            baselineFrame = session?.frame
            let facts = platform()
            lastSecure = facts.secure; lastFullAccess = facts.fullAccess
        } catch {
            lastError = error
            let failure: IOSHostError
            if case .bridge(let native) = error { failure = native }
            else { failure = .invalidFrame("AI candidate restoration failed") }
            acceptanceFailure = failure
            throw failure
        }
    }

    func refreshPlatformContext() {
        guard refreshExternalConfiguration(), coordinator != nil, acceptanceFailure == nil else { return }
        let facts = platform()
        let changed = lastSecure != facts.secure || (configuration.provider == .cloud && lastFullAccess != facts.fullAccess)
        guard changed else { return }
        do { try withdrawForContext() }
        catch { /* Recorded above; acceptance stays closed until a fresh native editing frame. */ }
    }

    func measure(_ count: UInt32) {
        guard refreshExternalConfiguration(), let generation = session?.frame?.generation, let coordinator else { return }
        do { try coordinator.setFirstRowCount(count, generation: generation) }
        catch { lastError = error }
    }

    private func reschedule() {
        cancelTimer?(); cancelTimer = nil
        guard !isClosing, !isUpdating, refreshExternalConfiguration(),
              let owner = coordinator, let deadline = owner.nextDeadlineMs else { return }
        let now = clock()
        cancelTimer = schedule(deadline > now ? deadline - now : 0) { [weak self, weak owner] in
            guard let self, let owner, self.coordinator === owner, self.session?.isActive == true else { return }
            self.cancelTimer = nil
            do throws(IOSAICoordinatorError) { try owner.advance(nowMs: self.clock()) } catch { self.lastError = error }
            self.reschedule()
        }
    }

    private func refreshExternalConfiguration() -> Bool {
        guard configuration.provider == .cloud else { return true }
        guard let revision = configurationRevisionReader(), revision == configuration.behaviorRevision else {
            runtime.invalidate()
            close()
            return false
        }
        return true
    }

    func close(restoringPromotion: Bool = true) {
        guard !isClosing, let owner = coordinator else { return }
        isClosing = true
        defer { isClosing = false }
        cancelTimer?(); cancelTimer = nil
        owner.publicationDidChange = nil; owner.scheduleDidChange = nil
        // Keep the projection callback attached until the owned native L1 frame reaches the session.
        if restoringPromotion && owner.promotion != nil {
            do { try withdrawForContext() }
            catch { /* Recorded above; acceptance stays closed until a fresh native editing frame. */ }
        }
        coordinator = nil
        owner.projectionDidChange = nil
        do { try owner.deactivate() } catch { lastError = error }
    }

    private var candidatesExpanded = false

    func setCandidatesExpanded(_ expanded: Bool) {
        candidatesExpanded = expanded
        coordinator?.candidatesExpanded = expanded
        // A native projection also governs Space and paging. Retire it before exposing L1 tokens.
        if expanded, coordinator?.promotion != nil {
            do { try withdrawForContext() }
            catch { return } // Restoration failure already closes candidate acceptance.
            reschedule()
        }
    }

    var items: [IOSCandidatePresentation] {
        guard acceptsCandidates, let frame = session?.frame else { return [] }
        guard !candidatesExpanded, let owner = coordinator, let overlay = owner.publication,
              overlay.frameGeneration == frame.generation else { return IOSCandidatePresentation.localItems(in: frame) }
        let projectedTokens = owner.promotion?.slots.compactMap { slot -> UInt64? in
            if case .l2Token(let id) = slot.target { return id }
            return nil
        } ?? []
        let supplements = zip(overlay.candidates, overlay.tokenIDs).filter { !projectedTokens.contains($0.1) }.map { candidate, token in
            IOSCandidatePresentation(text: candidate.text, target: .l2(tokenID: token, generation: overlay.frameGeneration), isAI: true)
        }
        if let projection = owner.promotion, let nativeFrame = owner.promotionFrame {
            let projected: [IOSCandidatePresentation] = nativeFrame.candidates.compactMap { candidate in
                guard projection.slots.indices.contains(Int(candidate.absoluteIndex)) else { return nil }
                let slot = projection.slots[Int(candidate.absoluteIndex)]
                return .init(text: candidate.text, target: .promotion(stableID: slot.stableID,
                    displayRevision: projection.displayRevision, generation: nativeFrame.generation),
                    isAI: slot.aiPromoted || slot.target.isL2Token)
            }
            return projected + supplements
        }
        let prefix = overlay.l1Prefix.compactMap { index in frame.candidates.first { $0.absoluteIndex == index } }
        var items = prefix.map(IOSCandidatePresentation.init)
        let position = prefix.prefix { $0.absoluteIndex < overlay.appendIndex }.count
        items.insert(contentsOf: supplements, at: position)
        return items
    }
}
