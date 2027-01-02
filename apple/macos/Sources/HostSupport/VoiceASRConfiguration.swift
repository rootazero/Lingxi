import Foundation
import LingxiAIShared

public struct VoiceASRConfiguration: Codable, Equatable, Sendable {
    public struct Consent: Codable, Equatable, Sendable {
        public static let requiredFieldScope = "audio.wav,model,language"
        public let origin: String
        public let target: String
        public let fieldScope: String
        public let policyRevision: UInt64
        public let granted: Bool
    }

    public let endpoint: String
    public let model: String
    public let apiKey: String?
    public let keyTarget: String?
    public private(set) var consent: Consent?

    // CloudEndpoint validates the raw address, but its completionsURL adds a chat path.
    private static func address(_ raw: String) throws -> (origin: String, target: String) {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let origin = try CloudEndpoint(text).origin
        guard origin.hasPrefix("https://"), let parts = URLComponents(string: text) else {
            throw CloudEndpoint.ValidationError.invalidAddress
        }
        let target = origin + parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        guard URL(string: target)?.absoluteString == target else { throw CloudEndpoint.ValidationError.invalidAddress }
        return (origin, target)
    }

    public var validatedTarget: String? { try? Self.address(endpoint).target }

    public var isAuthorized: Bool {
        guard let consent, consent.granted, consent.policyRevision == 1,
              consent.fieldScope == Consent.requiredFieldScope,
              let address = try? Self.address(endpoint) else { return false }
        return consent.origin == address.origin && consent.target == address.target
    }

    public var canTranscribe: Bool {
        guard isAuthorized, keyTarget == validatedTarget, let apiKey else { return false }
        return !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !model.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            !apiKey.isEmpty && apiKey.utf8.allSatisfy { (33...126).contains($0) }
    }

    public mutating func setConsent(granted: Bool) throws {
        let address = try Self.address(endpoint)
        consent = Consent(origin: address.origin, target: address.target, fieldScope: Consent.requiredFieldScope,
                          policyRevision: 1, granted: granted)
    }

    fileprivate init(previous: Self?, endpoint: String, model: String, key: CloudKeyUpdate) throws {
        let address = try Self.address(endpoint)
        let changed = previous?.validatedTarget != address.target
        self.endpoint = address.target
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousKey = previous?.keyTarget == address.target ? previous?.apiKey : nil
        apiKey = key.resolve(previous: previousKey, targetChanged: changed)
        keyTarget = apiKey == nil ? nil : address.target
        consent = changed ? nil : previous?.consent
    }
}

extension LingxiConfiguration {
    public mutating func updateVoiceASR(endpoint: String, model: String, key: CloudKeyUpdate) throws {
        voiceASR = try VoiceASRConfiguration(previous: voiceASR, endpoint: endpoint, model: model, key: key)
    }
}
