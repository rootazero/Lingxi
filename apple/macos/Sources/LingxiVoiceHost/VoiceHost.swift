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
}

private final class VoiceCleanupOperation: @unchecked Sendable {
    private let lock = NSLock()
    private let normalStopExpected: Bool
    private var normalFinished: Bool
    private var cancelRequested = false
    private var cancelFinished = false
    private var continuation: CheckedContinuation<Void, Never>?

    init(normalStopExpected: Bool) {
        self.normalStopExpected = normalStopExpected
        normalFinished = !normalStopExpected
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                if isFinishedLocked { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func startNormalStop(provider: any SpeechProvider, capture: any AudioCapturing, take: VoiceTake) {
        Task { [self] in
            await provider.stop(take: take)
            await capture.stop(take: take)
            lock.withLock { normalFinished = true }
            resumeIfFinished()
        }
    }

    func cancel(provider: any SpeechProvider, capture: any AudioCapturing, take: VoiceTake) {
        let shouldStart = lock.withLock {
            guard !cancelRequested else { return false }
            cancelRequested = true
            return true
        }
        guard shouldStart else { return }
        Task { [self] in
            await provider.cancel(take: take)
            if !normalStopExpected { await capture.stop(take: take) }
            lock.withLock { cancelFinished = true }
            resumeIfFinished()
        }
    }

    private var isFinishedLocked: Bool {
        normalFinished && (!cancelRequested || cancelFinished)
    }

    private func resumeIfFinished() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            guard isFinishedLocked else { return nil }
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume()
    }
}

private final class VoiceCleanupRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func complete(cleanupFinished: Bool) {
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: cleanupFinished)
    }
}

@MainActor
public final class VoiceHost {
    public var settings: VoiceSettings
    public private(set) var state: VoiceHostState = .idle {
        didSet {
            onStateChange?(state)
            for observer in stateObservers.values { observer(state) }
        }
    }
    public private(set) var currentTake: VoiceTake?
    public var onStateChange: ((VoiceHostState) -> Void)?

    private var stateObservers: [UUID: (VoiceHostState) -> Void] = [:]

    private let bridge: any VoiceHostBridge
    private let capture: any AudioCapturing
    private let provider: any SpeechProvider
    private let environment: any VoiceEnvironment
    private let output: any VoiceTextOutput
    private let clock: any VoiceClock
    private let refiner: (any VoiceRefining)?
    private var session: VoiceSessionState?
    private var pipelineTask: Task<Void, Never>?
    private var publicationTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?
    private var cleanupOperation: VoiceCleanupOperation?
    private var recognitionTerminatedTake: VoiceTake?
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
    public init(
        bridge: any VoiceHostBridge,
        capture: any AudioCapturing,
        provider: any SpeechProvider,
        environment: any VoiceEnvironment,
        output: any VoiceTextOutput,
        clock: any VoiceClock,
        refiner: (any VoiceRefining)?,
        settings: VoiceSettings,
        refinementTimeoutMilliseconds: UInt64 = 750
    ) {
        self.bridge = bridge
        self.capture = capture
        self.provider = provider
        self.environment = environment
        self.output = output
        self.clock = clock
        self.refiner = refiner
        self.settings = settings
        _ = refinementTimeoutMilliseconds
    }

