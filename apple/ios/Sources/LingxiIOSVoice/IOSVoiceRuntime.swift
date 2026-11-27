import Foundation
@_exported import LingxiIOSRustBridge
@_exported import LingxiIOSShared

public struct IOSMainAppVoiceConfiguration: Equatable, Sendable {
    public let settings: IOSVoiceSettings
    public let aiMasterEnabled: Bool
    public let provider: IOSProviderPolicy
    public let revision: UInt64
    public init(settings: IOSVoiceSettings, aiMasterEnabled: Bool = false,
                provider: IOSProviderPolicy = .local, revision: UInt64) {
        self.settings = settings
        self.aiMasterEnabled = aiMasterEnabled
        self.provider = provider
        self.revision = revision
    }
}

/// Target revision must change on focus, selection or user-text changes, even within one editor.
public struct IOSVoiceEnvironment: Equatable, Sendable {
    public let foreground: Bool
    public let secure: Bool
    public let target: VoiceTargetToken?
    public let targetRevision: UInt64
    public init(foreground: Bool, secure: Bool, target: VoiceTargetToken?, targetRevision: UInt64) {
        self.foreground = foreground
        self.secure = secure
        self.target = target
        self.targetRevision = targetRevision
    }
}

@MainActor public protocol IOSVoicePermissions {
    var microphone: VoicePermissionStatus { get }
    func requestMicrophone() async -> VoicePermissionStatus
}

@MainActor public protocol IOSVoiceCapture: AnyObject {
    func start(take: VoiceTake) throws -> AsyncStream<AudioSegment>
    func stop(take: VoiceTake) async
    @discardableResult func cancel(take: VoiceTake) -> Bool
    var onInterruption: (@MainActor () -> Void)? { get set }
    var cleanupErrorCode: String? { get }
}

extension IOSVoiceCapture {
    public var cleanupErrorCode: String? { nil }
}

@MainActor public protocol IOSVoiceRefinementLifecycle: AnyObject {
    func begin(requestID: UUID, context: VoiceOutputContext)
    func cancel(requestID: UUID)
}

public enum IOSMainAppVoiceState: Equatable, Sendable {
    case idle, preparing, listening, finalizing, refining, completed, cancelled
    case failed(String)
}

/// Read-only proof that a refinement request came from the host's current native pipeline.
public struct IOSVoiceRefinementContext: Equatable, Sendable {
    public let request: VoiceProviderRequest
    public let take: VoiceTake
    public let rawFinal: String
    public let target: VoiceTargetToken
    public let targetRevision: UInt64
    public let configuration: IOSMainAppVoiceConfiguration
    public let environment: IOSVoiceEnvironment
    public let cloudAllowed: Bool

    public init(request: VoiceProviderRequest, take: VoiceTake, rawFinal: String,
                target: VoiceTargetToken, targetRevision: UInt64,
                configuration: IOSMainAppVoiceConfiguration,
                environment: IOSVoiceEnvironment, cloudAllowed: Bool) {
        self.request = request
        self.take = take
        self.rawFinal = rawFinal
        self.target = target
        self.targetRevision = targetRevision
        self.configuration = configuration
        self.environment = environment
        self.cloudAllowed = cloudAllowed
    }
}

/// One physical slot, retained by the shared owner even when the publishing host retires.
@MainActor final class IOSVoiceResource {
    let take: VoiceTake
    private let capture: any IOSVoiceCapture
    private let speech: any SpeechProvider
    var speechDispatched = false
    private var releasing = false
    private var captureReleased = false
    private var speechReleased = false
    private var retryNeeded = false
    private var waiters: [VoiceTake: IOSVoiceReleaseRace] = [:]

    init(take: VoiceTake, capture: any IOSVoiceCapture, speech: any SpeechProvider) {
        self.take = take; self.capture = capture; self.speech = speech
    }

    var released: Bool { captureReleased && speechReleased }

