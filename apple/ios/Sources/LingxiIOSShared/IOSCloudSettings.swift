import Foundation
import LingxiAIShared

public enum IOSCloudSettingsError: Error, Equatable, Sendable {
    case invalidEndpoint, invalidModel, invalidKey
}

/// Configuration boundary; the official origin policy remains in LingxiAIShared.
public struct IOSCloudSettings: Equatable, Sendable {
    public static let defaultEndpoint = "https://api.deepseek.com/v1/chat/completions"
    public static let defaultModel = "deepseek-chat"
    public let endpoint: URL
    public let origin: String
    public let model: String

    public init(endpoint: String = Self.defaultEndpoint, model: String = Self.defaultModel) throws(IOSCloudSettingsError) {
        guard !endpoint.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let origin = OfficialCloudProvider.canonicalOrigin(forEndpoint: endpoint),
              let components = URLComponents(string: endpoint.trimmingCharacters(in: .whitespaces)),
              ["", "/", "/v1", "/v1/", "/v1/chat/completions", "/v1/chat/completions/", "/chat/completions", "/chat/completions/"].contains(components.percentEncodedPath)
        else { throw .invalidEndpoint }
        let path = components.percentEncodedPath.hasPrefix("/chat/") ? "/chat/completions" : "/v1/chat/completions"
        guard let url = URL(string: origin + path) else { throw .invalidEndpoint }
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedModel.isEmpty, normalizedModel.utf8.count <= 256,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw .invalidModel }
        self.endpoint = url
        self.origin = origin
        self.model = normalizedModel
    }

    public static func validateKey(_ key: String?) throws(IOSCloudSettingsError) {
        guard let key else { return }
        guard key.utf8.count <= 4096,
              !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw .invalidKey }
    }
}
