import Foundation
import LingxiAIShared
import LingxiIOSRustBridge
import LingxiIOSShared

public enum IOSAICoordinatorError: Error, Equatable, Sendable {
    case invalidLifecycle, staleSelection
    case bridge(IOSHostError)
    case wire
    case provider(IOSAIProviderError)
}

/// Owned Rust timer: eventKind/payload/identity must travel together, unchanged.
public struct IOSAIPendingWake: Equatable, Sendable {
    public let identity: IOSAIIdentity
    public let deadlineMs: UInt64
    public let eventKind: UInt32
    public let payload: Data
}

public enum IOSAIKeyboardInvalidation: Sendable {
    case context, navigation, reset, scheme
}

/// Does not process Track A, write document text, persist, or destroy its supplied handle.
@MainActor public final class IOSAIKeyboardCoordinator {
    public private(set) var publication: AIL2ValidatedOverlay?
    public private(set) var promotion: L2PromotionSnapshot?
    public private(set) var promotionFrame: IOSFrame?
    public var projectionDidChange: (@MainActor (IOSFrame) -> Void)?
    public private(set) var identity: IOSAIIdentity?
    public private(set) var pendingWakes: [IOSAIPendingWake] = []
    public private(set) var lastError: IOSAICoordinatorError?
    public var publicationDidChange: (@MainActor () -> Void)?
    public var scheduleDidChange: (@MainActor () -> Void)?
    public var requestDeadlineMs: UInt64? { work?.request.deadline_ms }
    public var nextDeadlineMs: UInt64? { (pendingWakes.map(\.deadlineMs) + [requestDeadlineMs].compactMap { $0 }).min() }

    private let engine: any IOSRustAIEngine
    private let configuration: IOSConfiguration
    private let hostEpoch: UInt64
    private let clock: @MainActor @Sendable () -> UInt64
    private let liveContext: @MainActor @Sendable () -> IOSAIProviderContext
    private let suppliedRuntime: IOSAIProviderRuntime?
    private lazy var runtime: IOSAIProviderRuntime = suppliedRuntime ?? IOSAIProviderRuntime(clock: clock,
        liveContext: { [weak self] in self?.providerContext ?? .init() })

    /// For an injected runtime's LIVE reader. Native request generation is not Track A frame generation.
    /// Platform facts supplied to init remain bound to the canonical Track A frame.
    public var providerContext: IOSAIProviderContext {
        guard let frame else { return .init() }
        let live = liveContext()
        return .init(active: admitted(), hostEpoch: hostEpoch, sessionID: hostEpoch, activationID: hostEpoch,
            generation: work?.request.generation ?? frame.generation,
            secureInput: live.secureInput, fullAccess: live.fullAccess)
    }
    private var rankWake: IOSAIIdentity?
    private var lookupToken: UUID?
    public private(set) var visibleSupplementLimit = 0
    public private(set) var manualSupplements = false
    public private(set) var lookupMessage: String? {
        didSet { if oldValue != lookupMessage { publicationDidChange?() } }
    }
    public var candidatesExpanded = false {
        didSet { if candidatesExpanded { dismissLookupMessage() } }
    }
    public var canLookup: Bool {
        !candidatesExpanded && admitted() && rankWake != nil && frame?.preedit.isEmpty == false && frame?.windowStart == 0
    }

    public func manualLookup() {
        dismissLookupMessage()
        guard canLookup, let rankWake else { lookupMessage = "当前无法补查"; return }
        do {
            let result = try engine.manualL2(rankWake, nowMs: clock())
            switch result.action {
            case 1, 2: // 已派发或复用在途。只有派发才消费剩余的自动唤醒。
                if result.action == 1 {
                    replaceWakes([])
                    try consume(result.batch)
                    guard work != nil else { lookupMessage = "补查失败"; return }
                }
                lookupToken = work?.token
                lookupMessage = lookupToken == nil ? "当前无法补查" : "正在补查"
            case 3:
                let count = publication?.tokenIDs.count ?? 0
                let reveal = count > 0 && !manualSupplements
                manualSupplements = count > 0
                visibleSupplementLimit = count
                lookupMessage = nil
                if reveal { publicationDidChange?() }
            default: lookupMessage = "当前无法补查"
            }
        } catch let error as IOSAICoordinatorError {
            lookupMessage = "补查失败"
            failAndCancel(error)
        }
        catch { lookupMessage = "补查失败" }
    }

