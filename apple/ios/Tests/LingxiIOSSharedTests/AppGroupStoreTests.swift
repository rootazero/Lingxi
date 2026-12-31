import Foundation
import Testing
import Synchronization
@testable import LingxiIOSShared

private final class ConfigurationBodyReads: Sendable {
    private let reads = Mutex(0)
    var count: Int { reads.withLock { $0 } }
    func read(_ file: FileHandle) throws -> Data {
        reads.withLock { $0 += 1 }
        return try file.readToEnd() ?? Data()
    }
}

struct AppGroupStoreTests {
    private let files = FileManager.default
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws { try files.createDirectory(at: directory, withIntermediateDirectories: true) }

    @Test func cloudRevisionRejectsReplacementBetweenChecks() throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let signal = try #require(store.loadForActivation().liveSignal)
        let revision = try signal.currentCloudRevision {
            _ = try store.mutate { try $0.withCloudSettings(endpoint: "https://example.org/team", model: "new", apiKey: nil) }
        }
        #expect(!store.cloudChangePending)
        #expect(signal.currentRevision() == nil)
        #expect(revision == nil)
    }

    @Test func modelChangePreservesEarlierCloudMarker() throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        try Data().write(to: directory.appendingPathComponent(".lingxi-cloud-changing"))
        _ = try store.mutate { try $0.withCloudSettings(endpoint: "https://example.org/team", model: "new", apiKey: nil) }
        #expect(store.cloudChangePending)
        #expect(store.loadForActivation().liveSignal?.currentCloudRevision() == nil)
    }

    @Test(arguments: ["directory", "exhausted"])
    func cloudRecoveryRequiresRepair(_ reason: String) throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let marker = directory.appendingPathComponent(".lingxi-cloud-changing")
        if reason == "directory" {
            try store.save(IOSConfiguration())
            try files.createDirectory(at: marker, withIntermediateDirectories: false)
        } else {
            try JSONEncoder().encode(IOSConfiguration().withBehaviorRevision(.max))
                .write(to: directory.appendingPathComponent("config.json"))
            try Data().write(to: marker)
        }
        let config = try store.load()
        #expect(throws: reason == "directory" ? IOSConfigurationStoreError.writeFailed : .revisionExhausted) {
            _ = try store.resumeCloud(confirmed: config)
        }
        #expect(store.cloudChangePending)
    }

    @Test func failedCloudMutationLeavesMarkerAndUnchangedConfig() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = try JSONEncoder().encode(IOSConfiguration().withBehaviorRevision(.max))
        try original.write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let signal = try #require(store.loadForActivation().liveSignal)
        #expect(throws: IOSConfigurationStoreError.revisionExhausted) {
            _ = try store.mutate { try $0.withCloudSettings(endpoint: "https://example.org/team", model: "test", apiKey: "fixture") }
        }
        #expect(try Data(contentsOf: url) == original)
        #expect(signal.currentRevision() == UInt64.max)
        #expect(signal.currentCloudRevision() == nil)
        #expect(files.fileExists(atPath: directory.appendingPathComponent(".lingxi-cloud-changing").path))
    }

    @Test func markerWriteFailureRefusesCloudChangeAndSchemeRemainsUsable() throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let marker = directory.appendingPathComponent(".lingxi-cloud-changing")
        try files.createDirectory(at: marker, withIntermediateDirectories: false)
        #expect(throws: IOSConfigurationStoreError.writeFailed) {
            _ = try store.mutate { try $0.withCloudSettings(endpoint: "https://example.org/team", model: "test", apiKey: "fixture") }
        }
        #expect(try store.load().cloudApiKey == nil)
        _ = try store.mutate { $0.withScheme(.xiaohe) }
        #expect(try store.load().scheme == .xiaohe)
        #expect(files.fileExists(atPath: marker.path))
    }

    @Test(arguments: ["replace", "corrupt", "missing", "inplace", "unreadable", "directory"])
    func liveSignalRejectsChangedFilesWithoutReadingTheirBodies(_ change: String) throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data(#"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"qwerty26","behavior_revision":17,"future":"a"}"#.utf8)
        try original.write(to: url)
        let reads = ConfigurationBodyReads()
        let store = AppGroupStore(sharedDirectoryURL: directory, readConfigurationData: { try reads.read($0) })
        let activation = store.loadForActivation()
        let signal = try #require(activation.liveSignal)
        #expect(signal.currentRevision() == 17)
        #expect(reads.count == 1)
        switch change {
        case "replace": try original.write(to: url, options: .atomic) // Same content/revision, different inode.
        case "corrupt": try Data("bad json".utf8).write(to: url)
        case "missing": try files.removeItem(at: url)
        case "directory":
            try files.removeItem(at: url)
            try files.createDirectory(at: url, withIntermediateDirectories: false)
        case "unreadable": try files.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        default:
            let date = try #require(files.attributesOfItem(atPath: url.path)[.modificationDate])
            let replacement = Data(String(decoding: original, as: UTF8.self).replacingOccurrences(of: "\"a\"", with: "\"b\"").utf8)
            #expect(replacement.count == original.count)
            let handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: replacement); try handle.close()
            try files.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        #expect(signal.currentRevision() == nil)
        #expect(reads.count == 1)
    }

    @Test(arguments: ["replaceDuringRead", "editDuringRead", "failedRead", "corrupt", "missing", "unreadable", "memory"])
    func activationNeverTagsAnOldOrInvalidSnapshotAsCurrent(_ failure: String) throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let data = Data(#"{"schemaVersion":3,"inputMethod":"quanpin","keyboardLayout":"qwerty26","behavior_revision":17}"#.utf8)
        if failure != "missing" { try (failure == "corrupt" ? Data("bad json".utf8) : data).write(to: url) }
        if failure == "unreadable" {
            try files.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
            let mode = try #require(files.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
            #expect(mode & 0o777 == 0)
        }
        let store = AppGroupStore(sharedDirectoryURL: failure == "memory" ? nil : directory,
            readConfigurationData: { file in
                if failure == "failedRead" { throw CocoaError(.fileReadNoPermission) }
                let old = try file.readToEnd() ?? Data()
                if failure == "replaceDuringRead" { try old.write(to: url, options: .atomic) }
                if failure == "editDuringRead" {
                    let writer = try FileHandle(forWritingTo: url)
                    try writer.write(contentsOf: old); try writer.close()
                }
                return old
            })
        let result = store.loadForActivation()
        #expect(result.liveSignal == nil)
        #expect(result.configuration == IOSConfiguration())
        if ["replaceDuringRead", "editDuringRead", "failedRead", "unreadable"].contains(failure) {
            #expect(result.issue == .readFailed)
        }
        if failure == "corrupt" { #expect(result.issue == .invalidJSON) }
    }

    @Test func liveSignalBelongsToTheEffectiveFallbackStore() throws {
        defer { try? files.removeItem(at: directory) }
        let shared = directory.appendingPathComponent("shared")
        let local = directory.appendingPathComponent("local")
        try files.createDirectory(at: shared.appendingPathComponent("config.json"), withIntermediateDirectories: true)
        let localStore = AppGroupStore(sharedDirectoryURL: nil, localDirectoryURL: local)
        try localStore.save(IOSConfiguration(scheme: .xiaohe))
        let result = AppGroupStore(sharedDirectoryURL: shared, localDirectoryURL: local).loadForActivation()
        #expect(result.store.storage == .local)
        #expect(result.configuration.scheme == .xiaohe)
        let signal = try #require(result.liveSignal)
        #expect(signal.currentRevision() == result.configuration.behaviorRevision)
        try files.removeItem(at: shared)
        #expect(signal.currentRevision() == result.configuration.behaviorRevision)
        _ = try localStore.mutate { $0.withPrivacyMode(true) }
        #expect(signal.currentRevision() == nil)
    }

    @Test func liveSignalHostMicrobenchmark() throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        let activation = store.loadForActivation()
        let signal = try #require(activation.liveSignal)
        let url = directory.appendingPathComponent("config.json")
        let clock = ContinuousClock()
        func nanoseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1_000_000_000 + Double(duration.components.attoseconds) / 1_000_000_000
        }
        var old: [Double] = [], metadata: [Double] = []
        for i in 0..<3_100 {
            let start = clock.now
            let revision = try JSONDecoder().decode(IOSConfiguration.self, from: Data(contentsOf: url)).behaviorRevision
            let middle = clock.now
            let current = signal.currentRevision()
            let end = clock.now
            #expect(revision == activation.configuration.behaviorRevision && current == revision)
            if i >= 100 { old.append(nanoseconds(start.duration(to: middle))); metadata.append(nanoseconds(middle.duration(to: end))) }
        }
        func percentiles(_ samples: [Double]) -> [String: Double] {
            let sorted = samples.sorted()
            return ["p50_ns": sorted[1_499], "p95_ns": sorted[2_849], "p99_ns": sorted[2_969]]
        }
        #if targetEnvironment(simulator)
        let environment = "iOS simulator on host; not physical-device keyboard latency"
        #else
        let environment = "macOS SwiftPM host; not device/simulator keyboard latency"
        #endif
        let report: [String: Any] = ["environment": environment, "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "samples": old.count, "warmup": 100, "bytes": try Data(contentsOf: url).count,
            "old_full_reader": percentiles(old), "metadata_reader": percentiles(metadata)]
        print("F10_HOST_BENCHMARK " + String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
    }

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
        #expect(object["schemaVersion"] as? Int == 3)
        #expect(object["inputMethod"] as? String == "shuangpin")
        #expect(object["keyboardLayout"] as? String == "qwerty26")
        #expect(object["shuangpinScheme"] as? String == "xiaohe")
        #expect(object["inputScheme"] == nil)
        #expect(object["scheme"] == nil)
        #expect(object["cloudApiKey"] as? String == "reserved")
        let future = try #require(object["future"] as? [String: Any])
        #expect(future["enabled"] as? Bool == true)
        #expect((future["items"] as? [Any])?.count == 3)
        #expect(try Data(contentsOf: oldLink) == old) // In-place writes would change this hard link.
        let attributes = try files.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try files.contentsOfDirectory(atPath: directory.path).sorted() == [".lingxi-config.lock", "config.json", "old-config-link"])
    }

    @Test func legacyNineKeyMigratesToCanonicalSchemaV3OnMutation() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let old = Data(#"{"schemaVersion":2,"inputScheme":"ninekey","behavior_revision":4,"future":{"enabled":true}}"#.utf8)
        try old.write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let updated = try store.mutate { $0.withPageSize(6) }
        #expect(updated.inputMethod == .quanpin)
        #expect(updated.keyboardLayout == .nineKey)
        #expect(updated.inputScheme == .nineKey)

        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["schemaVersion"] as? Int == 3)
        #expect(object["inputMethod"] as? String == "quanpin")
        #expect(object["keyboardLayout"] as? String == "nineKey")
        #expect(object["inputScheme"] == nil)
        #expect(object["scheme"] == nil)
        #expect(object["page_size"] as? Int == 6)
        #expect(object["behavior_revision"] as? Int == 5)
        #expect((object["future"] as? [String: Any])?["enabled"] as? Bool == true)
    }

    @Test func pinyinSaveRetainsPortableSchemeUnknownValuesAndClearsAPIKey() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = #"{"version":1,"inputScheme":"ziranma","cloudApiKey":"reserved","page_size":6,"manualL2Hotkey":{"keyCode":44,"modifiers":262144},"future":{"items":[1,null,"value"]},"futureNull":null}"#
        try Data(original.utf8).write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        let loaded = try store.load()
        #expect(loaded.scheme == .ziranma)
        #expect(loaded.showPinyinInCandidates == false)
        let changed = try loaded.withInputPreferences(showPinyin: true).withCloudSettings(
            endpoint: loaded.cloudEndpoint, model: loaded.cloudModel, apiKey: nil)
        try store.save(changed)
        #expect(try store.load().showPinyinInCandidates)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object["inputMethod"] as? String == "shuangpin")
        #expect(object["keyboardLayout"] as? String == "qwerty26")
        #expect(object["shuangpinScheme"] as? String == "ziranma")
        #expect(object["inputScheme"] == nil)
        #expect(object["page_size"] as? Int == 6)
        #expect(object["cloudApiKey"] == nil)
        #expect(object["futureNull"] is NSNull)
        #expect(object["manualL2Hotkey"] as? [String: Int] == ["keyCode": 44, "modifiers": 262144])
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
        #expect(try files.contentsOfDirectory(atPath: directory.appendingPathComponent("new").path).sorted() == [".lingxi-config.lock", "config.json"])
    }

    @Test(arguments: ["not json", "{\"schemaVersion\":3,\"inputMethod\":\"quanpin\"}"])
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
        let english = dictionaries.appendingPathComponent("english-words.tsv")
        let emoji = dictionaries.appendingPathComponent("emoji-annotations.tsv")
        let levels = dictionaries.appendingPathComponent("levels-en.tsv")
        try Data("malformed; parser ownership stays native".utf8).write(to: english)
        try files.createDirectory(at: emoji, withIntermediateDirectories: false)
        try Data("A1\tapp\n".utf8).write(to: levels)
        let bundle = try #require(Bundle(url: bundleURL))
        let shared = directory.appendingPathComponent("shared")
        let persistent = try IOSResourcePaths.forKeyboard(extensionBundle: bundle, sharedDirectoryURL: shared)
        #expect(persistent.dictionaryPath == dictionary.path)
        #expect(persistent.domainPath == domain.path)
        #expect(persistent.diagnostics.englishPath == english.path)
        #expect(persistent.diagnostics.emojiPath == nil)
        #expect(persistent.diagnostics.levelsPath == levels.path)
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

    @Test func exportReturnsTheStoredConfigBytesWithoutOpeningAFileURL() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data("{\"schemaVersion\":2,\"inputScheme\":\"xiaohe\",\"future\":true}".utf8)
        try original.write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)
        #expect(try store.exportedConfigurationData() == original)
    }

    @Test func resourceDiagnosticsReportActualBundleAndStorageOwnership() throws {
        defer { try? files.removeItem(at: directory) }
        let dictionary = directory.appendingPathComponent("base.lx")
        let domain = directory.appendingPathComponent("domain.lx")
        try Data([1]).write(to: dictionary)
        try Data([2]).write(to: domain)
        let paths = try IOSResourcePaths(
            dictionaryPath: dictionary.path, domainPath: domain.path, learningDirectoryPath: directory.path
        )
        #expect(paths.diagnostics.dictionaryPath == dictionary.path)
        #expect(paths.diagnostics.domainPath == domain.path)
        #expect(paths.diagnostics.learningDirectoryPath == directory.path)
        #expect(paths.diagnostics.learningStorageAvailable)
        #expect(paths.diagnostics.dictionarySource == .bundled)
    }

    @Test func mutationReadsLatestConfigPreservesUnrelatedFieldsAndDeletesNilConsents() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        var object = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(IOSConfiguration(scheme: .quanpin)), options: []
        ) as? [String: Any])
        object["behavior_revision"] = 7
        object["privacy_mode"] = false
        object["futureSetting"] = ["keep": true]
        object["l2Consent"] = [
            "origin": "https://api.deepseek.com",
            "policyRevision": 1,
            "fieldScope": IOSL2Consent.requiredFieldScope,
            "granted": true
        ]
        object["voiceCloudConsent"] = [
            "origin": "https://api.deepseek.com",
            "policyRevision": 1,
            "fieldScope": IOSVoiceCloudConsent.requiredFieldScope,
            "granted": true
        ]
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)

        let staleOwner = AppGroupStore(sharedDirectoryURL: directory)
        let externalOwner = AppGroupStore(sharedDirectoryURL: directory)
        _ = try externalOwner.mutate { current in
            current.withPrivacyMode(true).withL2Consent(nil).withVoiceCloudConsent(nil)
        }
        let saved = try staleOwner.mutate { $0.withScheme(.xiaohe) }
        let final = try staleOwner.load()
        let finalObject = try #require(JSONSerialization.jsonObject(
            with: Data(contentsOf: url), options: []
        ) as? [String: Any])

        #expect(saved.scheme == .xiaohe)
        #expect(final.scheme == .xiaohe)
        #expect(final.privacyMode)
        #expect(final.l2Consent == nil)
        #expect(final.voiceCloudConsent == nil)
        #expect(final.behaviorRevision > 7)
        #expect((finalObject["futureSetting"] as? [String: Bool])?["keep"] == true)
        #expect(finalObject["l2Consent"] == nil)
        #expect(finalObject["voiceCloudConsent"] == nil)
    }

    @Test func mutationRejectsExhaustedRevisionWithoutChangingDisk() throws {
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        var object = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(IOSConfiguration()), options: []
        ) as? [String: Any])
        object["behavior_revision"] = UInt64.max
        let original = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try original.write(to: url)
        let store = AppGroupStore(sharedDirectoryURL: directory)

        #expect(throws: IOSConfigurationStoreError.revisionExhausted) {
            try store.mutate { $0.withScheme(.xiaohe) }
        }
        #expect(try Data(contentsOf: url) == original)
    }

    #if os(macOS)
    @Test func mutationCoordinatesWithAnIndependentProcessThroughTheFixedLock() throws {
        defer { try? files.removeItem(at: directory) }
        let store = AppGroupStore(sharedDirectoryURL: directory)
        try store.save(IOSConfiguration())
        var childStatus: Int32?
        _ = try store.mutate { current in
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            child.arguments = ["-I", "-c", """
            import fcntl, os, sys
            fd = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600)
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                sys.exit(23)
            sys.exit(0)
            """, directory.appendingPathComponent(".lingxi-config.lock").path]
            try child.run()
            child.waitUntilExit()
            childStatus = child.terminationStatus
            return current
        }
        #expect(childStatus == 23)
    }
    #endif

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
