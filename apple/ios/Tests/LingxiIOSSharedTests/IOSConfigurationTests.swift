import Foundation
import Testing
@testable import LingxiIOSShared

struct IOSConfigurationTests {
    @Test(arguments: [IOSInputScheme.quanpin, .xiaohe])
    func roundTripUsesNamedSchemeWithoutMutatingOriginal(_ scheme: IOSInputScheme) throws {
        let original = IOSConfiguration(scheme: .quanpin, cloudApiKey: "reserved-test-value")
        let changed = original.withScheme(scheme)
        let data = try JSONEncoder().encode(changed)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(object["inputScheme"] as? String == (scheme == .quanpin ? "quanpin" : "xiaohe"))
        #expect(object["schemaVersion"] == nil)
        #expect(object["scheme"] == nil)
        #expect(object["showPinyinInCandidates"] as? Bool == false)
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: data) == changed)
        #expect(original.scheme == .quanpin)
        #expect(changed.cloudApiKey == "reserved-test-value")
    }

    @Test(arguments: ["{\"schemaVersion\":99,\"scheme\":\"xiaohe\"}",
                      "{\"version\":99,\"schemaVersion\":1,\"inputScheme\":\"xiaohe\"}",
                      "{\"version\":1,\"inputScheme\":0}",
                      "{\"schemaVersion\":\"1\",\"scheme\":0}"])
    func unsupportedConfigurationIsReportedAndDefaultsAreLocal(_ json: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(json.utf8).write(to: directory.appendingPathComponent("config.json"))
        let result = AppGroupStore(sharedDirectoryURL: directory).loadForActivation()
        #expect(result.configuration == IOSConfiguration())
        #expect(result.configuration.cloudApiKey == nil)
        #expect(result.issue != nil)
    }

    @Test(arguments: [IOSConfigurationStoreError.invalidJSON, .unsupportedSchema, .unsupportedScheme])
    func storeFailureDoesNotClaimAnEffectiveInputScheme(_ error: IOSConfigurationStoreError) {
        #expect(!error.localizedDescription.contains("暂用"))
        #expect(!error.localizedDescription.contains("默认设置"))
        #expect(!error.localizedDescription.contains("全拼"))
    }

    @Test func pinyinVisibilitySettingRoundTripsWithoutMutatingOriginal() throws {
        let original = IOSConfiguration()
        let changed = original.withShowPinyinInCandidates(true)
        let data = try JSONEncoder().encode(changed)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["showPinyinInCandidates"] as? Bool == true)
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: data) == changed)
        #expect(original.showPinyinInCandidates == false)
    }

    @Test(arguments: ["{}", "{\"version\":1}", "{\"schemaVersion\":1}"])
    func partialConfigurationsUsePortableDefaults(_ json: String) throws {
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: Data(json.utf8)) == IOSConfiguration())
    }

    @Test func canonicalKeysTakePrecedenceOverLegacyAliases() throws {
        let json = #"{"version":1,"schemaVersion":99,"inputScheme":"xiaohe","scheme":"quanpin"}"#
        let configuration = try JSONDecoder().decode(IOSConfiguration.self, from: Data(json.utf8))
        #expect(configuration.scheme == .xiaohe)
    }

    @Test(arguments: ["ziranma", "future-scheme"])
    func unavailableSchemeSurvivesUnrelatedChanges(_ rawScheme: String) throws {
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "inputScheme": rawScheme])
        let original = try JSONDecoder().decode(IOSConfiguration.self, from: data)
        #expect(original.scheme == .quanpin)
        let changed = original.withShowPinyinInCandidates(true).withCloudApiKey("reserved-test-value")
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(changed)) as? [String: Any])
        #expect(object["inputScheme"] as? String == rawScheme)
        #expect(object["showPinyinInCandidates"] as? Bool == true)
        let selected = original.withScheme(.xiaohe)
        let selectedObject = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(selected)) as? [String: Any])
        #expect(selectedObject["inputScheme"] as? String == "xiaohe")
    }

    @Test func missingConfigurationUsesLocalDefaultsWithoutCreatingFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        #expect(try store.load() == IOSConfiguration())
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