    private func clearLookup() {
        rankWake = nil
        dismissLookupMessage()
    }

    public func dismissLookupMessage() {
        guard lookupMessage != nil else { return }
        lookupToken = nil
        lookupMessage = nil
    }

    private var active = false
    private var frame: IOSFrame?
    private var contextRevision: UInt64 = 0
    private var nativeSecure: Bool?
    private var measurement: (generation: UInt64, count: UInt32)?
    private var work: (token: UUID, request: AIL2Request, effect: IOSAIEffect, followUp: IOSAIPendingWake?)?
    // Tests can retain a work handle and join it after ownership has changed.
    private(set) var task: Task<Void, Never>?

    public init(engine: any IOSRustAIEngine, configuration: IOSConfiguration, hostEpoch: UInt64,
                clock: @escaping @MainActor @Sendable () -> UInt64,
                liveContext: @escaping @MainActor @Sendable () -> IOSAIProviderContext,
                runtime: IOSAIProviderRuntime? = nil) throws(IOSAICoordinatorError) {
        guard hostEpoch != 0 else { throw .invalidLifecycle }
        self.engine = engine
        self.configuration = configuration
        self.hostEpoch = hostEpoch
        self.clock = clock
        self.liveContext = liveContext
        self.suppliedRuntime = runtime
    }

    public func activate(frame: IOSFrame) throws(IOSAICoordinatorError) {
        guard !active else { throw .invalidLifecycle }
        self.frame = frame
        active = true
        try protect {
            // Activation may replace a closed owner on this same handle, not a fresh engine.
            contextRevision = try engine.aiSnapshot().identity.contextRevision
            let id = lifecycleIdentity(frame)
            try send(kind: 9, id: id, payload: IOSAIKeyboardWire.v1(
                IOSAIKeyboardWire.u64(hostEpoch) + IOSAIKeyboardWire.u64(hostEpoch) + IOSAIKeyboardWire.u64(hostEpoch)))
            try refreshContext(id: id)
            let availability = configuration.provider == .local ? runtime.availability.local : runtime.availability.cloud
            try send(kind: 21, id: id, payload: IOSAIKeyboardWire.config(configuration, available: availability == .available))
        }
    }

    /// Owner calls Track A FIRST, then updates its live facts, then observes the owned frame.
    public func observe(_ event: IOSInputEvent, frame: IOSFrame) throws(IOSAICoordinatorError) {
        guard active else { throw .invalidLifecycle }
        clearLookup()
        clearWork()
        replaceWakes([])
        // Native view navigation rebinds an installed stable projection, never ordinal Swift targets.
        switch event {
        case .moveSelection, .movePage:
            if publication != nil, let native = engine as? any IOSRustPromotionEngine,
               let readiness = try? native.promotionReadiness(generation: frame.generation), readiness.isInstalled {
                do {
                    promotion = try native.promotionSnapshot(generation: frame.generation)
                    promotionFrame = frame
                    self.frame = frame
                    publication = publication?.rebindingFrameGeneration(frame.generation)
                    publicationDidChange?()
                    return
                } catch { fail(.bridge(error)); throw .bridge(error) }
            }
        default: break
        }
        clearPublication()
        measurement = nil
        self.frame = frame
        lastError = nil
        let id = lifecycleIdentity(frame)
        try protect {
            try refreshContext(id: id)
            switch event {
            case .char, .digit:
                try send(kind: 1, id: id, payload: IOSAIKeyboardWire.v1(IOSAIKeyboardWire.u32(1) + IOSAIKeyboardWire.u64(id.generation)))
            case .backspace:
                try send(kind: 2, id: id, payload: IOSAIKeyboardWire.v1(IOSAIKeyboardWire.u32(1)))
            case .selectPinyin, .space, .enter, .escape, .select, .moveSelection, .movePage, .reset:
                // No keyboard-extension exact-range receipt exists; invalidate, never claim an L3 commit proof.
                try send(kind: 19, id: id, payload: IOSAIKeyboardWire.v1(IOSAIKeyboardWire.u32(3)))
            }
        }
    }

