import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSCloudConfigurationTests {
    @Test func immutableReplacementAndUnknownFieldsSurviveSave() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let originalBytes = Data(#"{"schemaVersion":1,"scheme":"xiaohe","future":{"flag":true},"cloudApiKey":"dummy-not-secret"}"#.utf8)
        try originalBytes.write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let original = try store.load()
        let next = try original.withCloudSettings(endpoint: "https://api.minimaxi.com/v1/", model: " MiniMax-Text-01 ", apiKey: original.cloudApiKey)
            .withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .deep, consent: nil)
            .withBehaviorRevision(8)
        try store.save(next)
        #expect(original.cloudModel == "deepseek-chat")
        #expect(next.cloudEndpoint == "https://api.minimaxi.com/v1/chat/completions")
        #expect(try store.load() == next.withBehaviorRevision(1))
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect((saved["future"] as? [String: Bool])?["flag"] == true)
        #expect(next.cloudApiKey == "dummy-not-secret")
        let granted = next.withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .deep,
            consent: .init(origin: "https://api.minimaxi.com", policyRevision: 7,
                           fieldScope: "cloud-l2-v1:composition.keys,composition.candidates,context", granted: true))
        try store.save(granted)
        #expect(try store.load().l2Consent?.granted == true)
        try store.save(try next.withCloudSettings(endpoint: next.cloudEndpoint, model: next.cloudModel, apiKey: nil))
        #expect(try store.load().cloudApiKey == nil)
        #expect(try store.load().l2Consent == nil)
    }

    @Test func failedSavePreservesBytesAndEffectiveConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let bytes = Data(#"{"schemaVersion":99,"inputScheme":"quanpin","future":true}"#.utf8)
        try bytes.write(to: url)
        let original = IOSConfiguration()
        let next = try original.withCloudSettings(endpoint: "https://api.minimaxi.com", model: "test", apiKey: "dummy-not-secret")
        #expect(throws: IOSConfigurationStoreError.unsupportedSchema) {
            try AppGroupStore(sharedDirectoryURL: directory).save(next)
        }
        #expect(try Data(contentsOf: url) == bytes)
        #expect(original.cloudEndpoint == IOSCloudSettings.defaultEndpoint)
    }

    @Test(arguments: ["https://api.deepseek.com", "https://api.deepseek.com/v1", "https://api.deepseek.com/v1/", "https://api.deepseek.com/v1/chat/completions", "https://API.DEEPSEEK.COM:443/v1/chat/completions/"])
    func normalizesEndpointOnce(endpoint: String) throws {
        #expect(try IOSCloudSettings(endpoint: endpoint, model: "deepseek-chat").endpoint.absoluteString == IOSCloudSettings.defaultEndpoint)
    }

    @Test(arguments: ["http://api.deepseek.com", "https://evil.invalid/v1", "https://api.deepseek.com.evil.invalid", "https://x@api.deepseek.com", "https://api.deepseek.com:444", "https://api.deepseek.com/v1?x=1", "https://api.deepseek.com/#x", "https://api.deepseek.com/v1/chat/completions/chat/completions", "https://api.deepseek.com/%76%31", "https://api.deepseek.com/v1\n"])
    func invalidEndpointsAreRejected(endpoint: String) {
        #expect(throws: IOSCloudSettingsError.invalidEndpoint) { try IOSCloudSettings(endpoint: endpoint, model: "test") }
    }

    @Test(arguments: ["", "  ", String(repeating: "x", count: 257), "model\nname"])
    func invalidModelsAreRejected(model: String) {
        #expect(throws: IOSCloudSettingsError.invalidModel) { try IOSCloudSettings(model: model) }
    }

    @Test(arguments: ["dummy\r\nInjected: value", "dummy\u{0}", "dummy\u{7f}"])
    func headerControlsAreRejected(key: String) {
        #expect(throws: IOSCloudSettingsError.invalidKey) { try IOSCloudSettings.validateKey(key) }
    }

    @Test(arguments: [1, 2]) func migrationPersistsCanonicalDefaults(schema: Int) throws {
        let bytes = Data("{\"schemaVersion\":\(schema),\"inputScheme\":\"xiaohe\",\"cloudApiKey\":\"dummy-not-secret\"}".utf8)
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: bytes)
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration)) as? [String: Any])
        #expect(object["cloudEndpoint"] as? String == "https://api.deepseek.com/v1/chat/completions")
        #expect(object["cloudModel"] as? String == "deepseek-chat")
        #expect(object["cloudApiKey"] as? String == "dummy-not-secret")
    }
}
