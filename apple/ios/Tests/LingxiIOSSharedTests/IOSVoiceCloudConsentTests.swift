import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSVoiceCloudConsentTests {
    private let consent = IOSVoiceCloudConsent(
        origin: "https://api.deepseek.com",
        policyRevision: 1,
        fieldScope: IOSVoiceCloudConsent.requiredFieldScope,
        granted: true
    )

    @Test func voiceConsentRoundTripsIndependentlyFromL2AndL3() throws {
        let configuration = IOSConfiguration()
            .withVoiceCloudConsent(consent)
            .withAI(
                masterEnabled: true,
                l2Enabled: true,
                provider: .cloud,
                responseSpeed: .balanced,
                consent: IOSL2Consent(
                    origin: "https://api.deepseek.com",
                    policyRevision: 9,
                    fieldScope: "cloud-l2-v1:composition.keys,composition.candidates,context",
                    granted: true
                )
            )
        let decoded = try JSONDecoder().decode(IOSConfiguration.self, from: JSONEncoder().encode(configuration))

        #expect(decoded.voiceCloudConsent == consent)
        #expect(decoded.l2Consent?.policyRevision == 9)
        #expect(decoded.l3AutoConsent == nil)
    }

    @Test(arguments: [1, 2])
    func oldSchemasDefaultToNoVoiceGrant(_ schema: Int) throws {
        let data = Data("{\"schemaVersion\":\(schema),\"inputScheme\":\"quanpin\"}".utf8)
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(configuration.voiceCloudConsent == nil)
    }

    @Test func changingOriginClearsVoiceConsentButSameOriginModelChangeRetainsIt() throws {
        let configuration = IOSConfiguration().withVoiceCloudConsent(consent)
        let sameOrigin = try configuration.withCloudSettings(
            endpoint: configuration.cloudEndpoint,
            model: "replacement-model",
            apiKey: nil
        )
        let changedOrigin = try configuration.withCloudSettings(
            endpoint: "https://api.minimaxi.com/v1/chat/completions",
            model: "replacement-model",
            apiKey: nil
        )

        #expect(sameOrigin.voiceCloudConsent == consent)
        #expect(changedOrigin.voiceCloudConsent == nil)
    }

    @Test func storeSavePreservesVoiceConsentAndUnknownFields() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let json = #"{"schemaVersion":2,"inputScheme":"quanpin","voiceCloudConsent":{"origin":"https://api.deepseek.com","policyRevision":1,"fieldScope":"cloud-voice-refine-v1:transcript","granted":true},"future":{"preserve":true}}"#
        try Data(json.utf8).write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let loaded = try store.load()
        try store.save(loaded.withVoiceSettings(IOSVoiceSettings(enabled: true)))
        let saved = try store.load()
        let savedJSON = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])

        #expect(saved.voiceCloudConsent == consent)
        #expect(saved.voiceEnabled)
        #expect(savedJSON["future"] as? [String: Bool] == ["preserve": true])
    }

    @Test func revokingVoiceConsentRemovesPersistedGrant() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withVoiceCloudConsent(consent))
        try store.save(IOSConfiguration().withVoiceCloudConsent(nil))

        let savedJSON = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("config.json"))) as? [String: Any])
        #expect(savedJSON["voiceCloudConsent"] == nil)
        #expect(try store.load().voiceCloudConsent == nil)
    }

    @Test func changingCloudOriginRemovesPersistedVoiceGrant() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration().withVoiceCloudConsent(consent))
        let changed = try store.load().withCloudSettings(
            endpoint: "https://api.minimaxi.com/v1/chat/completions",
            model: "replacement-model", apiKey: nil)
        try store.save(changed)

        #expect(try store.load().voiceCloudConsent == nil)
    }
}