    /// A scheme change closes this immutable configuration owner. Recreate with the new effective config.
    public func invalidate(_ reason: IOSAIKeyboardInvalidation, frame: IOSFrame) throws(IOSAICoordinatorError) {
        guard active else { throw .invalidLifecycle }
        if case .scheme = reason { try deactivate(); return }
        clearLookup()
        let hadProjection = promotion != nil
        clearWork()
        clearPublication()
        replaceWakes([])
        self.frame = frame
        let id = lifecycleIdentity(frame)
        try protect {
            if case .context = reason {
                contextRevision += 1
                try send(kind: 6, id: lifecycleIdentity(frame), payload: IOSAIKeyboardWire.v1(
                    IOSAIKeyboardWire.u64(contextRevision) + IOSAIKeyboardWire.u32(0)))
            } else {
                try send(kind: 19, id: id, payload: IOSAIKeyboardWire.v1(IOSAIKeyboardWire.u32(3)))
            }
            if hadProjection { try restoreL1(frame) }
            try refreshContext(id: lifecycleIdentity(self.frame ?? frame))
        }
    }

    private func restoreL1(_ frame: IOSFrame) throws(IOSHostError) {
        guard let native = engine as? any IOSRustPromotionEngine else { return }
        let restored = try native.restoreL1View(generation: frame.generation, nowMs: clock())
        self.frame = restored
        projectionDidChange?(restored)
    }

    public func setFirstRowCount(_ count: UInt32, generation: UInt64) throws(IOSAICoordinatorError) {
        guard active, frame?.generation == generation else { throw .staleSelection }
        try protect { try engine.setFirstRowCount(count, generation: generation) }
        // Rust only discards a stale publication. Keep the provider task and its deadline.
        if promotion == nil && (measurement?.generation != generation || measurement?.count != count) {
            clearPublication()
        }
        measurement = (generation, count)
    }

    /// Schedule nextDeadlineMs in the SAME monotonic domain as clock; re-read after every callback.
    /// Early/repeated/obsolete timer callbacks do nothing. Rust, not Swift, chooses all deadlines.
    public func advance(nowMs: UInt64) throws(IOSAICoordinatorError) {
        guard active else { return }
        if let deadline = requestDeadlineMs, nowMs >= deadline {
            failAndCancel(.provider(.deadlineExceeded))
            return
        }
        let due = pendingWakes.filter { $0.deadlineMs <= nowMs }.sorted { $0.deadlineMs < $1.deadlineMs }
        replaceWakes(pendingWakes.filter { $0.deadlineMs > nowMs })
        try protect {
            for wake in due {
                // Keep the original Rust wake on the exact request until delivery releases its slot.
                if wake.eventKind == 7, let current = work, current.request.privacy == .local,
                   !current.request.payload.timing_eligible, admitted() {
                    work?.followUp = wake
                    continue
                }
                if wake.eventKind == 28 { clearWork() }
                try consume(engine.processAI(.init(identity: wake.identity, kind: wake.eventKind, nowMs: nowMs, payload: wake.payload)))
            }
        }
    }

