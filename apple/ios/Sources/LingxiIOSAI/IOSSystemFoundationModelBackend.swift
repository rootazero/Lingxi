import Foundation
import FoundationModels

@MainActor public struct IOSSystemFoundationModelBackend: IOSAILocalBackend {
    public init() {}

    public var availability: IOSAIAvailability {
        switch SystemLanguageModel.default.availability {
        case .available: return .available
        case let .unavailable(reason):
            switch reason {
            case .deviceNotEligible: return .unavailable("deviceNotEligible")
            case .appleIntelligenceNotEnabled: return .unavailable("appleIntelligenceNotEnabled")
            case .modelNotReady: return .unavailable("modelNotReady")
            @unknown default: return .unavailable("unknownModelAvailability")
            }
        @unknown default: return .unavailable("unknownModelAvailability")
        }
    }

    public func respond(instructions: String, prompt: String, maximumResponseTokens: Int) async throws(IOSAIProviderError) -> String {
        if case let .unavailable(reason) = availability { throw .localUnavailable(reason) }
        guard !Task.isCancelled else { throw .cancelled }
        let session = LanguageModelSession(instructions: instructions)
        do {
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: maximumResponseTokens))
            guard !Task.isCancelled else { throw IOSAIProviderError.cancelled }
            return response.content
        } catch let error as IOSAIProviderError { throw error }
        catch { throw Task.isCancelled ? .cancelled : .localFailure }
    }
}
