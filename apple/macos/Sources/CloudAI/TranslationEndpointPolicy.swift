import Foundation
import TranslationContracts

public enum CloudTranslationError: Error, Equatable, Sendable {
    case endpointNotApproved, invalidEndpoint, notConfigured, invalidSource, invalidResponse
}
public enum TranslationEndpointPolicy {
    public static func validate(endpoint: String, approval: TranslationEndpointApproval?) throws -> URL {
        guard approval?.purpose == "translation", approval?.endpoint == endpoint else {
            throw CloudTranslationError.endpointNotApproved
        }
        guard let url = URL(string: endpoint), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw CloudTranslationError.invalidEndpoint
        }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard parts.scheme?.lowercased() == "https" || (loopback && parts.scheme?.lowercased() == "http") else {
            throw CloudTranslationError.invalidEndpoint
        }
        return url
    }
}
