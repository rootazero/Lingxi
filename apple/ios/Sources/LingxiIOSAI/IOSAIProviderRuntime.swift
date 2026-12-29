import Foundation
import LingxiAIShared
import LingxiIOSShared

@MainActor public final class IOSAIProviderRuntime: IOSLanguageModelProvider {
    nonisolated public static let l2FieldScope = "cloud-l2-v1:composition.keys,composition.candidates,context"
    private let clock: @MainActor @Sendable () -> UInt64
    private let transport: any IOSAICloudTransport
    private let localBackend: any IOSAILocalBackend
    private let liveContext: (@MainActor @Sendable () -> IOSAIProviderContext)?
    private let credential: @MainActor @Sendable (IOSConfiguration) -> String?
    private var externalConfigurationRevision: (@MainActor @Sendable () -> UInt64?)?
    private var configuration = IOSConfiguration()
    private var context = IOSAIProviderContext()
    private var admissionOpen = false
    private var revision = UUID()
    private var cloud: CloudWork?
    private var local: LocalWork?

    private struct CloudWork {
        let token: UUID
        let requestID: UInt64
        var operation: (any IOSAICloudOperation)?
    }
    private struct LocalWork {
        let token: UUID
        let requestID: UInt64
        let task: Task<String, any Error>
        var cancelled = false
    }

    /// clock must use the same monotonic millisecond domain as the Rust host.
    /// liveContext re-reads platform flags/identity only, never document text.
    /// Without a live platform reader, admission stays closed even after update().
    public init(clock: @escaping @MainActor @Sendable () -> UInt64 = { UInt64(ProcessInfo.processInfo.systemUptime * 1000) },
                transport: any IOSAICloudTransport = IOSBoundedURLSessionTransport(),
                localBackend: any IOSAILocalBackend = IOSSystemFoundationModelBackend(),
                liveContext: (@MainActor @Sendable () -> IOSAIProviderContext)? = nil,
                credential: @escaping @MainActor @Sendable (IOSConfiguration) -> String? = { $0.cloudApiKey },
                configurationRevision: (@MainActor @Sendable () -> UInt64?)? = nil) {
        self.clock = clock
        self.transport = transport
        self.localBackend = localBackend
        self.liveContext = liveContext
        self.credential = credential
        self.externalConfigurationRevision = configurationRevision
    }

    /// The keyboard supplies the shared config revision reader. A revision change
    /// closes this provider and cancels its in-flight Cloud operation before admission.
    public func setConfigurationRevisionReader(_ reader: (@MainActor @Sendable () -> UInt64?)?) {
        externalConfigurationRevision = reader
    }

    /// Backend/configuration capability, not admission, credentials or network reachability.
    public var availability: IOSAIProviderAvailability {
        let cloud: IOSAIAvailability = (try? IOSCloudSettings(endpoint: configuration.cloudEndpoint, model: configuration.cloudModel)) != nil
            ? .available : .unavailable("invalidCloudConfiguration")
        return .init(local: localBackend.availability, cloud: cloud)
    }

    /// Caller must invalidate before a save, then update only after success.
    public func update(configuration: IOSConfiguration, context: IOSAIProviderContext) {
        if self.configuration != configuration || self.context != context { invalidate() }
        self.configuration = configuration
        self.context = context
        admissionOpen = true
    }

    public func invalidate() {
        admissionOpen = false
        revision = UUID()
        cancelAll()
    }

    public func cancel(requestID: UInt64) {
        if cloud?.requestID == requestID {
            cloud?.operation?.cancel()
            cloud = nil
        }
        if local?.requestID == requestID {
            local?.cancelled = true
            local?.task.cancel()
        }
    }

    public func cancelAll() {
        cloud?.operation?.cancel()
        cloud = nil
        // FoundationModels has no physical cancellation API. Retain the slot
        // until the backend actually returns, even if its caller is cancelled.
        local?.cancelled = true
        local?.task.cancel()
    }

    public func run(_ request: IOSAIProviderRequest) async throws(IOSAIProviderError) -> AIL2ProviderRawResult {
        try admit(request)
        let prompt = try IOSL2Codec.prompt(for: request.envelope, redact: configuration.provider == .cloud)
        switch configuration.provider {
        case .cloud: return try await runCloud(request, prompt: prompt)
        case .local: return try await runLocal(request, prompt: prompt)
        }
    }

