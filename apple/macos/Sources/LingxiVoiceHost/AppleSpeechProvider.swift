import Foundation

/// Native Apple Speech provider. One take at a time; each take gets its own event stream with no
/// shared replay. Every await is followed by an identity check (take + generation), so a cancelled
/// or superseded take can never activate, finalize, or publish again.
public actor AppleSpeechProvider: SpeechProvider {
    private enum TakePhase {
        case running
        case finalizing
    }

    private struct StartingTake {
        let take: VoiceTake
        let generation: UInt64
        var task: Task<any SpeechRecognitionSession, Error>?
    }

    private struct TakeRelease {
        let id: UUID
        let task: Task<Void, Never>
        var cancelWaiters = 0
    }

    private struct ActiveTake {
        let take: VoiceTake
        let generation: UInt64
        let session: any SpeechRecognitionSession
        let continuation: AsyncStream<SpeechEvent>.Continuation
        var resultTask: Task<Void, Never>?
        var phase = TakePhase.running
        var resultFailure: SpeechFailure?
        var transcript = SpeechTranscript()
        var lastPreview = ""
        var lastStable = ""
    }

    /// Bounded per-take event buffer. `bufferingNewest` may evict obsolete preview/stable events for
    /// a slow consumer, but the single terminal event is always the newest yield, so it is retained.
    static let eventBufferLimit = 64

    private let backend: any SpeechRecognitionBackend
    private let modelController: SpeechModelController
    private let privacyRouter: AppleTranscriberRouter?
    private let audioCapture: (any AudioCapturing)?
    private var activeTake: ActiveTake?
    private var startingTake: StartingTake?
    private var preparedLocaleIdentifier: String?
    private var releases: [VoiceTake: TakeRelease] = [:]
    private var lastRetiredTake: VoiceTake?
    private var prepareGeneration: UInt64 = 0
    private var startGeneration: UInt64 = 0

    var startIntentCount: UInt64 { startGeneration }
    var pendingReleaseCount: Int { releases.count }
    func cancelWaiterCount(for take: VoiceTake) -> Int { releases[take]?.cancelWaiters ?? 0 }

    public init(
        backend: any SpeechRecognitionBackend = AppleSpeechRecognitionBackend(),
        modelController: SpeechModelController = SpeechModelController(),
        audioCapture: (any AudioCapturing)? = nil
    ) {
        self.backend = backend
        self.modelController = modelController
        self.audioCapture = audioCapture
        privacyRouter = nil
    }

    /// Preflight may only use an already installed module. Its stream carries failures only.
    init(privacyRouter: AppleTranscriberRouter, backend: any SpeechRecognitionBackend) {
        self.privacyRouter = privacyRouter
        self.backend = backend
        modelController = SpeechModelController()
        audioCapture = nil
    }

    private func canonicalLocale(for locale: Locale) async -> Locale? {
        if let privacyRouter {
            guard let route = await privacyRouter.route(for: locale), route.isInstalled else { return nil }
            return route.locale
        }
        return await modelController.canonicalLocale(for: locale)
    }

    public var isActive: Bool {
        activeTake != nil
    }

    var isStarting: Bool {
        startingTake != nil
    }

    /// Resolves the canonical locale and ensures its offline model is installed.
    /// A newer preparation invalidates the older result, independently of take cancellation.
    /// A shared AssetInventory download may still complete; it never activates a take.
    public func prepare(locale: Locale) async throws -> SpeechModelStatus {
        prepareGeneration &+= 1
        let generation = prepareGeneration
        guard let canonical = await canonicalLocale(for: locale) else {
            guard prepareGeneration == generation else { throw SpeechFailure.cancelled }
            return .unavailable(reason: "unsupported locale")
        }
        let modelStatus = privacyRouter == nil ? try await modelController.prepare(locale: canonical) : .ready
        guard prepareGeneration == generation else { throw SpeechFailure.cancelled }
        guard modelStatus == .ready else { return modelStatus }
        let backendStatus = try await backend.prepare(locale: canonical)
        guard prepareGeneration == generation else { throw SpeechFailure.cancelled }
        if backendStatus == .ready {
            preparedLocaleIdentifier = canonical.identifier
        }
        return backendStatus
    }

    /// Precondition: `prepare(locale:)` returned `.ready` for an equivalent locale; otherwise this
    /// throws `.modelUnavailable` without starting the native analyzer. A newer `start` supersedes an
    /// in-flight one; the superseded call throws `.cancelled` and its native session is cancelled.
    public func start(
        take: VoiceTake,
        locale: Locale,
        audio: AsyncStream<AudioSegment>
    ) async throws -> AsyncStream<SpeechEvent> {
        // The dispatch task carries pre-registration cancellation across the actor hop.
        // Reject it (and duplicate registrations) before advancing the current intent.
        guard !Task.isCancelled, lastRetiredTake != take,
              releases[take] == nil, startingTake?.take != take else { throw SpeechFailure.cancelled }
        guard activeTake == nil else {
            throw SpeechFailure.internalError(reason: "speech take already active")
        }
        startGeneration &+= 1
        let generation = startGeneration
        if let previousStart = startingTake { _ = beginRelease(take: previousStart.take) }
        startingTake = StartingTake(take: take, generation: generation)
        let pendingReleases = releases.values.map(\.task)
        for release in pendingReleases { await release.value }
        try checkStart(take: take, generation: generation)

        let canonical = await canonicalLocale(for: locale)
        try checkStart(take: take, generation: generation)
        guard let canonical, preparedLocaleIdentifier == canonical.identifier else {
            startingTake = nil
            lastRetiredTake = take
            throw SpeechFailure.modelUnavailable
        }

        let backend = backend
        let startTask = Task<any SpeechRecognitionSession, Error> {
            try await backend.start(locale: canonical, audio: audio)
        }
        startingTake?.task = startTask
        let started = await withTaskCancellationHandler {
            await startTask.result
        } onCancel: {
            startTask.cancel()
            Task { await self.releaseCancelledStart(take: take, generation: generation) }
        }
        try checkStart(take: take, generation: generation)
        startingTake = nil
        switch started {
        case let .success(session):
            return activate(take: take, generation: generation, session: session)
        case let .failure(error):
            lastRetiredTake = take
            throw mapFailure(error)
        }
    }

    /// After the caller closes input, finalizes the analyzer, drains results, then publishes
    /// exactly one take-level `.final`. A second stop, or a stop after cancel, is a no-op.
    public func stop(take: VoiceTake) async {
        _ = await finish(take: take)
    }

    func finishPrivacyCheck(take: VoiceTake) async -> SpeechTranscript? {
        guard privacyRouter != nil else { return nil }
        return await finish(take: take)
    }

    private func finish(take: VoiceTake) async -> SpeechTranscript? {
        guard var active = activeTake, active.take == take,
              active.generation == startGeneration, active.phase == .running else { return nil }
        let generation = active.generation
        active.phase = .finalizing
        activeTake = active

        let finalized = await finalize(active.session)
        guard currentActive(take: take, generation: generation) != nil else { return nil }
        if case let .failure(failure) = finalized {
            await fail(take: take, generation: generation, failure: failure)
            return nil
        }
        await currentActive(take: take, generation: generation)?.resultTask?.value
        guard let drained = currentActive(take: take, generation: generation) else { return nil }
        if let failure = drained.resultFailure {
            await fail(take: take, generation: generation, failure: failure)
            return nil
        }
        // The terminal yield is the newest element, so `bufferingNewest` cannot evict it.
        if privacyRouter == nil, case .terminated = drained.continuation.yield(.final(take, drained.transcript.finalText)) {
            await beginRelease(take: take)?.value
            return nil
        }
        activeTake = nil
        lastRetiredTake = take
        drained.continuation.finish()
        return drained.transcript
    }

    /// Cancel releases registered startup or finalization for this take only. The
    /// caller cancels the task invoking `start` to fence work still queued before registration.
    public func cancel(take: VoiceTake) async {
        guard let release = beginRelease(take: take) else { return }
        releases[take]?.cancelWaiters += 1
        await release.value
    }

    private func activate(
        take: VoiceTake,
        generation: UInt64,
        session: any SpeechRecognitionSession
    ) -> AsyncStream<SpeechEvent> {
        let (events, continuation) = AsyncStream<SpeechEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.eventBufferLimit)
        )
        continuation.onTermination = { [weak self] reason in
            guard case .cancelled = reason, let self else { return }
            Task { await self.consumerDidLeave(take: take, generation: generation) }
        }
        activeTake = ActiveTake(take: take, generation: generation, session: session, continuation: continuation)
        activeTake?.resultTask = Task {
            await self.consumeResults(take: take, generation: generation, results: session.results)
        }
        return events
    }

    private func consumeResults(
        take: VoiceTake,
        generation: UInt64,
        results: AsyncThrowingStream<SpeechRecognitionResult, Error>
    ) async {
        do {
            for try await result in results {
                guard apply(result, take: take, generation: generation) else { return }
            }
            guard let active = currentActive(take: take, generation: generation),
                  active.phase != .finalizing
            else { return }
            await fail(take: take, generation: generation, failure: unexpectedEndFailure(take: take, error: nil))
        } catch {
            guard var active = currentActive(take: take, generation: generation) else { return }
            if active.phase == .finalizing {
                active.resultFailure = mapFailure(error)
                activeTake = active
                return
            }
            await fail(take: take, generation: generation, failure: unexpectedEndFailure(take: take, error: error))
        }
    }

    /// Returns false when the take is gone, so the consumer loop stops forwarding late results.
    private func apply(_ result: SpeechRecognitionResult, take: VoiceTake, generation: UInt64) -> Bool {
        guard var active = currentActive(take: take, generation: generation) else { return false }
        active.transcript.apply(result)
        if privacyRouter != nil {
            activeTake = active
            return true
        }
        let stableText = active.transcript.finalText
        let previewText = active.transcript.previewText
        var events: [SpeechEvent] = []
        if result.isFinal, stableText != active.lastStable, !stableText.isEmpty {
            events.append(.stable(take, stableText))
            active.lastStable = stableText
        }
        if previewText != active.lastPreview, !previewText.isEmpty {
            events.append(.preview(take, previewText))
            active.lastPreview = previewText
        }
        activeTake = active
        let terminated = events.contains { event in
            if case .terminated = active.continuation.yield(event) { return true }
            return false
        }
        guard terminated else { return true }
        Task { await self.consumerDidLeave(take: take, generation: generation) }
        return false
    }

    /// The event consumer went away: release the native session for this take only.
    private func consumerDidLeave(take: VoiceTake, generation: UInt64) async {
        guard currentActive(take: take, generation: generation) != nil else { return }
        await beginRelease(take: take)?.value
    }

    /// Publishes one terminal failure and tears down the native session.
    private func fail(take: VoiceTake, generation: UInt64, failure: SpeechFailure) async {
        guard let active = currentActive(take: take, generation: generation) else { return }
        _ = active.continuation.yield(.failed(take, failure))
        await beginRelease(take: take)?.value
    }

    private func finalize(_ session: any SpeechRecognitionSession) async -> Result<Void, SpeechFailure> {
        do {
            try await session.finalizeAndFinishThroughEndOfInput()
            return .success(())
        } catch {
            return .failure(mapFailure(error))
        }
    }

    private func unexpectedEndFailure(take: VoiceTake, error: Error?) -> SpeechFailure {
        if audioCapture?.backpressure(for: take) != nil { return .backpressure }
        guard let error else { return .recognition(reason: "recognition stream ended unexpectedly") }
        return mapFailure(error)
    }

    private func currentActive(take: VoiceTake, generation: UInt64) -> ActiveTake? {
        guard let activeTake, activeTake.take == take, activeTake.generation == generation else { return nil }
        return activeTake
    }

    private func isCurrentStart(take: VoiceTake, generation: UInt64) -> Bool {
        startGeneration == generation && startingTake?.take == take &&
            startingTake?.generation == generation
    }

    private func checkStart(take: VoiceTake, generation: UInt64) throws {
        guard isCurrentStart(take: take, generation: generation) else { throw SpeechFailure.cancelled }
        if Task.isCancelled {
            releaseCancelledStart(take: take, generation: generation)
            throw SpeechFailure.cancelled
        }
    }

    private func releaseCancelledStart(take: VoiceTake, generation: UInt64) {
        guard isCurrentStart(take: take, generation: generation) else { return }
        _ = beginRelease(take: take)
    }

    /// Registers native release before any suspension. Every later cancel or consumer exit joins
    /// this same operation instead of mistaking cleared publication state for released hardware.
    private func beginRelease(take: VoiceTake) -> Task<Void, Never>? {
        if let release = releases[take] { return release.task }
        let starting = startingTake?.take == take ? startingTake : nil
        let active = activeTake?.take == take ? activeTake : nil
        guard starting != nil || active != nil else { return nil }
        lastRetiredTake = take
        if starting != nil { startingTake = nil }
        if active != nil { activeTake = nil }
        starting?.task?.cancel()
        active?.continuation.finish()
        active?.resultTask?.cancel()

        let id = UUID()
        let task = Task { [weak self] in
            if let task = starting?.task, case let .success(session) = await task.result {
                await session.cancelAndFinishNow()
            }
            if let active {
                await active.session.cancelAndFinishNow()
            }
            await self?.finishRelease(take: take, id: id)
        }
        releases[take] = TakeRelease(id: id, task: task)
        return task
    }

    private func finishRelease(take: VoiceTake, id: UUID) {
        guard releases[take]?.id == id else { return }
        releases[take] = nil
    }

    private func mapFailure(_ error: Error) -> SpeechFailure {
        if let failure = error as? SpeechFailure { return failure }
        if error is CancellationError { return .cancelled }
        guard let backendError = error as? SpeechRecognitionBackendError else {
            return .recognition(reason: String(describing: error))
        }
        switch backendError {
        case .incompatibleAudioFormat:
            return .audio
        case .backpressure:
            return .backpressure
        case .unavailable:
            return .modelUnavailable
        }
    }
}

/// Aggregates recognizer segments by audio-time range. A final replaces every overlapping final
/// (progressive refinement of the same span), and the single volatile tail is dropped once a final
/// covers or passes it. Text is ordered by audio time, never by arrival order.
struct SpeechTranscript {
    private var finals: [SpeechTimeRange: String] = [:]
    private var volatile: (range: SpeechTimeRange, text: String)?

    mutating func apply(_ result: SpeechRecognitionResult) {
        guard result.isFinal else {
            volatile = (result.range, result.text)
            return
        }
        finals = finals.filter { !$0.key.overlaps(result.range) }
        finals[result.range] = result.text
        if let current = volatile,
           current.range.overlaps(result.range) || current.range.startMicroseconds < result.range.endMicroseconds {
            volatile = nil
        }
    }

    var completeFinalRanges: [SpeechTimeRange]? {
        guard volatile == nil, !finals.isEmpty,
              finals.values.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        return finals.keys.sorted()
    }

    func finalText(separator: String) -> String {
        finals.sorted { $0.key < $1.key }.map(\.value).joined(separator: separator)
    }

    var finalText: String { finalText(separator: "") }

    var previewText: String {
        finalText + (volatile?.text ?? "")
    }
}
