import CloudAI
import Foundation
import HostSupport
import LingxiVoiceHost

@MainActor
public protocol VoiceCloudTask: AnyObject {
    func cancel()
}

@MainActor
public protocol VoiceCloudTransport: AnyObject {
    func start(
        system: String,
        redacted: String,
        gate: () -> Bool,
        completion: @escaping @Sendable (Result<String, CloudAIServiceError>) -> Void
    ) throws -> any VoiceCloudTask
}

extension CloudRewriteTask: VoiceCloudTask {}

@MainActor
public final class CloudRewriteTransportAdapter: VoiceCloudTransport {
    private let transport: CloudRewriteTransport

    public init(_ transport: CloudRewriteTransport) {
        self.transport = transport
    }

    public func start(
        system: String,
        redacted: String,
        gate: () -> Bool,
        completion: @escaping @Sendable (Result<String, CloudAIServiceError>) -> Void
    ) throws -> any VoiceCloudTask {
        try transport.start(system: system, redacted: redacted, gate: gate, completion: completion)
    }
}

public struct VoiceRefinementRouteState: Sendable {
    public let recognitionMode: VoiceRecognitionMode
    public let voiceEnabled: Bool
    public let refinementEnabled: Bool
    public let aiEnabled: Bool
    public let provider: ProviderPolicy
    public let configurationRevision: UInt64
    public let secureInputEnabled: Bool
    public let target: VoiceTargetToken?
    public let cloudEndpoint: String
    public let cloudModel: String
    let voiceConsent: VoiceCloudConsent?
    let savedGate: @MainActor @Sendable () -> Bool

    public init(
        voiceEnabled: Bool,
        refinementEnabled: Bool,
        aiEnabled: Bool,
        provider: ProviderPolicy,
        configurationRevision: UInt64,
        secureInputEnabled: Bool,
        target: VoiceTargetToken?,
        recognitionMode: VoiceRecognitionMode = .system,
        cloudEndpoint: String = CloudAIConfiguration.defaultEndpoint,
        cloudModel: String = CloudAIConfiguration.defaultModel,
        voiceConsent: VoiceCloudConsent? = nil,
        savedGate: (@MainActor @Sendable () -> Bool)? = nil
    ) {
        self.recognitionMode = recognitionMode
        self.voiceEnabled = voiceEnabled
        self.refinementEnabled = refinementEnabled
        self.aiEnabled = aiEnabled
        self.provider = provider
        self.configurationRevision = configurationRevision
        self.secureInputEnabled = secureInputEnabled
        self.target = target
        self.cloudEndpoint = cloudEndpoint
        self.cloudModel = cloudModel
        self.voiceConsent = voiceConsent
        self.savedGate = savedGate ?? { provider == .local }
    }

}

@MainActor
public final class VoiceRefinementRouter: VoiceRefining, VoiceRefinementLifecycle {
    private struct ActiveRequest {
        let requestID: UUID
        let take: VoiceTake
        let target: VoiceTargetToken
        let configurationRevision: UInt64
    }

    private final class PendingCloud {
        let requestID: UUID
        let attemptID: UUID
        var task: (any VoiceCloudTask)?
        var continuation: CheckedContinuation<String, Error>?
        var completed = false

        init(requestID: UUID, attemptID: UUID, continuation: CheckedContinuation<String, Error>) {
            self.requestID = requestID
            self.attemptID = attemptID
            self.continuation = continuation
        }

        func resume(_ result: Result<String, Error>) {
            guard !completed else { return }
            completed = true
            let continuation = continuation
            self.continuation = nil
            continuation?.resume(with: result)
        }
    }

    private final class TimeoutSnapshot: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Duration

        init(_ value: Duration) {
            self.value = value
        }

        func load() -> Duration {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func store(_ value: Duration) {
            lock.lock()
            self.value = value
            lock.unlock()
        }
    }

    private let local: any VoiceRefining
    private var cloudTransport: (any VoiceCloudTransport)?
    private let timeoutSnapshot: TimeoutSnapshot
    private var state: VoiceRefinementRouteState
    private var activeRequest: ActiveRequest?
    private var pendingCloud: PendingCloud?

    public nonisolated var timeout: Duration {
        timeoutSnapshot.load()
    }

