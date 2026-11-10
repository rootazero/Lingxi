import Foundation
import Testing
@testable import LingxiIOSShared

struct AppGroupStoreTests {
    private let files = FileManager.default
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws { try files.createDirectory(at: directory, withIntermediateDirectories: true) }

    @Test func schemeSavePreservesUnknownJSONAndUsesPrivateAtomicReplacement() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let old = Data("{\"schemaVersion\":1,\"scheme\":\"quanpin\",\"cloudApiKey\":\"reserved\",\"future\":{\"enabled\":true,\"items\":[1,null,\"value\"]}}".utf8)
        try old.write(to: url)
        let oldLink = directory.appendingPathComponent("old-config-link")
        try files.linkItem(at: url, to: oldLink)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(try store.load().withScheme(.xiaohe))
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["inputScheme"] as? String == "xiaohe")
        #expect(object["version"] as? Int == 1)
        #expect(object["scheme"] == nil)
        #expect(object["schemaVersion"] == nil)
        #expect(object["cloudApiKey"] as? String == "reserved")
        let future = try #require(object["future"] as? [String: Any])
        #expect(future["enabled"] as? Bool == true)
        #expect((future["items"] as? [Any])?.count == 3)
        #expect(try Data(contentsOf: oldLink) == old) // In-place writes would change this hard link.
        let attributes = try files.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try files.contentsOfDirectory(atPath: directory.path).sorted() == ["config.json", "old-config-link"])
    }

    @Test func pinyinSaveRetainsPortableSchemeUnknownValuesAndClearsAPIKey() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = #"{"version":1,"inputScheme":"ziranma","cloudApiKey":"reserved","page_size":6,"future":{"items":[1,null,"value"]},"futureNull":null}"#
        try Data(original.utf8).write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let loaded = try store.load()
        #expect(loaded.scheme == .quanpin)
        #expect(loaded.showPinyinInCandidates == false)
        try store.save(loaded.withShowPinyinInCandidates(true).withCloudApiKey(nil))
        #expect(try store.load().showPinyinInCandidates)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["inputScheme"] as? String == "ziranma")
        #expect(object["page_size"] as? Int == 6)
        #expect(object["cloudApiKey"] == nil)
        #expect(object["futureNull"] is NSNull)
        #expect(((object["future"] as? [String: Any])?["items"] as? [Any])?.count == 3)
        #expect((object["future"] as? NSDictionary) == (["items": [1, NSNull(), "value"]] as NSDictionary))
    }

    @Test func firstWriteIsPrivateAndSettingsNeverCreateLearningStorage() throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory.appendingPathComponent("new"))
        try store.save(IOSConfiguration(scheme: .xiaohe))
        #expect(try store.load().scheme == .xiaohe)
        let path = directory.appendingPathComponent("new/config.json").path
        #expect((try files.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try files.contentsOfDirectory(atPath: directory.appendingPathComponent("new").path) == ["config.json"])
    }

    @Test(arguments: ["not json", "{\"schemaVersion\":2,\"scheme\":\"quanpin\"}"])
    func failedSaveDoesNotOverwriteUnreadableSchema(_ json: String) throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let old = Data(json.utf8)
        try old.write(to: url)
        #expect(throws: IOSConfigurationStoreError.self) {
            try AppGroupStore(sharedDirectoryURL: directory).save(IOSConfiguration(scheme: .xiaohe))
        }
        #expect(try Data(contentsOf: url) == old)
    }

    @Test func unavailableGroupFallsBackToExtensionLocalSettingsAndCanSwitchBothSchemes() throws {
        defer { try? files.removeItem(at: directory) }
        let result = AppGroupStore(sharedDirectoryURL: nil, localDirectoryURL: directory).loadForActivation()
        #expect(result.store.storage == .local)
        #expect(result.issue == .sharedContainerUnavailable)
        #expect(result.configuration.scheme == .quanpin)
        try result.store.save(result.configuration.withScheme(.xiaohe))
        #expect(try result.store.load().scheme == .xiaohe)
        try result.store.save(result.configuration.withScheme(.quanpin))
        #expect(try result.store.load().scheme == .quanpin)
    }

    @Test func inaccessibleGroupConfigFallsBackWithoutClaimingSharedSynchronization() throws {
        defer { try? files.removeItem(at: directory) }
        let shared = directory.appendingPathComponent("shared")
        try files.createDirectory(at: shared.appendingPathComponent("config.json"), withIntermediateDirectories: true)
        let local = directory.appendingPathComponent("local")
        try AppGroupStore(sharedDirectoryURL: local).save(IOSConfiguration(scheme: .xiaohe))
        let result = AppGroupStore(sharedDirectoryURL: shared, localDirectoryURL: local).loadForActivation()
        #expect(result.store.storage == .local)
        #expect(result.configuration.scheme == .xiaohe)
        #expect(result.issue != nil)
    }

    @Test func noStorageStillProvidesSwitchableInMemoryConfigurationButCannotClaimSave() throws {
        defer { try? files.removeItem(at: directory) }
        let result = AppGroupStore(sharedDirectoryURL: nil).loadForActivation()
        #expect(result.store.storage == .memory)
        #expect(result.configuration.withScheme(.xiaohe).scheme == .xiaohe)
        #expect(throws: IOSConfigurationStoreError.sharedContainerUnavailable) {
            try result.store.save(result.configuration.withScheme(.xiaohe))
        }
    }

    @Test(arguments: [nil, "", "relative", "/does-not-exist", "/invalid\0path"] as [String?])
    func invalidLearningPathsMapToNoLearnerBeforeBridgeCreation(_ path: String?) throws {
        defer { try? files.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("dictionary.lx")
        try Data([1]).write(to: dictionary)
        let paths = try IOSResourcePaths(dictionaryPath: dictionary.path, learningDirectoryPath: path)
        #expect(paths.dictionaryPath == dictionary.path)
        #expect(paths.learningDirectoryPath == nil)
        #expect(paths.learningStorageUnavailable)
    }

    @Test func extensionBundleResourcesCreateOnlyExtensionOwnedLearningAndDegradeWithoutSharedStorage() throws {
        defer { try? files.removeItem(at: directory) }
        let bundleURL = directory.appendingPathComponent("Keyboard.bundle")
        let dictionaries = bundleURL.appendingPathComponent("Dictionaries")
        try files.createDirectory(at: dictionaries, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.lingxi.test.resources"],
                                                       format: .xml, options: 0)
        try plist.write(to: bundleURL.appendingPathComponent("Info.plist"))
        let dictionary = dictionaries.appendingPathComponent("base.lx")
        let domain = dictionaries.appendingPathComponent("domain.lx")
        try Data([1]).write(to: dictionary)
        try Data([2]).write(to: domain)
        let bundle = try #require(Bundle(url: bundleURL))
        let shared = directory.appendingPathComponent("shared")
        let persistent = try IOSResourcePaths.forKeyboard(extensionBundle: bundle, sharedDirectoryURL: shared)
        #expect(persistent.dictionaryPath == dictionary.path)
        #expect(persistent.domainPath == domain.path)
        #expect(persistent.learningDirectoryPath == shared.appendingPathComponent("KeyboardLearning").path)
        #expect(try files.contentsOfDirectory(atPath: shared.path) == ["KeyboardLearning"])
        let offline = try IOSResourcePaths.forKeyboard(extensionBundle: bundle, sharedDirectoryURL: nil)
        #expect(offline.dictionaryPath == dictionary.path)
        #expect(offline.domainPath == domain.path)
        #expect(offline.learningDirectoryPath == nil)
        #expect(offline.learningStorageUnavailable)
        let blocked = directory.appendingPathComponent("not-a-directory")
        try Data([1]).write(to: blocked)
        let nonpersistent = try IOSResourcePaths.forKeyboard(extensionBundle: bundle, sharedDirectoryURL: blocked)
        #expect(nonpersistent.domainPath == domain.path)
        #expect(nonpersistent.learningDirectoryPath == nil)
        #expect(nonpersistent.learningStorageUnavailable)
        try files.removeItem(at: domain)
        #expect(throws: IOSResourceError.domainDictionaryUnavailable) {
            try IOSResourcePaths.forKeyboard(extensionBundle: bundle, sharedDirectoryURL: nil)
        }
        try files.removeItem(at: dictionary)
        #expect(throws: IOSResourceError.dictionaryUnavailable) {
            try IOSResourcePaths.forKeyboard(extensionBundle: bundle, sharedDirectoryURL: nil)
        }
    }

    @Test func writeFailureIsReportedWithoutCreatingLearnerState() throws {
        defer { try? files.removeItem(at: directory) }
        let blocked = directory.appendingPathComponent("blocked")
        try Data([1]).write(to: blocked)
        #expect(throws: IOSConfigurationStoreError.self) {
            try AppGroupStore(sharedDirectoryURL: blocked).save(IOSConfiguration(scheme: .xiaohe))
        }
        #expect(try files.contentsOfDirectory(atPath: directory.path) == ["blocked"])
    }

    @Test func missingOrDirectoryDictionaryIsFatalButLearningFileIsNot() throws {
        defer { try? files.removeItem(at: directory) }
        #expect(throws: IOSResourceError.dictionaryUnavailable) {
            try IOSResourcePaths(dictionaryPath: directory.appendingPathComponent("missing.lx").path)
        }
        #expect(throws: IOSResourceError.dictionaryUnavailable) { try IOSResourcePaths(dictionaryPath: directory.path) }
        let dictionary = directory.appendingPathComponent("dictionary.lx")
        try Data([1]).write(to: dictionary)
        let paths = try IOSResourcePaths(dictionaryPath: dictionary.path, learningDirectoryPath: dictionary.path)
        #expect(paths.learningDirectoryPath == nil)
        #expect(paths.learningStorageUnavailable)
        let valid = try IOSResourcePaths(dictionaryPath: dictionary.path, learningDirectoryPath: directory.path)
        #expect(valid.learningDirectoryPath == directory.path)
        #expect(!valid.learningStorageUnavailable)
    }
}
