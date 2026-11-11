import Foundation
import LingxiAIShared
import LingxiIOSShared

public struct IOSAIProviderRequest: Equatable, Sendable {
    public let hostEpoch: UInt64
    public let envelope: AIL2Request
    public init(hostEpoch: UInt64, envelope: AIL2Request) {
        self.hostEpoch = hostEpoch
        self.envelope = envelope
    }
}

public struct IOSAIProviderContext: Equatable, Sendable {
    public let active: Bool
    public let hostEpoch: UInt64
    public let sessionID: UInt64
    public let activationID: UInt64
    public let generation: UInt64
    public let secureInput: Bool
    public let fullAccess: Bool

    public init(active: Bool = false, hostEpoch: UInt64 = 0, sessionID: UInt64 = 0,
                activationID: UInt64 = 0, generation: UInt64 = 0,
                secureInput: Bool = true, fullAccess: Bool = false) {
        self.active = active
        self.hostEpoch = hostEpoch
        self.sessionID = sessionID
        self.activationID = activationID
        self.generation = generation
        self.secureInput = secureInput
        self.fullAccess = fullAccess
    }
}

public enum IOSAIProviderError: Error, Equatable, Sendable {
    case admissionDenied, staleRequest, deadlineExceeded, cancelled, busy
    case invalidConfiguration, missingCredential, invalidCredential
    case invalidRequest, evidenceChanged, requestTooLarge, responseTooLarge, invalidResponse
    case redirectRefused, httpStatus(Int), transportFailure
    case localUnavailable(String), localFailure
}

public enum IOSAIAvailability: Equatable, Sendable {
    case available
    case unavailable(String)
}

public struct IOSAIProviderAvailability: Equatable, Sendable {
    public let local: IOSAIAvailability
    public let cloud: IOSAIAvailability
}

@MainActor public protocol IOSLanguageModelProvider: Sendable {
    func run(_ request: IOSAIProviderRequest) async throws(IOSAIProviderError) -> AIL2ProviderRawResult
    func cancel(requestID: UInt64)
    func cancelAll()
}

@MainActor public protocol IOSAILocalBackend: Sendable {
    var availability: IOSAIAvailability { get }
    func respond(instructions: String, prompt: String, maximumResponseTokens: Int) async throws(IOSAIProviderError) -> String
}

/// Preparation is credential-free and must not start I/O. start() is synchronous,
/// so live admission, credential access and physical resume share one actor turn.
@MainActor public protocol IOSAICloudTransport: Sendable {
    func makeOperation() async throws(IOSAIProviderError) -> any IOSAICloudOperation
}

public protocol IOSAICloudOperation: Sendable {
    @MainActor func start(_ request: URLRequest, timeout: TimeInterval) throws(IOSAIProviderError)
    func value() async throws(IOSAIProviderError) -> Data
    nonisolated func cancel()
}