    public func selectL2Candidate(tokenID: UInt64, generation: UInt64, selectionIntent: IOSSelectionIntent) throws(IOSAICoordinatorError) -> IOSFrame {
        guard !candidatesExpanded, active, let publication, publication.frameGeneration == generation,
              frame?.generation == generation, publication.tokenIDs.contains(tokenID), admitted() else { throw .staleSelection }
        let selected: IOSFrame
        do { selected = try engine.selectL2Candidate(tokenID: tokenID, generation: generation, selectionIntent: selectionIntent) }
        catch { fail(.bridge(error)); throw .bridge(error) }
        clearWork()
        clearPublication()
        replaceWakes([])
        clearLookup()
        frame = selected
        if selected.selectionToken == 0 { invalidateSelectionContext(selected) }
        return selected
    }

    public func selectPromotionTarget(stableID: UInt64, displayRevision: UInt64, generation: UInt64,
                                      selectionIntent: IOSSelectionIntent) throws(IOSAICoordinatorError) -> IOSFrame {
        guard !candidatesExpanded, active, admitted(), let promotion, promotion.frameGeneration == generation,
              promotion.displayRevision == displayRevision, promotion.slot(stableID: stableID) != nil,
              let native = engine as? any IOSRustPromotionEngine else { throw .staleSelection }
        let selected: IOSFrame
        do { selected = try native.selectPromotionTarget(generation: generation, displayRevision: displayRevision,
            stableID: stableID, selectionIntent: selectionIntent) }
        catch { fail(.bridge(error)); throw .bridge(error) }
        clearWork(); clearPublication(); replaceWakes([])
        clearLookup()
        frame = selected
        if selected.selectionToken == 0 { invalidateSelectionContext(selected) }
        return selected
    }

    /// Context invalidation revokes a pending native receipt. Send it only after the proxy write settles.
    public func didApplySelection(_ selected: IOSFrame) {
        guard selected.selectionToken != 0, active, frame?.generation == selected.generation else { return }
        invalidateSelectionContext(selected)
    }

    private func invalidateSelectionContext(_ selected: IOSFrame) {
        do { try send(kind: 19, id: lifecycleIdentity(selected), payload: IOSAIKeyboardWire.v1(IOSAIKeyboardWire.u32(3))) }
        catch { fail(error) }
    }

    /// Call BEFORE destroying the shared handle. This never persists or destroys it.
    public func deactivate() throws(IOSAICoordinatorError) {
        guard active else { return }
        active = false
        clearLookup()
        defer { identity = nil }
        clearWork()
        clearPublication()
        replaceWakes([])
        guard let frame else { return }
        try protect {
            try send(kind: 10, id: lifecycleIdentity(frame), payload: IOSAIKeyboardWire.v1(
                IOSAIKeyboardWire.u64(hostEpoch) + IOSAIKeyboardWire.u32(4)))
        }
    }

    private func lifecycleIdentity(_ frame: IOSFrame) -> IOSAIIdentity {
        IOSAIKeyboardWire.identity(frame: frame, epoch: hostEpoch, contextRevision: contextRevision)
    }

    private func admitted() -> Bool {
        guard active, let frame else { return false }
        let live = liveContext()
        return live.active && live.hostEpoch == hostEpoch && live.sessionID == hostEpoch
            && live.activationID == hostEpoch && live.generation == frame.generation
            && !live.secureInput && (configuration.provider != .cloud || live.fullAccess) && configuration.aiMasterEnabled
            && configuration.l2Enabled && !configuration.privacyMode
    }

    private func refreshContext(id: IOSAIIdentity) throws(IOSAICoordinatorError) {
        runtime.update(configuration: configuration, context: providerContext)
        let secure = !admitted()
        if nativeSecure != secure {
            try send(kind: 11, id: id, payload: IOSAIKeyboardWire.v1(Data([secure ? 1 : 0])))
            nativeSecure = secure
        }
    }

    private func send(kind: UInt32, id: IOSAIIdentity, payload: Data) throws(IOSAICoordinatorError) {
        let batch: IOSAIBatch
        do { batch = try engine.processAI(.init(identity: id, kind: kind, nowMs: clock(), payload: payload)) }
        catch { throw .bridge(error) }
        try consume(batch)
    }