    public init(local: any VoiceRefining, cloudTransport: any VoiceCloudTransport) {
        self.local = local
        self.cloudTransport = cloudTransport
        self.timeoutSnapshot = TimeoutSnapshot(local.timeout)
        self.state = VoiceRefinementRouteState(
            voiceEnabled: false,
            refinementEnabled: false,
            aiEnabled: false,
            provider: .local,
            configurationRevision: 0,
            secureInputEnabled: true,
            target: nil
        )
    }

    public convenience init(local: any VoiceRefining, cloudTransport: CloudRewriteTransport) {
        self.init(local: local, cloudTransport: CloudRewriteTransportAdapter(cloudTransport))
    }

    public var routeState: VoiceRefinementRouteState { state }

    public func replaceCloudTransport(_ cloudTransport: (any VoiceCloudTransport)?) {
        self.cloudTransport = cloudTransport
        invalidateActiveRequest()
    }

    public func update(state: VoiceRefinementRouteState, cloudTransport: (any VoiceCloudTransport)? = nil) {
        let changedRoute = self.state.recognitionMode != state.recognitionMode
            || self.state.voiceEnabled != state.voiceEnabled
            || self.state.refinementEnabled != state.refinementEnabled
            || self.state.aiEnabled != state.aiEnabled
            || self.state.provider != state.provider
            || self.state.secureInputEnabled != state.secureInputEnabled
            || self.state.target != state.target
            || self.state.configurationRevision != state.configurationRevision
            || self.state.cloudEndpoint != state.cloudEndpoint
            || self.state.cloudModel != state.cloudModel
            || self.state.voiceConsent != state.voiceConsent
        self.state = state
        if let cloudTransport { self.cloudTransport = cloudTransport }
        timeoutSnapshot.store(state.provider == .cloud ? VoiceRefinementPolicy.cloudTimeout : local.timeout)
        if cloudTransport != nil || changedRoute || !isRouteEnabled(state) {
            invalidateActiveRequest()
        }
    }

    public func begin(requestID: UUID, take: VoiceTake, target: VoiceTargetToken) {
        invalidateActiveRequest()
        guard isRouteEnabled(state), state.target == target else { return }
        activeRequest = ActiveRequest(
            requestID: requestID,
            take: take,
            target: target,
            configurationRevision: state.configurationRevision
        )
    }

    func suspendCloud() {
        if state.provider == .cloud { invalidateActiveRequest() }
    }

    public func canUseResult(requestID: UUID) -> Bool {
        guard activeRequest?.requestID == requestID else { return false }
        return state.provider == .local ? isRouteEnabled(state) : isCloudRequestValid(requestID: requestID, snapshot: state)
    }

    public func cancel(requestID: UUID) {
        guard activeRequest?.requestID == requestID else { return }
        invalidateActiveRequest()
    }