    public func start() {
        cancel()
        let cleanup = cleanupTask
        guard !environment.isSecureInputEnabled() else {
            state = .failed(reason: "secure_input", text: nil)
            return
        }
        guard let target = environment.currentTarget() else {
            state = .failed(reason: "no_target", text: nil)
            return
        }

        generation &+= 1
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: generation)
        currentTake = take
        session = VoiceSessionState(
            take: take,
            target: target,
            settings: settings,
            locale: Locale(identifier: settings.selectedLocaleIdentifier)
        )
        state = .preparing
        do {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .start))
            consume(frame, take: take)
        } catch {
            fail(reason: "start_failed")
            return
        }
        let task = Task { @MainActor [weak self] in
            await self?.run(take: take, after: cleanup)
            return ()
        }
        pipelineTask = task
    }

    public func stop() {
        guard let session, currentTake == session.take else { return }
        switch state {
        case .preparing:
            cancel()
        case .capturing:
            state = .finalizing(preview: session.latestHypothesis)
            do {
                let frame = try bridge.process(VoiceInput(take: session.take, nowMilliseconds: clock.nowMilliseconds, payload: .finish))
                consume(frame, take: session.take)
            } catch {
                publishFallback(
                    for: session.take,
                    text: session.fallbackText,
                    terminalState: .failed(reason: "bridge_failed", text: session.fallbackText)
                )
            }
            scheduleStopCleanup(take: session.take)
        case .finalizing, .awaitingRefinement, .publishing, .completed, .cancelled, .failed, .idle:
            break
        }
    }

    public func cancel() {
        let take = currentTake
        pipelineTask?.cancel()
        pipelineTask = nil
        publicationTask?.cancel()
        publicationTask = nil
        executor.cancelAll()
        if let take {
            if let lifecycle = environment as? any VoiceTakeLifecycle {
                lifecycle.discardTake(take)
            }
            invalidate(take)
            _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
            _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
        }
        if let take {
            scheduleCancelCleanup(take: take)
        }
        session = nil
        currentTake = nil
        if take != nil { state = .cancelled }
    }

    private func run(take: VoiceTake, after cleanup: Task<Void, Never>?) async {
        guard await waitForCleanup(cleanup, take: take), isCurrent(take) else { return }
        guard let session, session.take == take else { return }
        let locale = session.locale
        if let lifecycle = environment as? any VoiceTakeLifecycle,
           !(await lifecycle.admitTake(take)) {
            fail(reason: "stale_take")
            return
        }
        let permission = await environment.requestPermissions()
        guard isCurrent(take) else { return }
        guard permission == .authorized else {
            fail(reason: "permission_denied")
            return
        }
        do {
            let status = try await provider.prepare(locale: locale)
            guard isCurrent(take) else { return }
            guard status == .ready else {
                fail(reason: "model_unavailable")
                return
            }
            guard !environment.isSecureInputEnabled() else {
                fail(reason: "secure_input")
                return
            }
            let audio = try capture.start(take: take)
            guard isCurrent(take) else { return }
            guard !environment.isSecureInputEnabled() else {
                fail(reason: "secure_input")
                return
            }
            let events = try await provider.start(take: take, locale: locale, audio: audio)
            guard isCurrent(take) else { return }
            let ready = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .ready))
            consume(ready, take: take)
            guard isCurrent(take) else { return }
            state = .capturing(preview: session.latestHypothesis)
            for await event in events {
                guard isCurrent(take) else { return }
                handle(event, take: take)
            }
            guard !Task.isCancelled, isCurrent(take), recognitionTerminatedTake != take else { return }
            switch state {
            case .preparing, .capturing, .finalizing:
                fail(reason: "speech_stream_ended")
            case .idle, .awaitingRefinement, .publishing, .completed, .cancelled, .failed:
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

    private func scheduleStopCleanup(take: VoiceTake) {
        guard cleanupOperation == nil else { return }
        let operation = VoiceCleanupOperation(normalStopExpected: true)
        cleanupOperation = operation
        cleanupTask = Task { await operation.wait() }
        operation.startNormalStop(provider: provider, capture: capture, take: take)
    }

    private func scheduleCancelCleanup(take: VoiceTake) {
        capture.cancel(take: take)
        if let cleanupOperation {
            cleanupOperation.cancel(provider: provider, capture: capture, take: take)
            return
        }
        let operation = VoiceCleanupOperation(normalStopExpected: false)
        cleanupOperation = operation
        cleanupTask = Task { await operation.wait() }
        operation.cancel(provider: provider, capture: capture, take: take)
    }

    private func waitForCleanup(_ cleanup: Task<Void, Never>?, take: VoiceTake) async -> Bool {
        guard let cleanup else { return true }
        let finished = await withCheckedContinuation { continuation in
            let race = VoiceCleanupRace(continuation: continuation)
            let timeout = Task { [clock, race] in
                await clock.sleep(milliseconds: 2_000)
                race.complete(cleanupFinished: false)
            }
            Task { [cleanup, race, timeout] in
                await cleanup.value
                race.complete(cleanupFinished: true)
                timeout.cancel()
            }
        }
        if finished {
            cleanupTask = nil
            cleanupOperation = nil
            return true
        }
        guard isCurrent(take) else { return false }
        fail(reason: "audio_cleanup_pending")
        return false
    }

    private func handle(_ event: SpeechEvent, take: VoiceTake) {
        guard isCurrent(take) else { return }
        switch event {
        case let .preview(eventTake, text):
            guard eventTake == take else { return }
            updateHypothesis(text, take: take, payload: .hypothesis(text))
        case let .stable(eventTake, text):
            guard eventTake == take else { return }
            updateCommitted(text, take: take)
        case let .final(eventTake, text):
            guard eventTake == take else { return }
            recognitionTerminatedTake = take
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
        session.latestHypothesis = text
        self.session = session
        if case .finalizing = state {
            state = .finalizing(preview: text)
        } else {
            state = .capturing(preview: text)
        }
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
            publishFallback(
                for: take,
                text: text,
                terminalState: .failed(reason: "bridge_failed", text: text)
            )
        }
    }

    private func process(_ payload: VoicePayload, take: VoiceTake) {
        do {
            let frame = try bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: payload))
            consume(frame, take: take)
        } catch {
            fail(reason: "bridge_failed")
        }
    }

    private func consume(_ frame: VoiceFrame, take: VoiceTake) {
        guard isCurrent(take), (frame.take == nil || frame.take == take) else { return }
        if let preview = frame.preview, var session, session.take == take,
           preview.hasPrefix(session.committed) {
            session.latestHypothesis = preview
            self.session = session
        }
        if frame.state == .finalizing { state = .finalizing(preview: session?.latestHypothesis ?? "") }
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
        if session.settings.refinementEnabled, refiner != nil {
            session.phase = .refining
            self.session = session
            state = .awaitingRefinement
            process(.refine(text: raw, localeIdentifier: session.settings.selectedLocaleIdentifier), take: take)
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
        publicationTask?.cancel()
        publicationTask = nil
        executor.cancelAll()
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
        scheduleCancelCleanup(take: take)
    }

    private func publish(_ text: String, take: VoiceTake, terminalState: VoiceHostState? = nil) {
        guard let session, session.take == take, session.phase != .done else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            completeWithoutOutput(take: take)
            return
        }
        guard !environment.isSecureInputEnabled(), environment.currentTarget() == session.target else {
            cancel()
            return
        }
        var publishing = session
        publishing.phase = .publishing
        self.session = publishing
        state = .publishing
        let task = Task { @MainActor [weak self] in
            await self?.runPublication(
                value,
                take: take,
                target: session.target,
                terminalState: terminalState
            )
            return ()
        }
        publicationTask = task
    }

    private func runPublication(
        _ value: String,
        take: VoiceTake,
        target: VoiceTargetToken,
        terminalState: VoiceHostState?
    ) async {
        let result = await output.publish(value, context: VoiceOutputContext(take: take, target: target))
        guard !Task.isCancelled,
              isCurrent(take),
              currentTake?.generation == take.generation,
              session?.phase == .publishing else { return }
        publicationTask = nil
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
        publicationTask?.cancel()
        publicationTask = nil
        executor.cancelAll()
        scheduleCancelCleanup(take: take)
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .cancel))
        _ = try? bridge.process(VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: .dispose))
        self.state = state
        currentTake = nil
        session = nil
    }

    private func invalidate(_ take: VoiceTake) {
        guard isCurrent(take) else { return }
        switch session?.phase {
        case .active, .refining, .publishing:
            session = nil
            currentTake = nil
        case .done, nil:
            break
        }
    }

    private func isCurrent(_ take: VoiceTake) -> Bool { currentTake == take && session?.take == take }
}
