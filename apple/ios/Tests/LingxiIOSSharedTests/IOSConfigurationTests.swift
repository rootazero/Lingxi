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
        #expect(object["schemaVersion"] as? Int == 1)
        #expect(object["scheme"] as? String == (scheme == .quanpin ? "quanpin" : "xiaohe"))
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: data) == changed)
        #expect(original.scheme == .quanpin)
        #expect(changed.cloudApiKey == "reserved-test-value")
    }

    @Test(arguments: ["{}", "{\"schemaVersion\":99,\"scheme\":\"xiaohe\"}",
                      "{\"schemaVersion\":1,\"scheme\":\"unknown\"}",
                      "{\"schemaVersion\":1}", "{\"schemaVersion\":\"1\",\"scheme\":0}"])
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

    @Test func missingConfigurationUsesLocalDefaultsWithoutCreatingFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        #expect(try store.load() == IOSConfiguration())
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