    public nonisolated func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        try await refineOnMainActor(text: text, locale: locale, requestID: requestID)
    }

    private func refineOnMainActor(text: String, locale: Locale, requestID: UUID) async throws -> String {
        guard let activeRequest, activeRequest.requestID == requestID else {
            throw VoiceRefinementError.requestInvalidated
        }
        let snapshot = state
        try validateGate(snapshot: snapshot, activeRequest: activeRequest)
        if snapshot.provider == .cloud {
            do {
                _ = try CloudAIConfiguration(endpoint: snapshot.cloudEndpoint, model: snapshot.cloudModel)
            } catch let error as CloudAIConfigurationError {
                throw CloudAIServiceError.invalidConfiguration(error)
            }
        }
        if snapshot.provider == .local {
            let result = try await local.refine(text: text, locale: locale, requestID: requestID)
            try validateGate(snapshot: snapshot, activeRequest: activeRequest)
            return try VoiceRefinementPolicy.validated(result, raw: text, locale: locale)
        }
        return try await refineCloud(text: text, locale: locale, requestID: requestID, snapshot: snapshot)
    }

    private func refineCloud(
        text: String,
        locale: Locale,
        requestID: UUID,
        snapshot: VoiceRefinementRouteState
    ) async throws -> String {
        let attemptID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                startCloud(
                    text: text,
                    locale: locale,
                    requestID: requestID,
                    attemptID: attemptID,
                    snapshot: snapshot,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelCloud(requestID: requestID, attemptID: attemptID)
            }
        }
    }

    private func startCloud(
        text: String,
        locale: Locale,
        requestID: UUID,
        attemptID: UUID,
        snapshot: VoiceRefinementRouteState,
        continuation: CheckedContinuation<String, Error>
    ) {
        let pending = PendingCloud(requestID: requestID, attemptID: attemptID, continuation: continuation)
        if let previous = pendingCloud {
            pendingCloud = nil
            previous.task?.cancel()
            previous.resume(.failure(VoiceRefinementError.requestInvalidated))
        }
        pendingCloud = pending
        let system = """
        Refine speech recognition text in its original language. Preserve intent, names, numbers, and format. Correct only confident recognition errors, repetitions, false starts, and punctuation. Return only the refined text. Do not translate, answer, continue, add facts, or add a title or instructions.
        """
        guard let cloudTransport else {
            pendingCloud = nil
            continuation.resume(throwing: VoiceRefinementError.requestInvalidated)
            return
        }
        do {
            let task = try cloudTransport.start(
                system: system,
                redacted: text,
                gate: { [weak self] in
                    guard let self else { return false }
                    return self.pendingCloud === pending
                        && self.isCloudRequestValid(requestID: requestID, snapshot: snapshot)
                },
                completion: { [weak self] result in
                    Task { @MainActor [weak self] in
                        self?.finishCloud(
                            result,
                            locale: locale,
                            raw: text,
                            requestID: requestID,
                            attemptID: attemptID
                        )
                    }
                }
            )
            if pendingCloud === pending {
                pending.task = task
            } else {
                task.cancel()
            }
        } catch {
            if pendingCloud === pending { pendingCloud = nil }
            pending.resume(.failure(error))
        }
    }

    private func finishCloud(
        _ result: Result<String, CloudAIServiceError>,
        locale: Locale,
        raw: String,
        requestID: UUID,
        attemptID: UUID
    ) {
        guard let pending = pendingCloud,
              pending.requestID == requestID,
              pending.attemptID == attemptID else { return }
        pendingCloud = nil
        guard canUseResult(requestID: requestID) else {
            pending.resume(.failure(VoiceRefinementError.requestInvalidated))
            return
        }
        let validated: Result<String, Error>
        switch result {
        case .failure(let error):
            validated = .failure(error)
        case .success(let candidate):
            do {
                validated = .success(try VoiceRefinementPolicy.validated(candidate, raw: raw, locale: locale))
            } catch {
                validated = .failure(error)
            }
        }
        pending.resume(validated)
    }

    private func cancelCloud(requestID: UUID, attemptID: UUID) {
        guard let pending = pendingCloud,
              pending.requestID == requestID,
              pending.attemptID == attemptID else { return }
        pendingCloud = nil
        pending.task?.cancel()
        pending.resume(.failure(CancellationError()))
        if activeRequest?.requestID == requestID { activeRequest = nil }
    }

    private func invalidateActiveRequest() {
        guard let activeRequest else { return }
        self.activeRequest = nil
        guard let pending = pendingCloud, pending.requestID == activeRequest.requestID else { return }
        pendingCloud = nil
        pending.task?.cancel()
        pending.resume(.failure(VoiceRefinementError.requestInvalidated))
    }

    private func isActive(_ request: ActiveRequest) -> Bool {
        activeRequest?.requestID == request.requestID
            && activeRequest?.take == request.take
            && activeRequest?.target == request.target
            && activeRequest?.configurationRevision == request.configurationRevision
    }

    private func isCloudRequestValid(requestID: UUID, snapshot: VoiceRefinementRouteState) -> Bool {
        guard let activeRequest, activeRequest.requestID == requestID else { return false }
        return isRouteEnabled(snapshot)
            && !snapshot.secureInputEnabled
            && snapshot.provider == .cloud
            && snapshot.target == activeRequest.target
            && snapshot.configurationRevision == activeRequest.configurationRevision
            && isActive(activeRequest)
    }

    private func validateGate(snapshot: VoiceRefinementRouteState, activeRequest: ActiveRequest) throws {
        guard isRouteEnabled(snapshot), !snapshot.secureInputEnabled,
              snapshot.target == activeRequest.target, isActive(activeRequest) else {
            throw VoiceRefinementError.requestInvalidated
        }
    }

    private func isRouteEnabled(_ state: VoiceRefinementRouteState) -> Bool {
        state.recognitionMode != .cloud && state.voiceEnabled && state.refinementEnabled
            && state.aiEnabled && !state.secureInputEnabled
            && (state.provider == .local || state.voiceConsent?.authorizes(state.cloudEndpoint) == true)
            && state.savedGate()
    }
}