    /// True when the capture slot has a known deactivation failure a retry could resolve:
    /// either the previous `release()` already failed (retryNeeded) or a prior Finish/stop
    /// deactivation failed before this resource was ever released.
    var captureNeedsRetry: Bool { retryNeeded || capture.cleanupErrorCode != nil }

    func finish() async {
        guard !releasing else { return }
        await capture.stop(take: take)
        guard !releasing else { return }
        await speech.stop(take: take)
    }

    func release() {
        guard !releasing else { return }
        releasing = true
        // Stop or start rollback may already have removed the graph and failed deactivation.
        // Do not retry that system call until the next explicit Start.
        captureReleased = capture.cleanupErrorCode == nil && capture.cancel(take: take)
        retryNeeded = !captureReleased
        if speechDispatched {
            Task {
                await speech.cancel(take: take)
                speechReleased = true
                signalWaiters()
            }
        } else {
            speechReleased = true
            signalWaiters()
        }
    }

    func retryCaptureRelease() {
        guard retryNeeded else { return }
        retryNeeded = false
        captureReleased = capture.cancel(take: take)
        retryNeeded = !captureReleased
        signalWaiters()
    }

    private func signalWaiters() {
        guard speechReleased, captureReleased || retryNeeded else { return }
        let pending = waiters.values
        waiters.removeAll()
        pending.forEach { $0.complete(cleanupFinished: released) }
    }

    func wait(for intent: VoiceTake, until deadline: UInt64, clock: any VoiceClock) async -> Bool {
        if speechReleased, captureReleased || retryNeeded { return released }
        let race = IOSVoiceReleaseRace()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.attach(continuation)
                waiters[intent] = race
                race.armTimeout(Task {
                    let now = clock.nowMilliseconds
                    if now < deadline { await clock.sleep(milliseconds: deadline - now) }
                    race.complete(cleanupFinished: false)
                })
            }
        } onCancel: {
            race.complete(cleanupFinished: false)
        }
        waiters[intent] = nil
        return result
    }
}

private final class IOSVoiceReleaseRace: @unchecked Sendable {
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

/// Retain across controller replacements: native handle, host counter, take-scoped resource proof and physical Local slot.
@MainActor public final class IOSVoiceEngineOwner {
    let factory: @MainActor () throws -> any IOSVoiceEngine
    var engine: (any IOSVoiceEngine)?
    var counter: UInt64 = 0
    var invalidateHost: (() -> Void)?
    var localOccupant: UUID?
    var resource: IOSVoiceResource?
    public init(factory: @escaping @MainActor () throws -> any IOSVoiceEngine) { self.factory = factory }
    #if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
    public convenience init() { self.init(factory: { try IOSRustVoiceBridge() }) }
    #endif
    public func close() {
        invalidateHost?()
        invalidateHost = nil
        engine?.close()
        engine = nil
    }
    func bridge() throws -> any IOSVoiceEngine {
        if let engine { return engine }
        let value = try factory()
        _ = try value.updatePrivacy(.closed)
        engine = value
        return value
    }
}

@MainActor public final class IOSMainAppVoiceHost {
    public private(set) var state: IOSMainAppVoiceState = .idle { didSet { onStateChange?() } }
    public private(set) var preview = ""
    public private(set) var finalText: String?
    public private(set) var finalSource: VoiceFinalSource?
    public private(set) var refinementErrorCode: String?
    public private(set) var currentTake: VoiceTake?
    public private(set) var modelStatus: SpeechModelStatus = .unavailable(reason: "not_checked")
    public private(set) var selectedLocale: Locale?
    public var microphoneStatus: VoicePermissionStatus { permissions.microphone }
    public var onStateChange: (@MainActor () -> Void)?
    public private(set) var configuration: IOSMainAppVoiceConfiguration
    public private(set) var admissionOpen = true

