import Foundation

public enum VoiceHostState: Equatable, Sendable {
    case idle
    case preparing
    case capturing(preview: String)
    case finalizing(preview: String)
    case awaitingRefinement
    case publishing
    case completed(text: String?)
    case cancelled
    case failed(reason: String, text: String?)
}

@MainActor
public protocol VoiceRefinementLifecycle: AnyObject {
    func begin(requestID: UUID, take: VoiceTake, target: VoiceTargetToken)
    func cancel(requestID: UUID)
    func canUseResult(requestID: UUID) -> Bool
}

@MainActor
private final class VoiceCleanupOperation {
    let take: VoiceTake
    private var releasing = false
    private var waiters: [VoiceTake: VoiceCleanupRace] = [:]
    private(set) var released = false

    init(take: VoiceTake) {
        self.take = take
    }

    func addWaiter(for waitingTake: VoiceTake, race: VoiceCleanupRace) {
        if released { race.complete(cleanupFinished: true) }
        else { waiters[waitingTake] = race }
    }

    func hasWaiter(for waitingTake: VoiceTake) -> Bool { waiters[waitingTake] != nil }

    func removeWaiter(for waitingTake: VoiceTake) {
        waiters[waitingTake] = nil
    }

    func startNormalStop(
        provider: any SpeechProvider, capture: any AudioCapturing,
        didDrain: @escaping @MainActor (SpeechFailure?) -> Bool
    ) {
        Task {
            guard !releasing else { return }
            await capture.stop(take: take)
            guard !releasing, didDrain(capture.failure(for: take)) else { return }
            await provider.stop(take: take)
        }
    }

    func release(provider: (any SpeechProvider)?, capture: any AudioCapturing) {
        guard !releasing else { return }
        releasing = true
        Task { @MainActor in
            async let graph: Void = discardAudioGraph(capture, take: take)
            await provider?.cancel(take: take)
            await graph
            released = true
            let pending = waiters.values
            waiters.removeAll()
            pending.forEach { $0.complete(cleanupFinished: true) }
        }
    }
}

/// AVAudioEngine graph teardown is synchronous and can block. Keep that call off both the
/// main actor and Swift's cooperative executor; only its return acknowledges graph release.
func discardAudioGraph(_ capture: (any AudioCapturing)?, take: VoiceTake) async {
    guard let capture else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
            capture.cancel(take: take)
            continuation.resume()
        }
    }
}

private final class VoiceCleanupRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timeout: Task<Void, Never>?
    private var completed: Bool?

    func attach(_ continuation: CheckedContinuation<Bool, Never>) {
        let completed: Bool? = lock.withLock { () -> Bool? in
            if let completed { return completed }
            self.continuation = continuation
            return nil
        }
        if let completed { continuation.resume(returning: completed) }
    }

    func armTimeout(_ timeout: Task<Void, Never>) {
        let completed = lock.withLock {
            if completed != nil { return true }
            self.timeout = timeout
            return false
        }
        if completed { timeout.cancel() }
    }

    func complete(cleanupFinished: Bool) {
        let result: (CheckedContinuation<Bool, Never>?, Task<Void, Never>?) = lock.withLock {
            if completed != nil { return (nil, nil) }
            completed = cleanupFinished
            let continuation = self.continuation
            let timeout = self.timeout
            self.continuation = nil
            self.timeout = nil
            return (continuation, timeout)
        }
        result.1?.cancel()
        result.0?.resume(returning: cleanupFinished)
    }
}