    private func admit(_ request: IOSAIProviderRequest) throws(IOSAIProviderError) {
        guard !Task.isCancelled else { throw .cancelled }
        if configuration.provider == .cloud, let reader = externalConfigurationRevision {
            guard let externalRevision = reader() else {
                invalidate()
                throw .admissionDenied
            }
            guard externalRevision == configuration.behaviorRevision else {
                invalidate()
                throw .staleRequest
            }
        }
        guard admissionOpen, context.active, context.hostEpoch != 0,
              context.sessionID != 0, context.activationID != 0,
              !context.secureInput, !configuration.privacyMode,
              configuration.aiMasterEnabled, configuration.l2Enabled
        else { throw .admissionDenied }
        // A live reader cannot replace ownership established by update().
        guard let liveContext else { throw .admissionDenied }
        let live = liveContext()
        guard live.active, !live.secureInput, live.hostEpoch == context.hostEpoch,
              live.sessionID == context.sessionID, live.activationID == context.activationID,
              live.generation == context.generation,
              configuration.provider != .cloud || live.fullAccess
        else { throw .staleRequest }
        let r = request.envelope
        let s = r.stamp
        guard request.hostEpoch == context.hostEpoch, s.session_id == context.sessionID,
              s.activation_id == context.activationID, s.generation == context.generation,
              r.generation == s.generation, r.request_id == s.request_id, r.request_id != 0,
              s.config_revision == max(1, configuration.behaviorRevision),
              s.scheme == configuration.inputScheme.protocolKey,
              s.privacy_revision == configuration.l2PrivacyRevision
        else { throw .staleRequest }
        guard clock() < r.deadline_ms else { throw .deadlineExceeded }
        switch configuration.provider {
        case .local:
            guard r.privacy == .local else { throw .admissionDenied }
        case .cloud:
            guard context.fullAccess, r.privacy == .cloud else { throw .admissionDenied }
            let settings = try cloudSettings()
            guard let consent = configuration.l2Consent, consent.granted, consent.policyRevision != 0,
                  settings.address.matches(origin: consent.origin, target: consent.target), consent.fieldScope == Self.l2FieldScope
            else { throw .admissionDenied }
        }
    }

    private func cloudSettings() throws(IOSAIProviderError) -> IOSCloudSettings {
        do { return try IOSCloudSettings(endpoint: configuration.cloudEndpoint, model: configuration.cloudModel) }
        catch { throw .invalidConfiguration }
    }

    private func currentCloud(_ request: IOSAIProviderRequest, token: UUID, revision: UUID,
                              deadline: UInt64) throws(IOSAIProviderError) {
        guard self.revision == revision, cloud?.token == token else { throw .cancelled }
        try admit(request)
        guard clock() < deadline else { throw .deadlineExceeded }
    }

    private func runCloud(_ request: IOSAIProviderRequest, prompt: IOSL2Prompt) async throws(IOSAIProviderError) -> AIL2ProviderRawResult {
        let settings = try cloudSettings()
        let body = try IOSL2Codec.cloudBody(prompt: prompt, settings: settings, speed: configuration.aiResponseSpeed)
        let started = clock()
        guard started < request.envelope.deadline_ms else { throw .deadlineExceeded }
        let deadline = started + min(request.envelope.deadline_ms - started, 10_000)
        let token = UUID()
        let revision = self.revision
        cloud?.operation?.cancel()
        cloud = .init(token: token, requestID: request.envelope.request_id)
        defer { if cloud?.token == token { cloud = nil } }
        let operation = try await transport.makeOperation()
        do {
            try currentCloud(request, token: token, revision: revision, deadline: deadline)
            cloud?.operation = operation
            // No await/actor hop from this LIVE check through key access and resume.
            guard let key = credential(configuration), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw IOSAIProviderError.missingCredential }
            do { try IOSCloudSettings.validateKey(key) }
            catch { throw IOSAIProviderError.invalidCredential }
            var urlRequest = URLRequest(url: settings.endpoint)
            urlRequest.httpMethod = "POST"
            urlRequest.httpBody = body
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            // The monotonic budget includes credential-free preparation time.
            try currentCloud(request, token: token, revision: revision, deadline: deadline)
            let now = clock()
            guard now < deadline else { throw IOSAIProviderError.deadlineExceeded }
            try operation.start(urlRequest, timeout: Double(deadline - now) / 1000)
            let response = try await withTaskCancellationHandler {
                try await operation.value()
            } onCancel: { operation.cancel() }
            try currentCloud(request, token: token, revision: revision, deadline: deadline)
            let result = try IOSL2Codec.decodeCloud(response, request: request.envelope)
            try currentCloud(request, token: token, revision: revision, deadline: deadline)
            return result
        } catch let error as IOSAIProviderError {
            operation.cancel()
            throw error
        } catch {
            operation.cancel()
            throw .transportFailure
        }
    }

    private func runLocal(_ request: IOSAIProviderRequest, prompt: IOSL2Prompt) async throws(IOSAIProviderError) -> AIL2ProviderRawResult {
        guard local == nil else { throw .busy }
        if case let .unavailable(reason) = localBackend.availability { throw .localUnavailable(reason) }
        let revision = self.revision
        let token = UUID()
        let budget = IOSL2Codec.tokenBudget(configuration.aiResponseSpeed)
        let backend = localBackend
        let task = Task {
            guard self.revision == revision, self.local?.token == token,
                  self.local?.cancelled == false else { throw IOSAIProviderError.cancelled }
            try self.admit(request)
            return try await backend.respond(instructions: IOSL2Prompt.instructions, prompt: prompt.user, maximumResponseTokens: budget)
        }
        local = .init(token: token, requestID: request.envelope.request_id, task: task)
        defer { if local?.token == token { local = nil } }
        do {
            let response = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard self.revision == revision, local?.token == token, local?.cancelled == false else { throw IOSAIProviderError.cancelled }
            try admit(request)
            guard response.utf8.count <= IOSL2Codec.maximumResponseBytes else { throw IOSAIProviderError.responseTooLarge }
            let result = try IOSL2Codec.decodeInner(Data(response.utf8), request: request.envelope)
            try admit(request)
            return result
        } catch let error as IOSAIProviderError { throw error }
        catch { throw Task.isCancelled ? .cancelled : .localFailure }
    }
}