    private func consume(_ batch: IOSAIBatch) throws(IOSAICoordinatorError) {
        identity = batch.identity
        for effect in batch.effects {
            switch effect.kind {
            case 1:
                let wake = try IOSAIKeyboardWire.debounce(effect)
                rankWake = wake.identity
                replaceWakes(pendingWakes.filter { $0.eventKind != 7 } + [wake])
            case 29:
                let decoded: AIL2Wake
                do { decoded = try AIL2WireCodec.decodeL2Wake(effect.payload) } catch { throw .wire }
                replaceWakes(pendingWakes.filter { $0.eventKind != 28 } + [.init(identity: effect.identity,
                    deadlineMs: decoded.deadlineMs, eventKind: 28, payload: effect.payload)])
            case 27:
                try dispatch(effect)
            case 28:
                let overlay: AIL2ValidatedOverlay
                do { overlay = try AIL2WireCodec.decodeOverlay(effect.payload) } catch { throw .wire }
                guard !candidatesExpanded, admitted(), overlay.frameGeneration == frame?.generation else { clearPublication(); continue }
                manualSupplements = lookupToken != nil
                visibleSupplementLimit = AIL2ValidatedOverlay.supplementLimit(
                    l1Count: overlay.appendIndex, firstRowCount: measurement?.count ?? 0,
                    pageSize: configuration.pageSize, manual: manualSupplements)
                publication = overlay
                if let native = engine as? any IOSRustPromotionEngine {
                    do {
                        let ready = try native.promotionReadiness(generation: overlay.frameGeneration)
                        if ready.canApply {
                            let applied = try native.applyPromotion(generation: ready.frameGeneration,
                                displayRevision: ready.displayRevision, stableID: ready.stableID)
                            frame = applied
                            promotionFrame = applied
                            promotion = try native.promotionSnapshot(generation: applied.generation)
                            publication = overlay.rebindingFrameGeneration(applied.generation)
                            projectionDidChange?(applied)
                        }
                    } catch { throw .bridge(error) }
                }
                publicationDidChange?()
            default: break // Legacy rank/continuation/L3 effects never enter keyboard-extension v1.
            }
        }
    }

    private func dispatch(_ effect: IOSAIEffect) throws(IOSAICoordinatorError) {
        // Rust has already revoked the previous selection tokens, even if decoding fails.
        clearPublication()
        let request: AIL2Request
        do { request = try AIL2WireCodec.decodeL2Request(effect.payload) } catch {
            // Kind 27 already owns a native slot, before Swift can create work.
            failAndCancel(.wire, requestIdentity: effect.identity)
            return
        }
        let token = UUID()
        task?.cancel()
        work = (token, request, effect, nil)
        guard admitted() else { throw .provider(.admissionDenied) }
        runtime.update(configuration: configuration, context: providerContext)
        scheduleDidChange?()
        let runtime = runtime
        task = Task { [weak self] in
            do throws(IOSAIProviderError) {
                let raw = try await runtime.run(.init(hostEpoch: request.stamp.activation_id, envelope: request))
                self?.complete(raw, token: token)
            } catch {
                self?.providerFailed(error, token: token)
            }
        }
    }