@MainActor
public final class VoiceHost {
    public var settings: VoiceSettings
    public var configurationRevision: UInt64 = 0 {
        didSet {
            if session?.plan.mode == .cloud, session?.plan.revision != configurationRevision { cancel() }
        }
    }
    public private(set) var state: VoiceHostState = .idle {
        didSet {
            onStateChange?(state)
            for observer in stateObservers.values { observer(state) }
        }
    }
    public private(set) var currentTake: VoiceTake?
    func cleanupWaiterCount(for take: VoiceTake) -> Int {
        cleanupOperations.values.filter { $0.hasWaiter(for: take) }.count
    }
    func cleanupIsReleased(for take: VoiceTake) -> Bool {
        cleanupOperations[take]?.released ?? true
    }
    public var onStateChange: ((VoiceHostState) -> Void)?
    public var cloudAdmission: ((VoiceTake, VoiceRecognitionPlan) -> Bool)?
    private var cloudDeadline: (take: VoiceTake, milliseconds: UInt64)?

    public func remainingCloudMilliseconds(for take: VoiceTake) -> UInt64 {
        guard isCurrent(take), let cloudDeadline, cloudDeadline.take == take else { return 0 }
        let now = clock.nowMilliseconds
        return now < cloudDeadline.milliseconds ? cloudDeadline.milliseconds - now : 0
    }

    private func validateCloudAdmission(for take: VoiceTake, requireDeadline: Bool) -> Bool {
        guard let session, isCurrent(take) else { return false }
        guard session.plan.mode == .cloud, let cloudAdmission else { return true }
        guard cloudAdmission(take, session.plan) else {
            if isCurrent(take) { fail(reason: "audio_authorization") }
            return false
        }
        guard isCurrent(take) else { return false }
        if requireDeadline && remainingCloudMilliseconds(for: take) == 0 {
            fail(reason: "final_timeout")
            return false
        }
        return true
    }

    private var stateObservers: [UUID: (VoiceHostState) -> Void] = [:]

    private let bridge: any VoiceHostBridge
    private let capture: any AudioCapturing
    private let providerFactory: @MainActor (VoiceRecognitionPlan) throws -> any SpeechProvider
    private let environment: any VoiceEnvironment
    private let output: any VoiceTextOutput
    private let clock: any VoiceClock
    private let refiner: (any VoiceRefining)?
    private var session: VoiceSessionState?
    private var pipelineTask: Task<Void, Never>?
    private(set) var pipelineTake: VoiceTake?
    private var publicationTask: Task<Void, Never>?
    private var publicationTake: VoiceTake?
    private var cleanupOperations: [VoiceTake: VoiceCleanupOperation] = [:]
    private var recognitionTerminatedTake: VoiceTake?
    private var readiness: VoiceReadinessRecorder?
    private var generation: UInt64 = 0
    private lazy var executor = VoiceEffectExecutor(
        clock: clock,
        refiner: refiner
    )

    public func addStateObserver(_ observer: @escaping (VoiceHostState) -> Void) -> UUID {
        let id = UUID()
        stateObservers[id] = observer
        return id
    }

    public func removeStateObserver(_ id: UUID) {
        stateObservers.removeValue(forKey: id)
    }
    public convenience init(
        bridge: any VoiceHostBridge,
        capture: any AudioCapturing,
        provider: any SpeechProvider,
        environment: any VoiceEnvironment,
        output: any VoiceTextOutput,
        clock: any VoiceClock,
        refiner: (any VoiceRefining)?,
        settings: VoiceSettings
    ) {
        self.init(bridge: bridge, capture: capture, providerFactory: { plan in
            guard plan.mode == .system else { throw SpeechFailure.modelUnavailable }
            return provider
        }, environment: environment, output: output, clock: clock, refiner: refiner, settings: settings)
    }

    public init(
        bridge: any VoiceHostBridge,
        capture: any AudioCapturing,
        providerFactory: @escaping @MainActor (VoiceRecognitionPlan) throws -> any SpeechProvider,
        environment: any VoiceEnvironment,
        output: any VoiceTextOutput,
        clock: any VoiceClock,
        refiner: (any VoiceRefining)?,
        settings: VoiceSettings
    ) {
        self.bridge = bridge
        self.capture = capture
        self.providerFactory = providerFactory
        self.environment = environment
        self.output = output
        self.clock = clock
        self.refiner = refiner
        self.settings = settings
    }

