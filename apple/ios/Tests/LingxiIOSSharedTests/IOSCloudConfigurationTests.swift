import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSCloudConfigurationTests {
    @Test func legacyModelIsTrimmedOnDecode() throws {
        let config = try JSONDecoder().decode(IOSConfiguration.self, from: Data(#"{"schemaVersion":1,"scheme":"xiaohe","cloudModel":"  test  "}"#.utf8))
        #expect(config.cloudModel == "test")
    }

    @Test func legacyIOSConsentUsesTheOriginalIOSPaths() throws {
        let origin = "https://api.deepseek.com"
        for (suffix, equivalent) in [("", true), ("/v1", true), ("/v1/chat/completions", true),
                                     ("/chat/completions/", true), ("/v1/chat/completions//", false), ("/v1?x=1", false)] {
            let json: [String: Any] = [
                "schemaVersion": 1, "scheme": "xiaohe", "cloudEndpoint": origin + suffix, "cloudApiKey": "fixture",
                "l2Consent": ["origin": origin, "policyRevision": 1, "fieldScope": IOSL2Consent.requiredFieldScope, "granted": true],
                "l3_auto_consent": ["origin": origin, "policyRevision": 3, "fieldScope": "cloud-l3-auto-v1:produced-sentence", "granted": true],
                "voiceCloudConsent": ["origin": origin, "policyRevision": 2, "fieldScope": IOSVoiceCloudConsent.requiredFieldScope, "granted": true]
            ]
            let config = try JSONDecoder().decode(IOSConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
            #expect(config.cloudApiKey == "fixture")
            let updated = try config.withCloudSettings(endpoint: config.cloudEndpoint, model: "m", key: .set("replacement"))
            let saved = try JSONDecoder().decode(IOSConfiguration.self, from: JSONEncoder().encode(updated))
            let address = try IOSCloudSettings(endpoint: saved.cloudEndpoint)
            #expect((saved.l2Consent != nil) == equivalent)
            #expect((saved.l3AutoConsent != nil) == equivalent)
            #expect((saved.voiceCloudConsent != nil) == equivalent)
            #expect(address.authorizesCandidates(saved.l2Consent) == equivalent)
            #expect(address.authorizesVoice(saved.voiceCloudConsent) == equivalent)
        }
    }

    @Test func cloudKeyBindingVectors() throws {
        struct Vector: Decodable { let usable: Bool; let config: IOSConfiguration }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../testdata/cloud-key-bindings.json")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [Any])
        for row in rows {
            let vector = try JSONDecoder().decode(Vector.self, from: JSONSerialization.data(withJSONObject: row))
            #expect((vector.config.cloudApiKey != nil) == vector.usable)
            #expect(vector.config.cloudModel == "example")
        }
    }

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
        let persisted = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(persisted["cloudKeyTarget"] as? String == next.cloudEndpoint)
        let granted = next.withAI(masterEnabled: true, l2Enabled: true, provider: .cloud, responseSpeed: .deep,
            consent: .init(origin: "https://api.minimaxi.com", policyRevision: 7,
                           fieldScope: "cloud-l2-v1:composition.keys,composition.candidates,context", granted: true))
        try store.save(granted)
        #expect(try store.load().l2Consent?.granted == true)
        try store.save(try next.withCloudSettings(endpoint: next.cloudEndpoint, model: next.cloudModel, apiKey: nil))
        #expect(try store.load().cloudApiKey == nil)
        let cleared = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(cleared["cloudKeyTarget"] == nil)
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

    @Test func acceptsCompatiblePrefixesAndPorts() throws {
        for raw in ["https://evil.invalid/v1", "https://api.deepseek.com.evil.invalid", "https://api.deepseek.com:444",
                    "https://api.deepseek.com/v1?x=1", "https://api.deepseek.com/%76%31",
                    "https://api.deepseek.com/v1/chat/completions/chat/completions"] {
            let accepted = (try? IOSCloudSettings(endpoint: raw)) != nil
            #expect(accepted)
        }
    }

    @Test func targetChangesClearKeysAndIndependentGrants() throws {
        let origin = "https://example.org"
        let initial = try IOSConfiguration().withCloudSettings(endpoint: origin, model: "m", key: .set("synthetic"))
            .withL2Consent(.init(origin: origin, policyRevision: 1, fieldScope: IOSL2Consent.requiredFieldScope, granted: true))
            .withVoiceCloudConsent(.init(origin: origin, policyRevision: 2, granted: true))
        let equivalent = try initial.withCloudSettings(endpoint: origin + "/v1", model: "m2", key: .keep)
        #expect(equivalent.cloudApiKey != nil && equivalent.l2Consent != nil && equivalent.voiceCloudConsent != nil)
        for suffix in [":8443", "/team", "?v=2"] {
            let next = try initial.withCloudSettings(endpoint: origin + suffix, model: "m", key: .keep)
            #expect(next.cloudApiKey == nil && next.l2Consent == nil && next.voiceCloudConsent == nil)
            let retyped = try initial.withCloudSettings(endpoint: origin + suffix, model: "m", key: .set("synthetic"))
            #expect(retyped.cloudApiKey != nil && retyped.l2Consent == nil && retyped.voiceCloudConsent == nil)
        }
    }

    @Test(arguments: ["http://api.deepseek.com", "https://x@api.deepseek.com", "https://api.deepseek.com/#x", "https://api.deepseek.com/v1\n"])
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
    @Test func cloudEndpointVectors() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../testdata/cloud-endpoints.tsv")
        for (index, row) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").enumerated() {
            let fields = row.split(separator: "\t").map(String.init)
            let raw = fields[0], expected = fields[1] == "-" ? nil : fields[1]
            let matches = (try? IOSCloudSettings(endpoint: raw).endpoint.absoluteString) == expected
            #expect(matches, "vector \(index)")
        }
    }
}