    private func complete(_ raw: AIL2ProviderRawResult, token: UUID) {
        guard let work, work.token == token else { return }
        guard admitted() else { failAndCancel(.provider(.admissionDenied)); return }
        do {
            let payload = IOSAIKeyboardWire.u32(4) + IOSAIKeyboardWire.u32(5) + (try AIL2WireResultEncoder.encodeRaw(raw))
            let batch = try engine.deliverAI(.init(identity: work.effect.identity, status: 0, kind: 5,
                errorCode: 0, payload: payload), nowMs: clock())
            // Rust 已接受结果。此后的发布失败只能按生命周期撤销展示。
            self.work = nil
            task = nil
            try consume(batch)
            if lookupToken == token {
                lookupToken = nil
                lookupMessage = publication?.tokenIDs.isEmpty != false && promotion == nil ? "没有新增" : nil
            }
            replaceWakes(pendingWakes.filter { $0.eventKind != 28 })
        } catch let error as IOSHostError {
            if case .invalidDeliveryBatch = error { self.work = nil }
            failAndCancel(.bridge(error), token: token)
            return
        } catch let error as IOSAICoordinatorError {
            if case .bridge(.promotionFrameCopyFailed(let cause)) = error {
                failAndCancel(.bridge(cause), restoreView: true, token: token)
            } else {
                failAndCancel(error, restoreView: promotionFrame != nil, token: token)
            }
            return
        } catch { failAndCancel(.wire); return }

        if let wake = work.followUp, self.work == nil, rankWake == wake.identity, admitted() {
            do { try send(kind: wake.eventKind, id: wake.identity, payload: wake.payload) }
            catch {
                // A failed wake before replacement leaves the completed publication selectable.
                if self.work != nil { failAndCancel(error) }
            }
        }
        scheduleDidChange?()
    }

    private func providerFailed(_ error: IOSAIProviderError, token: UUID) {
        guard work?.token == token else { return }
        failAndCancel(.provider(error))
    }

    private func failAndCancel(_ error: IOSAICoordinatorError, restoreView: Bool = false, token: UUID? = nil,
                               requestIdentity: IOSAIIdentity? = nil) {
        let failedLookup = lookupToken == (token ?? work?.token) ? lookupToken : nil
        let failedIdentity = identity
        let failedGeneration = frame?.generation
        let requestIdentity = requestIdentity ?? work?.effect.identity
        fail(error)
        if let failedLookup, lookupToken == failedLookup {
            lookupToken = nil
            lookupMessage = error == .provider(.missingCredential) ? "当前无法补查" : "补查失败"
        }
        // 同步通知可能已切换上下文或派发新请求，旧失败不能撤销它们。
        guard active, let frame, frame.generation == failedGeneration, work == nil else { return }
        // 保留投递或发布失败的原始诊断。
        defer { if token != nil { lastError = error } }
        do {
            if identity == failedIdentity {
                try send(kind: 19, id: requestIdentity ?? lifecycleIdentity(frame), payload: IOSAIKeyboardWire.v1(IOSAIKeyboardWire.u32(8)))
            }
            // 上下文变化已撤销 AI 时，同一帧仍需恢复 L1 才能按原候选上屏。
            if restoreView { try restoreL1(frame) }
        } catch let error as IOSHostError { lastError = .bridge(error) }
        catch let error as IOSAICoordinatorError { lastError = error }
        catch { lastError = .wire }
    }

    private func clearWork() {
        let hadWork = work != nil
        work = nil
        task?.cancel()
        task = nil
        runtime.invalidate()
        if hadWork { scheduleDidChange?() }
    }
    private func clearPublication() {
        promotion = nil
        promotionFrame = nil
        guard publication != nil else { return }
        publication = nil
        manualSupplements = false
        visibleSupplementLimit = 0
        publicationDidChange?()
    }
    private func replaceWakes(_ wakes: [IOSAIPendingWake]) {
        guard wakes != pendingWakes else { return }
        pendingWakes = wakes
        scheduleDidChange?()
    }
    private func fail(_ error: IOSAICoordinatorError) {
        lastError = error
        let hadWakes = !pendingWakes.isEmpty
        pendingWakes = []
        clearWork()
        clearPublication()
        if hadWakes { scheduleDidChange?() }
    }
    private func protect(_ operation: () throws -> Void) throws(IOSAICoordinatorError) {
        let failure: IOSAICoordinatorError
        do { try operation(); return }
        catch let error as IOSAICoordinatorError { failure = error }
        catch let error as IOSHostError { failure = .bridge(error) }
        catch { failure = .wire }
        failAndCancel(failure)
        throw failure
    }
}