    private let owner: IOSVoiceEngineOwner
    private let permissions: any IOSVoicePermissions
    private let inventory: any SpeechAssetInventory
    private let capture: any IOSVoiceCapture
    private let speech: any SpeechProvider
    private let localRefiner: (any VoiceRefining)?
    private let cloudRefiner: (any VoiceRefining)?
    private let cloudAdmission: @MainActor () -> Bool
    private let clock: any VoiceClock
    private let environment: @MainActor () -> IOSVoiceEnvironment
    // Synchronous on MainActor: the consumer validates context and writes atomically, without an await.
    private let output: @MainActor (String, VoiceOutputContext) -> VoiceOutputResult
    private var target: IOSVoiceEnvironment?
    private(set) var pipeline: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var wakeToken: UUID?
    private var refinement: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var pending: VoiceProviderRequest?
    private var admittedLifecycle: (any IOSVoiceRefinementLifecycle)?
    private var statusEpoch: UInt64 = 0
    private var intent: UInt64 = 0
    private var retired = false
    private var microphoneAdmitted = false
    private var readiness: VoiceReadinessRecorder?

    public init(owner: IOSVoiceEngineOwner, configuration: IOSMainAppVoiceConfiguration,
                permissions: any IOSVoicePermissions, inventory: any SpeechAssetInventory,
                capture: any IOSVoiceCapture, speech: any SpeechProvider,
                localRefiner: (any VoiceRefining)? = nil,
                cloudRefiner: (any VoiceRefining)? = nil,
                cloudAdmission: @escaping @MainActor () -> Bool = { false }, clock: any VoiceClock,
                environment: @escaping @MainActor () -> IOSVoiceEnvironment,
                output: @escaping @MainActor (String, VoiceOutputContext) -> VoiceOutputResult) {
        self.owner = owner
        self.configuration = configuration
        self.permissions = permissions
        self.inventory = inventory
        self.capture = capture
        self.speech = speech
        self.localRefiner = localRefiner
        self.cloudRefiner = cloudRefiner
        self.cloudAdmission = cloudAdmission
        self.clock = clock
        self.environment = environment
        self.output = output
        owner.invalidateHost?()
        owner.invalidateHost = { [weak self] in self?.retire() }
        capture.onInterruption = { [weak self] in self?.interrupt() }
    }

    /// Call before saving any configuration. A failed save must leave admission suspended.
    public func suspendAdmission() {
        guard !retired else { return }
        admissionOpen = false; statusEpoch &+= 1; cancel()
    }
    /// Only call with a fully saved, validated snapshot; never reopen admission after a partial save.
    public func reconfigure(_ saved: IOSMainAppVoiceConfiguration) {
        guard !retired else { return }
        suspendAdmission()
        configuration = saved
        admissionOpen = !retired
        selectedLocale = nil
        modelStatus = .unavailable(reason: "not_checked")
        onStateChange?()
    }
    /// Returns only the currently admitted native request; this never creates or retains identity.
    public func pendingRefinementContext(for requestID: UUID) -> IOSVoiceRefinementContext? {
        guard !retired, admissionOpen, let request = pending, request.requestID == requestID,
              let take = currentTake, let target = target?.target else { return nil }
        let live = environment()
        return IOSVoiceRefinementContext(
            request: request,
            take: take,
            rawFinal: request.text,
            target: target,
            targetRevision: self.target?.targetRevision ?? 0,
            configuration: configuration,
            environment: live,
            cloudAllowed: configuration.provider == .cloud && cloudRefiner != nil && cloudAdmission()
        )
    }

    public func environmentDidChange() {
        guard !retired else { return }
        statusEpoch &+= 1
        if let take = currentTake { _ = check(take) }
    }
    public func interrupt() {
        guard !retired else { return }
        intent &+= 1
        let revision = intent
        revoke()
        if intent == revision { state = .failed("interrupted") }
    }