    public func start() {
        pipelineTask?.cancel()
        pipelineTask = nil
        pipelineTake = nil
        publicationTask?.cancel()
        publicationTask = nil
        publicationTake = nil
        executor.cancelAll()
        generation &+= 1
        let intent = generation
        let secure = environment.isSecureInputEnabled()
        guard generation == intent else { return }
        guard !secure else {
            cancel()
            if generation == intent { state = .failed(reason: "secure_input", text: nil) }
            return
        }
        let target = environment.currentTarget()
        guard generation == intent else { return }
        guard let target else {
            cancel()
            if generation == intent { state = .failed(reason: "no_target", text: nil) }
            return
        }

        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: intent)
        let oldTake = currentTake
        if let oldTake { scheduleCancelCleanup(take: oldTake) }
        retireReadiness()
        currentTake = take
        session = VoiceSessionState(
            take: take,
            target: target,
            plan: VoiceRecognitionPlan(settings: settings, revision: configurationRevision)
        )
        if let oldTake {
            if let lifecycle = environment as? any VoiceTakeLifecycle {
                lifecycle.discardTake(oldTake)
            }
            _ = try? bridge.process(VoiceInput(take: oldTake, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
            _ = try? bridge.process(VoiceInput(take: oldTake, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
            if isCurrent(take) { state = .cancelled }
            guard isCurrent(take) else { return }
        }
        state = .preparing
        guard isCurrent(take) else { return }
        let cleanup = Array(cleanupOperations.values)
        let task = Task { @MainActor [weak self] in
            await self?.run(take: take, after: cleanup)
            return ()
        }
        pipelineTask = task
        pipelineTake = take
        do {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .start))
            guard isCurrent(take), pipelineTake == take else { return }
            consume(frame, take: take)
        } catch {
            guard isCurrent(take) else { return }
            fail(reason: "start_failed")
        }
    }

    public func stop() {
        guard let session, currentTake == session.take else { return }
        switch state {
        case .preparing:
            cancel()
        case .capturing:
            let take = session.take
            let stoppedAt = clock.nowMilliseconds
            guard validateTarget(for: take) else { return }
            state = .finalizing(preview: session.latestHypothesis)
            guard isCurrent(take) else { return }
            do {
                let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: stoppedAt, payload: session.finishPayload))
                guard isCurrent(take) else { return }
                if session.plan.mode == .cloud {
                    for case let .wakeAt(_, deadline) in frame.effects {
                        cloudDeadline = (take, deadline)
                        break
                    }
                }
                consume(frame, take: take)
                guard isCurrent(take), case .finalizing = state else { return }
                scheduleStopCleanup(take: take, effects: frame.effects)
            } catch {
                guard isCurrent(take) else { return }
                publishFallback(
                    for: take,
                    text: session.fallbackText,
                    terminalState: .failed(reason: "bridge_failed", text: session.fallbackText)
                )
            }
        case .finalizing, .awaitingRefinement, .publishing, .completed, .cancelled, .failed, .idle:
            break
        }
    }

    public func cancel() {
        let intent = generation
        let take = currentTake
        pipelineTask?.cancel()
        pipelineTask = nil
        pipelineTake = nil
        publicationTask?.cancel()
        publicationTask = nil
        publicationTake = nil
        executor.cancelAll()
        retireReadiness()
        if let take { scheduleCancelCleanup(take: take) }
        currentTake = nil
        session = nil
        if let take {
            if let lifecycle = environment as? any VoiceTakeLifecycle {
                lifecycle.discardTake(take)
            }
            _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
            _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
            if generation == intent, currentTake == nil { state = .cancelled }
        }
    }

    private func run(take: VoiceTake, after cleanup: [VoiceCleanupOperation]) async {
        defer {
            if pipelineTake == take {
                pipelineTask = nil
                pipelineTake = nil
            }
        }
        guard await waitForCleanup(cleanup, take: take), isCurrent(take) else { return }
        guard let session, session.take == take else { return }
        let locale = Locale(identifier: session.plan.localeIdentifier)
        if let lifecycle = environment as? any VoiceTakeLifecycle {
            let admitted = await lifecycle.admitTake(take)
            guard isCurrent(take) else { return }
            guard admitted else {
                fail(reason: "stale_take")
                return
            }
        }
        let permission = await environment.requestPermissions()
        guard isCurrent(take) else { return }
        guard permission == .authorized else {
            fail(reason: "permission_denied")
            return
        }
        do {
            guard validateTarget(for: take) else { return }
            let provider = try providerFactory(session.plan)
            guard isCurrent(take) else { return }
            self.session?.provider = provider
            let status = try await provider.prepare(locale: locale)
            guard isCurrent(take) else { return }
            guard status == .ready else {
                fail(reason: "model_unavailable")
                return
            }
            guard validateTarget(for: take) else { return }
            let clock = self.clock
            let recorder = VoiceReadinessRecorder(take: take, nowMilliseconds: { clock.nowMilliseconds })
            readiness = recorder
            if let reporting = capture as? any AudioReadinessReporting {
                reporting.onFirstAcceptedPCM = { [weak recorder] eventTake in
                    recorder?.record(.firstAcceptedPCM, take: eventTake)
                }
            }
            guard validateCloudAdmission(for: take, requireDeadline: false) else { return }
            let audio = try capture.start(take: take)
            guard validateTarget(for: take) else { return }
            let events = try await provider.start(take: take, locale: locale, audio: audio)
            guard validateTarget(for: take) else { return }
            let ready = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .ready))
            consume(ready, take: take)
            guard isCurrent(take) else { return }
            state = .capturing(preview: session.latestHypothesis)
            for await event in events {
                guard recognitionTerminatedTake != take, validateTarget(for: take) else { return }
                handle(event, take: take)
            }
            guard !Task.isCancelled, isCurrent(take), recognitionTerminatedTake != take else { return }
            switch state {
            case .preparing, .capturing:
                fail(reason: "speech_stream_ended")
            case .idle, .finalizing, .awaitingRefinement, .publishing, .completed, .cancelled, .failed:
                return
            }
        } catch is CancellationError {
            return
        } catch let failure as SpeechFailure {
            guard isCurrent(take) else { return }
            handleFailure(failure, take: take)
        } catch {
            guard isCurrent(take) else { return }
            handleFailure(.internalError(reason: String(describing: error)), take: take)
        }
    }

    private func scheduleStopCleanup(take: VoiceTake, effects: [VoiceEffect]) {
        guard cleanupOperations[take] == nil, let provider = session?.provider else { return }
        let operation = VoiceCleanupOperation(take: take)
        cleanupOperations[take] = operation
        operation.startNormalStop(provider: provider, capture: capture) { [weak self] failure in
            guard let self, self.validateTarget(for: take) else { return false }
            // The drain may resume before the due timer gets its turn on the main actor.
            for case let .wakeAt(generation, deadline) in effects where self.clock.nowMilliseconds >= deadline {
                self.process(.timerFired(generation: generation), take: take)
                return false
            }
            if let failure {
                self.handleFailure(failure, take: take)
                return false
            }
            self.session?.captureDrained = true
            return true
        }
    }

    private func scheduleCancelCleanup(take: VoiceTake) {
        let operation = cleanupOperations[take] ?? VoiceCleanupOperation(take: take)
        cleanupOperations[take] = operation
        operation.release(provider: session?.provider, capture: capture)
    }

    private func waitForCleanup(_ operations: [VoiceCleanupOperation], take: VoiceTake) async -> Bool {
        let deadline = clock.nowMilliseconds &+ 2_000
        for operation in operations {
            guard isCurrent(take) else { return false }
            if operation.released {
                removeCleanup(operation)
                continue
            }
            let race = VoiceCleanupRace()
            let finished = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    race.attach(continuation)
                    operation.addWaiter(for: take, race: race)
                    let timeout = Task { [clock, race] in
                        let now = clock.nowMilliseconds
                        if now < deadline { await clock.sleep(milliseconds: deadline - now) }
                        race.complete(cleanupFinished: false)
                    }
                    race.armTimeout(timeout)
                }
            } onCancel: {
                race.complete(cleanupFinished: false)
            }
            operation.removeWaiter(for: take)
            guard isCurrent(take) else { return false }
            if finished, operation.released, clock.nowMilliseconds < deadline {
                removeCleanup(operation)
                continue
            }
            fail(reason: "audio_cleanup_pending")
            return false
        }
        return isCurrent(take)
    }

    private func removeCleanup(_ operation: VoiceCleanupOperation) {
        guard cleanupOperations[operation.take] === operation else { return }
        cleanupOperations[operation.take] = nil
    }

    private func retireReadiness() {
        let summary = readiness?.retire()
        readiness = nil
        if let summary {
            voiceDiagnosticsLog.notice("voice readiness first_pcm_ms=\(summary.firstPCM, privacy: .public) first_preview_ms=\(summary.firstPreview, privacy: .public)")
        }
    }

    private func handle(_ event: SpeechEvent, take: VoiceTake) {
        guard isCurrent(take), session?.phase == .active else { return }
        switch event {
        case let .preview(eventTake, text):
            guard eventTake == take, session?.plan.mode != .cloud else { return }
            updateHypothesis(text, take: take, payload: .hypothesis(text))
        case let .stable(eventTake, text):
            guard eventTake == take, session?.plan.mode != .cloud else { return }
            updateCommitted(text, take: take)
        case let .final(eventTake, text):
            guard eventTake == take else { return }
            recognitionTerminatedTake = take
            if session?.plan.mode != .system {
                guard session?.captureDrained == true, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    fail(reason: "missing_final")
                    return
                }
            }
            guard validateCloudAdmission(for: take, requireDeadline: true) else { return }
            processFinal(text, take: take)
        case let .failed(eventTake, failure):
            guard eventTake == take else { return }
            recognitionTerminatedTake = take
            handleFailure(failure, take: take)
        }
    }

    private func updateHypothesis(_ text: String, take: VoiceTake, payload: VoicePayload) {
        guard var session, session.take == take else { return }
        guard text.hasPrefix(session.committed) else { return }
        if !text.isEmpty { readiness?.record(.firstPreview, take: take) }
        session.latestHypothesis = text
        self.session = session
        if case .finalizing = state {
            state = .finalizing(preview: text)
        } else {
            state = .capturing(preview: text)
        }
        guard isCurrent(take) else { return }
        process(payload, take: take)
    }

    private func updateCommitted(_ text: String, take: VoiceTake) {
        guard var session, session.take == take else { return }
        guard text.hasPrefix(session.committed) else { return }
        session.committed = text
        if !session.latestHypothesis.hasPrefix(text) {
            session.latestHypothesis = text
        }
        self.session = session
        process(.committed(text), take: take)
    }

    private func processFinal(_ text: String, take: VoiceTake) {
        guard var session, session.take == take else { return }
        session.rawFinal = text
        session.latestHypothesis = text.isEmpty ? session.latestHypothesis : text
        self.session = session
        do {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .final(text)))
            consume(frame, take: take)
        } catch {
            guard isCurrent(take) else { return }
            guard session.plan.mode == .system else {
                fail(reason: "bridge_failed")
                return
            }
            publishFallback(
                for: take,
                text: text,
                terminalState: .failed(reason: "bridge_failed", text: text)
            )
        }
    }

    private func process(_ payload: VoicePayload, take: VoiceTake) {
        guard isCurrent(take) else { return }
        do {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: payload))
            consume(frame, take: take)
        } catch {
            guard isCurrent(take) else { return }
            if case .refine = payload, session?.phase == .refining, let raw = session?.rawFinal {
                publishFallback(for: take, text: raw, terminalState: .failed(reason: "bridge_failed", text: raw))
            } else {
                fail(reason: "bridge_failed")
            }
        }
    }

    private func consume(_ frame: VoiceFrame, take: VoiceTake) {
        guard isCurrent(take), (frame.take == nil || frame.take == take) else { return }
        if let preview = frame.preview, var session, session.take == take, session.plan.mode != .cloud,
           preview.hasPrefix(session.committed) {
            session.latestHypothesis = preview
            self.session = session
        }
        if frame.state == .finalizing { state = .finalizing(preview: session?.latestHypothesis ?? "") }
        guard isCurrent(take) else { return }
        executor.onTimer = { [weak self] generation in
            guard let self, self.isCurrent(take) else { return }
            self.process(.timerFired(generation: generation), take: take)
        }
        executor.onResult = { [weak self] result in
            guard let self,
                  result.take.generation == take.generation,
                  self.isCurrent(result.take) else { return }
            self.deliver(result)
        }
        executor.execute(frame.effects, take: take, target: session?.target ?? VoiceTargetToken())
        guard isCurrent(take) else { return }
        if case .rejected = frame.outcome,
           let session,
           session.phase == .refining,
           let raw = session.rawFinal {
            publishFallback(for: take, text: raw, terminalState: .completed(text: raw))
            return
        }
        // A dropped input (e.g. the finish timer firing while refinement runs) changes nothing; its
        // `terminal` flag only echoes the already-sealed recognition session and must not end the take.
        if case .dropped = frame.outcome { return }
        guard frame.terminal else { return }
        if session?.plan.mode != .system, frame.state == .failed || frame.finalSource == .previewFallback {
            fail(reason: frame.failure?.code ?? "missing_final")
            return
        }
        if let final = frame.final, !final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if frame.finalSource == .refined || frame.finalSource == .refineFallback {
                publish(final, take: take)
            } else {
                settleRaw(final, take: take)
            }
            return
        }
        if frame.state == .failed {
            publishFallback(
                for: take,
                text: session?.fallbackText,
                terminalState: .completed(text: session?.fallbackText)
            )
            return
        }
        completeWithoutOutput(take: take)
    }

    private func deliver(_ result: VoiceProviderResult) {
        guard let session,
              session.take == result.take,
              result.take.generation == session.take.generation,
              session.phase == .refining else { return }
        do {
            let frame = try bridge.deliver(result)
            consume(frame, take: result.take)
        } catch {
            publishFallback(
                for: result.take,
                text: session.rawFinal ?? session.fallbackText,
                terminalState: .failed(reason: "bridge_failed", text: session.rawFinal ?? session.fallbackText)
            )
        }
    }

    private func settleRaw(_ text: String, take: VoiceTake) {
        guard var session, session.take == take, session.phase == .active else { return }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        session.rawFinal = raw
        if raw.isEmpty {
            self.session = session
            completeWithoutOutput(take: take)
            return
        }
        self.session = session
        if session.plan.refinementEnabled, refiner != nil {
            session.phase = .refining
            self.session = session
            state = .awaitingRefinement
            guard isCurrent(take) else { return }
            process(.refine(text: raw, localeIdentifier: session.plan.localeIdentifier), take: take)
            return
        }
        publish(raw, take: take)
    }

    private func publishFallback(for take: VoiceTake, text: String?, terminalState: VoiceHostState) {
        guard isCurrent(take) else { return }
        guard let text else {
            finish(take: take, state: terminalState)
            return
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            finish(take: take, state: terminalState)
            return
        }
        stopActiveWork(take: take)
        publish(value, take: take, terminalState: terminalState)
    }

    private func stopActiveWork(take: VoiceTake) {
        guard isCurrent(take) else { return }
        pipelineTask?.cancel()
        pipelineTask = nil
        pipelineTake = nil
        publicationTask?.cancel()
        publicationTask = nil
        publicationTake = nil
        executor.cancelAll()
        scheduleCancelCleanup(take: take)
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
    }

    private func publish(_ text: String, take: VoiceTake, terminalState: VoiceHostState? = nil) {
        guard let session, session.take == take, session.phase != .done,
              session.phase != .publishing else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            completeWithoutOutput(take: take)
            return
        }
        guard validateTarget(for: take) else { return }
        var publishing = session
        publishing.phase = .publishing
        self.session = publishing
        let target = session.target
        let task = Task { @MainActor [weak self] in
            await self?.runPublication(
                value,
                take: take,
                target: target,
                terminalState: terminalState
            )
            return ()
        }
        publicationTask = task
        publicationTake = take
        state = .publishing
    }

    private func runPublication(
        _ value: String,
        take: VoiceTake,
        target: VoiceTargetToken,
        terminalState: VoiceHostState?
    ) async {
        guard !Task.isCancelled, isCurrent(take), publicationTake == take,
              session?.phase == .publishing else { return }
        let secure = environment.isSecureInputEnabled()
        let currentTarget = environment.currentTarget()
        guard isCurrent(take) else { return }
        guard !secure, currentTarget == target else {
            cancel()
            return
        }
        guard validateCloudAdmission(for: take, requireDeadline: true) else { return }
        let result = await output.publish(value, context: VoiceOutputContext(take: take, target: target))
        guard !Task.isCancelled,
              isCurrent(take),
              currentTake?.generation == take.generation,
              session?.phase == .publishing else { return }
        publicationTask = nil
        publicationTake = nil
        switch result {
        case .accepted:
            finish(take: take, state: terminalState ?? .completed(text: value))
        case let .failed(reason):
            finish(take: take, state: .failed(reason: reason, text: value))
        }
    }

    private func completeWithoutOutput(take: VoiceTake) {
        guard isCurrent(take) else { return }
        finish(take: take, state: .completed(text: nil))
    }

    private func handleFailure(_ failure: SpeechFailure, take: VoiceTake) {
        let reason: String
        switch failure {
        case .permissionDenied: reason = "permission_denied"
        case .modelUnavailable: reason = "model_unavailable"
        case .audio: reason = "audio"
        case let .recognition(value): reason = value
        case .backpressure: reason = "backpressure"
        case .cancelled: cancel(); return
        case let .internalError(value): reason = value
        }
        publishFallback(
            for: take,
            text: session?.fallbackText,
            terminalState: .failed(reason: reason, text: session?.fallbackText)
        )
    }

    private func fail(reason: String) {
        if let take = currentTake { finish(take: take, state: .failed(reason: reason, text: nil)) }
        else { state = .failed(reason: reason, text: nil) }
    }

    private func finish(take: VoiceTake, state: VoiceHostState) {
        guard isCurrent(take) else { return }
        session?.phase = .done
        pipelineTask?.cancel()
        pipelineTask = nil
        pipelineTake = nil
        publicationTask?.cancel()
        publicationTask = nil
        publicationTake = nil
        executor.cancelAll()
        retireReadiness()
        scheduleCancelCleanup(take: take)
        currentTake = nil
        session = nil
        if let lifecycle = environment as? any VoiceTakeLifecycle {
            lifecycle.discardTake(take)
        }
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
        if generation == take.generation, currentTake == nil { self.state = state }
    }

    private func validateTarget(for take: VoiceTake) -> Bool {
        guard isCurrent(take) else { return false }
        let secure = environment.isSecureInputEnabled()
        let target = environment.currentTarget()
        guard isCurrent(take) else { return false }
        if secure { fail(reason: "secure_input"); return false }
        guard target == session?.target else { cancel(); return false }
        return true
    }

    private func isCurrent(_ take: VoiceTake) -> Bool { currentTake == take && session?.take == take }
}
