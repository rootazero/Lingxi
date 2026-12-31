import Foundation
import LingxiAIShared

public enum IOSCloudSettingsError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpoint, invalidModel, invalidKey

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: "请检查 HTTPS 或回环 IP 地址，密钥请填入 Key 栏。"
        case .invalidModel: "请填写有效的模型名称。"
        case .invalidKey: "请检查 Key 栏中的密钥。"
        }
    }
}

public struct IOSCloudSettings: Equatable, Sendable {
    public static let defaultEndpoint = "https://api.deepseek.com/v1/chat/completions"
    public static let maximumModelBytes = 256
    public static let defaultModel = "deepseek-chat"
    public let address: CloudEndpoint
    public var endpoint: URL { address.completionsURL }
    public var origin: String { address.origin }
    public var consentTarget: String { address.consentTarget }
    public let model: String

    public init(endpoint: String = Self.defaultEndpoint, model: String = Self.defaultModel) throws(IOSCloudSettingsError) {
        guard let address = try? CloudEndpoint(endpoint) else { throw .invalidEndpoint }
        self.address = address
        let normalizedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedModel.isEmpty, normalizedModel.utf8.count <= Self.maximumModelBytes,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw .invalidModel }
        self.model = normalizedModel
    }

    public func authorizesCandidates(_ consent: IOSL2Consent?) -> Bool {
        guard let consent else { return false }
        return consent.granted && consent.policyRevision > 0 && consent.fieldScope == IOSL2Consent.requiredFieldScope
            && address.matches(origin: consent.origin, target: consent.target)
    }

    public func authorizesVoice(_ consent: IOSVoiceCloudConsent?) -> Bool {
        guard let consent else { return false }
        return consent.isValid && address.matches(origin: consent.origin, target: consent.target)
    }

    public static func validateKey(_ key: String?) throws(IOSCloudSettingsError) {
        guard let key else { return }
        guard key.utf8.count <= 4096,
              !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw .invalidKey }
    }
}