    public func refreshModelStatus() async {
        guard !retired else { return }
        let epoch = statusEpoch
        let locale = Locale(identifier: configuration.settings.localeIdentifier)
        let canonical = await inventory.canonicalLocale(for: locale)
        guard epoch == statusEpoch, !retired else { return }
        guard let canonical else {
            selectedLocale = nil; modelStatus = .unavailable(reason: "unsupported_locale"); onStateChange?(); return
        }
        let status = await inventory.status(for: canonical)
        guard epoch == statusEpoch, !retired else { return }
        selectedLocale = canonical; modelStatus = status; onStateChange?()
    }
    public func downloadModelByUserAction() async {
        guard !retired, admissionOpen, currentTake == nil else { return }
        let epoch = statusEpoch
        let canonical = await inventory.canonicalLocale(for: Locale(identifier: configuration.settings.localeIdentifier))
        guard epoch == statusEpoch, !retired, admissionOpen, let canonical else { return }
        do {
            let status = try await inventory.download(locale: canonical)
            guard epoch == statusEpoch, !retired else { return }
            selectedLocale = canonical; modelStatus = status; onStateChange?()
        } catch {
            guard epoch == statusEpoch, !retired else { return }
            modelStatus = .unavailable(reason: "download_failed"); onStateChange?()
        }
    }

    public func start() {
        guard !retired else { return }
        intent &+= 1
        let revision = intent
        let previousResource = owner.resource
        // Snapshot whether the outgoing resource already had a known capture deactivation
        // failure before this Start's own cleanup. A failure first produced by this Start's
        // `revoke()` must not be retried immediately; a failure that already existed must be.
        let retryPreviousCapture = previousResource?.captureNeedsRetry == true
        let now = clock.nowMilliseconds
        let deadline = now + min(2_000, UInt64.max - now)
        revoke()
        guard intent == revision, !retired else { return }
        guard admissionOpen, configuration.settings.enabled else { state = .failed("disabled"); return }
        let live = environment()
        guard intent == revision, !retired else { return }
        guard live.foreground, !live.secure, live.target != nil else { state = .failed("invalid_target"); return }
        guard owner.counter < UInt64.max else { state = .failed("take_counter_exhausted"); return }
        owner.counter += 1
        let take = VoiceTake(sessionID: UUID(), takeID: UUID(), generation: owner.counter)
        currentTake = take; target = live; preview = ""; finalText = nil
        finalSource = nil; refinementErrorCode = nil; microphoneAdmitted = false
        // Retry only a previously failed deactivation (one that already failed before this
        // Start), never a failure first produced by this Start's own cleanup.
        if retryPreviousCapture { previousResource?.retryCaptureRelease() }
        guard currentTake == take else { return }
        guard isLive(take) else { cancel(); return }
        let old = owner.resource
        if old != nil, clock.nowMilliseconds >= deadline {
            fail("audio_cleanup_pending", take: take); return
        }
        if old == nil || old?.released == true {
            if owner.resource === old { owner.resource = nil }
            guard beginNative(take) else { return }
            state = .preparing
            guard check(take) else { return }
            pipeline = Task { [weak self] in await self?.prepare(take) }
        } else if let old {
            state = .preparing
            guard check(take) else { return }
            pipeline = Task { [weak self, clock] in
                let released = await old.wait(for: take, until: deadline, clock: clock)
                guard let self, self.check(take) else { return }
                guard released, clock.nowMilliseconds < deadline else {
                    self.fail("audio_cleanup_pending", take: take); return
                }
                if self.owner.resource === old { self.owner.resource = nil }
                guard self.beginNative(take) else { return }
                await self.prepare(take)
            }
        }
    }

    private var nativeTake: VoiceTake?

    private func beginNative(_ take: VoiceTake) -> Bool {
        do {
            let bridge = try owner.bridge()
            _ = try bridge.updatePrivacy(effectivePrivacy)
            nativeTake = take
            let frame = try bridge.process(input(.start, take))
            guard frame.take == take, frame.status == .ok, frame.state == .preparing,
                  frame.outcome == .applied, !frame.terminal else {
                fail("native_start_rejected", take: take); return false
            }
            consume(frame, take: take)
            return check(take)
        } catch { fail("bridge_failed", take: take); return false }
    }

