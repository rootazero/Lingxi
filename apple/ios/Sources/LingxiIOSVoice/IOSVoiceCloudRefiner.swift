import Foundation
import LingxiIOSAI
import LingxiIOSShared
import LingxiVoiceContracts

/// A text-only Cloud refiner. Admission belongs to the native pending request and live config,
/// not to this object's existence or to caller-supplied text.
@MainActor public final class IOSVoiceCloudRefiner: VoiceRefining, IOSVoiceRefinementLifecycle {
    public nonisolated let isLocalOnly = false
    public nonisolated let timeout: Duration = .seconds(2)

    private struct Lease {
        let requestID: UUID
        let outputContext: VoiceOutputContext
        let token: UUID
        var operation: (any IOSAICloudOperation)?
    }

    private let snapshot: IOSConfiguration
    private let context: @MainActor @Sendable (UUID) -> IOSVoiceRefinementContext?
    private let currentConfiguration: @MainActor @Sendable () -> IOSConfiguration
    private let transport: any IOSAICloudTransport
    private let credential: @MainActor @Sendable (IOSConfiguration) -> String?
    private let clock: any VoiceClock
    private var lease: Lease?
    private var invalidated = false

    public init(
        configuration: IOSConfiguration,
        context: @escaping @MainActor @Sendable (UUID) -> IOSVoiceRefinementContext?,
        currentConfiguration: @escaping @MainActor @Sendable () -> IOSConfiguration,
        transport: any IOSAICloudTransport = IOSBoundedURLSessionTransport(),
        credential: @escaping @MainActor @Sendable (IOSConfiguration) -> String? = { $0.cloudApiKey },
        clock: any VoiceClock = ContinuousVoiceClock()
    ) {
        self.snapshot = configuration
        self.context = context
        self.currentConfiguration = currentConfiguration
        self.transport = transport
        self.credential = credential
        self.clock = clock
    }

    public func begin(requestID: UUID, context: VoiceOutputContext) {
        guard !invalidated else { return }
        lease?.operation?.cancel()
        lease = Lease(requestID: requestID, outputContext: context, token: UUID(), operation: nil)
    }

    public func cancel(requestID: UUID) {
        guard lease?.requestID == requestID else { return }
        lease?.operation?.cancel()
        lease = nil
    }

    /// Permanently closes this snapshot. A saved configuration must create a new refiner.
    public func invalidate() {
        invalidated = true
        lease?.operation?.cancel()
        lease = nil
    }

    public func refine(text: String, locale: Locale, requestID: UUID) async throws -> String {
        guard let lease, lease.requestID == requestID, !invalidated else { throw IOSAIProviderError.cancelled }
        let token = lease.token
        let deadline = clock.nowMilliseconds &+ 2_000
        try liveContext(requestID: requestID, text: text, locale: locale, token: token)
        guard IOSAIPrivacy.redact(text) == text else { throw IOSAIProviderError.evidenceChanged }

        let settings = try cloudSettings(snapshot)
        let body = try IOSVoiceCloudCodec.requestBody(
            text: text, locale: locale, settings: settings, speed: snapshot.aiResponseSpeed
        )
        let operation: any IOSAICloudOperation
        operation = try await transport.makeOperation()
        guard !Task.isCancelled else { operation.cancel(); throw IOSAIProviderError.cancelled }
        guard self.lease?.token == token, !invalidated else {
            operation.cancel()
            throw IOSAIProviderError.cancelled
        }
        self.lease?.operation = operation
        defer { if self.lease?.token == token { self.lease = nil } }

        do {
            try liveContext(requestID: requestID, text: text, locale: locale, token: token)
            guard clock.nowMilliseconds < deadline else { throw IOSAIProviderError.deadlineExceeded }
            guard let key = credential(currentConfiguration()), !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw IOSAIProviderError.missingCredential
            }
            do { try IOSCloudSettings.validateKey(key) }
            catch { throw IOSAIProviderError.invalidCredential }
            var request = URLRequest(url: settings.endpoint)
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            // This check stays adjacent to credential access and physical start with no await.
            try liveContext(requestID: requestID, text: text, locale: locale, token: token)
            let now = clock.nowMilliseconds
            guard now < deadline else { throw IOSAIProviderError.deadlineExceeded }
            try operation.start(request, timeout: Double(deadline - now) / 1_000)
            let response = try await withTaskCancellationHandler {
                try await operation.value()
            } onCancel: {
                operation.cancel()
            }
            try liveContext(requestID: requestID, text: text, locale: locale, token: token)
            let candidate = try IOSVoiceCloudCodec.responseText(response)
            let validated = try VoiceRefinementPolicy.validated(candidate, raw: text, locale: locale)
            try liveContext(requestID: requestID, text: text, locale: locale, token: token)
            return validated
        } catch let error as IOSAIProviderError {
            operation.cancel()
            throw error
        } catch let error as VoiceRefinementError {
            operation.cancel()
            throw error
        } catch {
            operation.cancel()
            throw Task.isCancelled ? IOSAIProviderError.cancelled : IOSAIProviderError.transportFailure
        }
    }

    private func cloudSettings(_ configuration: IOSConfiguration) throws(IOSAIProviderError) -> IOSCloudSettings {
        do { return try IOSCloudSettings(endpoint: configuration.cloudEndpoint, model: configuration.cloudModel) }
        catch { throw .invalidConfiguration }
    }

    @discardableResult
    private func liveContext(requestID: UUID, text: String, locale: Locale, token: UUID) throws(IOSAIProviderError) -> IOSVoiceRefinementContext {
        guard !Task.isCancelled else { throw .cancelled }
        guard let active = lease, active.token == token, active.requestID == requestID, !invalidated else {
            throw .cancelled
        }
        guard let value = context(requestID), value.request.requestID == requestID,
              value.take == active.outputContext.take,
              value.target == active.outputContext.target,
              value.request.text == text, value.rawFinal == text,
              value.request.localeIdentifier == locale.identifier,
              value.request.privacy == .cloudAllowed,
              value.configuration.provider == .cloud,
              value.configuration.aiMasterEnabled,
              value.configuration.settings.enabled,
              value.configuration.settings.refinementEnabled,
              value.configuration.revision == snapshot.behaviorRevision,
              value.environment.foreground, !value.environment.secure,
              value.environment.target == value.target,
              value.environment.targetRevision == value.targetRevision,
              value.cloudAllowed else { throw .staleRequest }
        let current = currentConfiguration()
        guard current == snapshot else { throw .staleRequest }
        guard current.provider == .cloud,
              !current.privacyMode,
              current.aiMasterEnabled,
              current.voiceSettings.enabled,
              current.voiceSettings.refinementEnabled else { throw .admissionDenied }
        let settings = try cloudSettings(current)
        guard let consent = current.voiceCloudConsent,
              consent.isValid,
              settings.address.matches(origin: consent.origin, target: consent.target) else { throw .admissionDenied }
        return value
    }
}
