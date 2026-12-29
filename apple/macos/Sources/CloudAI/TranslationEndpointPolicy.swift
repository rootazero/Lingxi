import LingxiAIShared
import Foundation
import TranslationContracts

public enum CloudTranslationError: Error, Equatable, Sendable {
    case endpointNotApproved, invalidEndpoint, notConfigured, invalidSource, invalidResponse
}
public enum TranslationEndpointPolicy {
    public static func validate(endpoint: String, approval: TranslationEndpointApproval?) throws -> URL {
        guard let address = try? CloudEndpoint(endpoint) else { throw CloudTranslationError.invalidEndpoint }
        guard let approval, approval.purpose == "translation",
              approval.endpoint == address.consentTarget else { throw CloudTranslationError.endpointNotApproved }
        return address.completionsURL
    }
}