    private var effectivePrivacy: VoicePrivacySnapshot {
        VoicePrivacySnapshot(allowCloud: configuration.provider == .cloud && cloudRefiner != nil && cloudAdmission(),
                             secureInput: false, fullAccess: configuration.provider == .cloud && cloudAdmission())
    }
    private func prepare(_ take: VoiceTake) async {
        guard check(take) else { return }
        var permission = permissions.microphone
        if permission == .notDetermined {
            permission = await permissions.requestMicrophone()
            guard check(take) else { return }
        }
        guard permission == .authorized, permissions.microphone == .authorized else { fail("permission_denied", take: take); return }
        microphoneAdmitted = true
        let canonical = await inventory.canonicalLocale(for: Locale(identifier: configuration.settings.localeIdentifier))
        guard check(take) else { return }
        guard let canonical else { modelStatus = .unavailable(reason: "unsupported_locale"); fail("unsupported_locale", take: take); return }
        let status = await inventory.status(for: canonical)
        guard check(take) else { return }
        selectedLocale = canonical
        modelStatus = status
        guard status == .ready else { fail("model_not_ready", take: take); return }
        do {
            let prepared = try await speech.prepare(locale: canonical)
            guard check(take) else { return }
            guard prepared == .ready else { modelStatus = prepared; fail("model_not_ready", take: take); return }
            guard permissions.microphone == .authorized else { fail("permission_denied", take: take); return }
            let resource = IOSVoiceResource(take: take, capture: capture, speech: speech)
            owner.resource = resource
            let clock = self.clock
            let recorder = VoiceReadinessRecorder(take: take, nowMilliseconds: { clock.nowMilliseconds })
            readiness = recorder
            if let reporting = capture as? any IOSVoiceCaptureReadinessReporting {
                reporting.onFirstAcceptedPCM = { [weak recorder] eventTake in
                    recorder?.record(.firstAcceptedPCM, take: eventTake)
                }
            }
            let audio = try capture.start(take: take)
            guard check(take) else { return }
            resource.speechDispatched = true
            let events = try await speech.start(take: take, locale: canonical, audio: audio)
            guard check(take) else { return }
            send(.ready, take)
            guard check(take) else { return }
            state = .listening
            for await event in events {
                guard check(take) else { return }
                receive(event, take: take)
            }
            if !Task.isCancelled, check(take), state == .listening {
                fail("speech_stream_ended", take: take)
            }
        } catch {
            guard currentTake == take else { return }
            fail(error is CancellationError ? "cancelled" : "speech_failed", take: take)
        }
    }

    public func finish() {
        guard !retired, let take = currentTake else { return }
        guard state == .listening else { if state == .preparing { cancel() }; return }
        guard check(take) else { return }
        state = .finalizing
        send(.finish, take)
        guard check(take), let resource = owner.resource, resource.take == take else { return }
        Task { await resource.finish() }
    }
    public func cancel() {
        guard !retired else { return }
        intent &+= 1
        revoke()
    }
    private func retire() {
        guard !retired else { return }
        retired = true
        intent &+= 1
        revoke()
    }
    private func revoke() {
        let revision = intent
        statusEpoch &+= 1
        let take = currentTake
        let oldNativeTake = nativeTake
        let resource = owner.resource
        retireReadiness()
        currentTake = nil
        nativeTake = nil
        // Tighten native admission synchronously before physical cleanup or teardown.
        if let bridge = owner.engine {
            do {
                _ = try bridge.updatePrivacy(.closed)
                if let oldNativeTake {
                    _ = try bridge.process(input(.cancel, oldNativeTake))
                    _ = try bridge.process(input(.dispose, oldNativeTake))
                }
            } catch { bridge.close(); owner.engine = nil }
        }
        pipeline?.cancel(); pipeline = nil
        wake?.cancel(); wake = nil; wakeToken = nil
        cancelRefinement()
        if let take, resource?.take == take { resource?.release() }
        if take != nil, intent == revision { state = .cancelled }
    }
    private func isLive(_ take: VoiceTake) -> Bool {
        currentTake == take && admissionOpen && !retired && configuration.settings.enabled && environment() == target
            && environment().foreground && !environment().secure
    }
    @discardableResult private func check(_ take: VoiceTake) -> Bool {
        guard currentTake == take else { return false }
        guard isLive(take), permissions.microphone != .denied, permissions.microphone != .restricted,
              !microphoneAdmitted || permissions.microphone == .authorized else { cancel(); return false }
        return true
    }
    private func input(_ payload: VoicePayload, _ take: VoiceTake) -> VoiceInput {
        VoiceInput(take: take, nowMilliseconds: clock.nowMilliseconds, payload: payload)
    }
    private func send(_ payload: VoicePayload, _ take: VoiceTake) {
        guard check(take), let bridge = owner.engine else { return }
        do {
            let frame = try bridge.process(input(payload, take))
            if case let .hypothesis(text) = payload, !text.isEmpty,
               frame.take == take, frame.outcome == .applied {
                readiness?.record(.firstPreview, take: take)
            }
            consume(frame, take: take)
        } catch { fail("bridge_failed", take: take) }
    }
    private func retireReadiness() {
        let summary = readiness?.retire()
        readiness = nil
        if let summary {
            voiceDiagnosticsLog.notice("voice readiness first_pcm_ms=\(summary.firstPCM, privacy: .public) first_preview_ms=\(summary.firstPreview, privacy: .public)")
        }
    }
    private func receive(_ event: SpeechEvent, take: VoiceTake) {
        switch event {
        case let .preview(identity, text) where identity == take: send(.hypothesis(text), take)
        case let .stable(identity, text) where identity == take: send(.committed(text), take)
        case let .final(identity, text) where identity == take: send(.final(text), take)
        case let .failed(identity, _) where identity == take: fail("speech_failed", take: take)
        default: break
        }
    }
    private func consume(_ frame: VoiceFrame, take: VoiceTake, refined: Bool = false) {
        guard check(take), frame.take == take else { return }
        // A dropped input (e.g. the finish timer firing after the recognition session already
        // sealed) changes nothing: its `terminal` flag only echoes the completed session and
        // must not end the take.
        if case .dropped = frame.outcome { return }
        if let text = frame.preview { preview = text; onStateChange?() }
        for effect in frame.effects {
            guard check(take) else { return }
            switch effect {
            case let .wakeAt(generation, deadline):
                wake?.cancel()
                let token = UUID(); wakeToken = token
                wake = Task { [weak self, clock] in
                    await clock.sleep(milliseconds: deadline > clock.nowMilliseconds ? deadline - clock.nowMilliseconds : 0)
                    guard !Task.isCancelled, let self, self.wakeToken == token, self.check(take) else { return }
                    self.send(.timerFired(generation: generation), take)
                }
            case let .providerRequest(request): execute(request, take: take)
            case let .cancelRequest(request): if pending == request { cancelRefinement() }
            }
        }
        guard check(take) else { return }
        if let text = frame.final {
            if !refined, frame.finalSource == .recognized, configuration.aiMasterEnabled,
               configuration.settings.refinementEnabled, canRefine {
                // A recognized final seals the session: the pending finish deadline must not fire
                // and surface as a dropped terminal before refinement resolves.
                wake?.cancel(); wake = nil; wakeToken = nil
                state = .refining
                send(.refine(text: text, localeIdentifier: selectedLocale?.identifier ?? configuration.settings.localeIdentifier), take)
            } else {
                finalSource = frame.finalSource
                refinementErrorCode = frame.providerErrorCode
                publish(text, take: take)
            }
        } else if frame.terminal { fail(frame.failure?.code ?? "no_final", take: take) }
    }
    private var canRefine: Bool {
        if configuration.provider == .local { return localRefiner?.isLocalOnly == true }
        return cloudRefiner != nil && cloudAdmission()
    }
    private func execute(_ request: VoiceProviderRequest, take: VoiceTake) {
        let refiner = configuration.provider == .local ? localRefiner : cloudRefiner
        guard let refiner, request.privacy != .localOnly || refiner.isLocalOnly,
              configuration.provider != .local || refiner.isLocalOnly,
              configuration.provider != .cloud || cloudAdmission(),
              configuration.provider != .local || owner.localOccupant == nil else {
            deliver(.failed(errorCode: "refinement_unavailable"), request: request, take: take); return
        }
        let token = UUID()
        let usesLocalSlot = refiner.isLocalOnly
        if usesLocalSlot, owner.localOccupant != nil {
            deliver(.failed(errorCode: "refinement_busy"), request: request, take: take); return
        }
        if usesLocalSlot { owner.localOccupant = token }
        pending = request
        refinement = Task { [weak self, owner] in
            // A queued rejection releases its reservation; started work holds it until actual return.
            defer { if usesLocalSlot, owner.localOccupant == token { owner.localOccupant = nil } }
            guard !Task.isCancelled, let self, self.pending == request, self.check(take) else { return }
            let lifecycle = refiner as? any IOSVoiceRefinementLifecycle
            self.admittedLifecycle = lifecycle
            if let target = self.target?.target { lifecycle?.begin(requestID: request.requestID, context: VoiceOutputContext(take: take, target: target)) }
            guard !Task.isCancelled, self.pending == request, self.check(take) else { return }
            let status: VoiceProviderStatus
            do {
                let candidate = try await refiner.refine(text: request.text, locale: Locale(identifier: request.localeIdentifier), requestID: request.requestID)
                let value = try VoiceRefinementPolicy.validated(candidate, raw: request.text, locale: Locale(identifier: request.localeIdentifier))
                status = .succeeded(text: value)
            } catch { status = .failed(errorCode: "refinement_failed") }
            guard self.pending == request, self.check(take) else { return }
            self.deliver(status, request: request, take: take)
        }
        let timeoutMilliseconds = usesLocalSlot ? 750 : refinementTimeoutMilliseconds(refiner.timeout)
        timeout = Task { [weak self, clock] in
            await clock.sleep(milliseconds: timeoutMilliseconds)
            guard !Task.isCancelled, let self, self.pending == request, self.check(take) else { return }
            self.deliver(.timedOut, request: request, take: take)
        }
    }
    private func refinementTimeoutMilliseconds(_ duration: Duration) -> UInt64 {
        let components = duration.components
        let seconds = UInt64(max(components.seconds, 0))
        let fractional = UInt64(max(components.attoseconds, 0)) / 1_000_000_000_000_000
        return min(2_000, max(1, seconds * 1_000 + fractional))
    }
    private func cancelRefinement() {
        refinement?.cancel(); refinement = nil
        timeout?.cancel(); timeout = nil
        let request = pending; let lifecycle = admittedLifecycle
        pending = nil; admittedLifecycle = nil
        if let request { lifecycle?.cancel(requestID: request.requestID) }
    }
    private func deliver(_ status: VoiceProviderStatus, request: VoiceProviderRequest, take: VoiceTake) {
        guard check(take), let bridge = owner.engine else { return }
        cancelRefinement()
        do { consume(try bridge.deliver(VoiceProviderResult(take: take, requestID: request.requestID, status: status)), take: take, refined: true) }
        catch { fail("delivery_failed", take: take) }
    }
    private func publish(_ text: String, take: VoiceTake) {
        guard check(take), let target = target?.target else { return }
        finalText = text
        let result = text.isEmpty ? VoiceOutputResult.accepted : output(text, VoiceOutputContext(take: take, target: target))
        guard currentTake == take else { return }
        let revision = intent
        revoke()
        guard intent == revision else { return }
        state = result == .accepted ? .completed : .failed("output_rejected")
    }
    private func fail(_ reason: String, take: VoiceTake) {
        guard currentTake == take else { return }
        let revision = intent
        revoke()
        if intent == revision { state = .failed(reason) }
    }
}
