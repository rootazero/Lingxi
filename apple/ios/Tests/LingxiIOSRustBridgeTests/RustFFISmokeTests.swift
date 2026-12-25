import CryptoKit
import Foundation
import LingxiDictionaryStorage
import LingxiIOSShared
import Testing
@testable import LingxiIOSRustBridge

@Test("Host configuration validates once and degrades absent learning without blocking L1")
func hostConfigurationBoundary() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let dictionary = root.appendingPathComponent("sample.lx")
    let domain = root.appendingPathComponent("domain.lx")
    try Data([0]).write(to: dictionary)
    try Data([1]).write(to: domain)
    let available = try IOSRustHostConfiguration(
        dictionaryPath: dictionary.path, domainPath: domain.path,
        learningDirectoryPath: root.path, scheme: .xiaohe, pageSize: 9
    )
    #expect(available.domainPath == domain.path)
    #expect(available.learningDirectoryPath == root.path)
    #expect(!available.learningDirectoryUnavailable)
    #expect(available.scheme == .xiaohe)
    #expect(available.englishCandidatesEnabled && available.emojiCandidatesEnabled)
    for path in [root.appendingPathComponent("missing").path, dictionary.path] {
        let fallback = try IOSRustHostConfiguration(dictionaryPath: dictionary.path, learningDirectoryPath: path)
        #expect(fallback.learningDirectoryPath == nil)
        #expect(fallback.learningDirectoryUnavailable)
    }
    #expect(try IOSRustHostConfiguration(dictionaryPath: dictionary.path).learningDirectoryPath == nil)
    for path in ["relative.lx", "/missing/ios-fixture.lx", dictionary.path + "\0", root.path] {
        #expect(throws: IOSHostError.self) { try IOSRustHostConfiguration(dictionaryPath: path) }
    }
    #expect(throws: IOSHostError.self) {
        try IOSRustHostConfiguration(dictionaryPath: dictionary.path, domainPath: root.appendingPathComponent("missing.lx").path)
    }
    #expect(try IOSRustHostConfiguration(dictionaryPath: dictionary.path, pageSize: 0).pageSize == 5)
    #expect(try IOSRustHostConfiguration(dictionaryPath: dictionary.path, pageSize: 65).pageSize == 8)
    #expect(throws: IOSHostError.self) {
        try IOSRustHostConfiguration(dictionaryPath: dictionary.path, learningDirectoryPath: "relative")
    }
}

@Test("Every frozen scheme code reaches the typed host boundary", arguments: IOSInputScheme.allCases)
func hostConfigurationPreservesScheme(_ scheme: IOSInputScheme) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let dictionary = root.appendingPathComponent("sample.lx")
    try Data([0]).write(to: dictionary)
    let configuration = try IOSRustHostConfiguration(dictionaryPath: dictionary.path, scheme: scheme)
    #expect(configuration.scheme == scheme && configuration.scheme.rawValue == scheme.rawValue)
}

@Test("Host configuration carries every L1 setting and normalizes the iOS page range")
func hostConfigurationCarriesL1Settings() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let dictionary = root.appendingPathComponent("sample.lx")
    try Data([0]).write(to: dictionary)

    let configuration = try IOSRustHostConfiguration(
        dictionaryPath: dictionary.path, scheme: .ziguang, pageSize: 0,
        jianpinEnabled: false, fuzzyMask: IOSFuzzyRule.zZH.maskBit,
        learningEnabled: false, englishCandidatesEnabled: true, emojiCandidatesEnabled: true,
        chinesePunctuationMode: .halfwidth, englishPunctuationMode: .fullwidth,
        smartPunctuationEnabled: false
    )
    #expect(configuration.scheme == .ziguang)
    #expect(configuration.pageSize == 5)
    #expect(!configuration.jianpinEnabled)
    #expect(configuration.fuzzyMask == IOSFuzzyRule.zZH.maskBit)
    #expect(!configuration.learningEnabled)
    #expect(configuration.englishCandidatesEnabled)
    #expect(configuration.emojiCandidatesEnabled)
    #expect(configuration.englishPath == nil && configuration.emojiPath == nil)
    #expect(configuration.chinesePunctuationMode == .halfwidth)
    #expect(configuration.englishPunctuationMode == .fullwidth)
    #expect(!configuration.smartPunctuationEnabled)
    #expect(throws: IOSHostError.self) {
        try IOSRustHostConfiguration(dictionaryPath: dictionary.path, fuzzyMask: 1 << 11)
    }
}

@Test("Privacy and paused learning each disable the configuration's native learning permission",
      arguments: [(false, false, true), (false, true, false), (true, false, false), (true, true, false)])
func hostConfigurationLearningGates(privacyMode: Bool, learningPaused: Bool, expectedEnabled: Bool) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let dictionary = root.appendingPathComponent("sample.lx")
    try Data([0]).write(to: dictionary)
    let configuration = IOSConfiguration().withPrivacyMode(privacyMode).withLearningPaused(learningPaused)

    let host = try IOSRustHostConfiguration(dictionaryPath: dictionary.path, configuration: configuration)

    #expect(host.learningEnabled == expectedEnabled)
}

@Test("Stale and failed statuses cannot authorize consuming a previous ABI frame")
func failedStatus() {
    #expect(throws: IOSHostError.ffi(IOSFrameError(
        stage: 5, code: 4, recoverable: true, userVisible: true, detail: ""
    ))) {
        try FFIStatus.requireSuccess(4, stage: 5)
    }
}

#if os(iOS) || LINGXI_IOS_NATIVE_FFI_TESTS
private final class FixtureBundleToken {}

@Suite(.serialized)
struct RustFFISmokeTests {
    private func dictionaryURL() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["LINGXI_IOS_TEST_DICTIONARY"] {
            return URL(fileURLWithPath: path)
        }
        return try #require(Bundle(for: FixtureBundleToken.self).url(
            forResource: "sample", withExtension: "lx", subdirectory: "ffi-fixtures"
        ), "Run Scripts/prepare-ios-ffi-tests.sh before the live FFI suite")
    }

    @Test
    func legacyValidationAcceptsNativeFixtures() throws {
        let sample = try dictionaryURL()
        let fixtures = sample.deletingLastPathComponent()
        for (file, kind, entryCount) in [(sample, "base", UInt64(54)),
            (fixtures.appendingPathComponent("zun.lx"), "extension", 1),
            (fixtures.appendingPathComponent("zang.lx"), "extension", 1)] {
            let validation = try IOSDictionaryReleaseValidation.validateLegacyDictionary(file, kind: kind)
            #expect(validation.formatVersion == 1)
            #expect(validation.entryCount == entryCount)
        }
        let distributionFixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/validation/mismatched-lm.lx").standardizedFileURL
        let extensionValidation = try IOSDictionaryReleaseValidation.validateLegacyDictionary(distributionFixtures, kind: "extension")
        #expect(extensionValidation.entryCount == 54)
        #expect(throws: (any Error).self) {
            try IOSDictionaryReleaseValidation.validateLegacyDictionary(distributionFixtures, kind: "base")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let imported = try DictionaryInstallation(root: root).importLegacyWithDiagnostics(
            sources: [(distributionFixtures, "extension")], validate: IOSDictionaryReleaseValidation.validateLegacyDictionary)
        #expect(imported.records.first?.kind == "extension")
        #expect(throws: (any Error).self) {
            try DictionaryInstallation(root: root).importLegacy(sources: [(distributionFixtures, "base")],
                validate: IOSDictionaryReleaseValidation.validateLegacyDictionary)
        }
    }

    private func withLXReleases(_ body: (DictionaryInstallation, InstalledDictionaryRelease, InstalledDictionaryRelease) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures").standardizedFileURL
        let source = fixtures.appendingPathComponent("synthetic-v1/release")
        let mismatched = try Data(contentsOf: fixtures.appendingPathComponent("validation/mismatched-lm.lx"))
        func prepare(_ id: String, base: Data) throws -> InstalledDictionaryRelease {
            let stage = installation.root.appendingPathComponent("staging/\(id)")
            try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: source, to: stage)
            var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
            release.releaseID = id
            release.resources.removeAll { !["base", "extension", "license"].contains($0.kind) }
            let kept = Set(release.resources.map(\.id))
            release.defaultResourceIDs = release.defaultResourceIDs.filter(kept.contains)
            for i in release.resources.indices {
                release.resources[i].version = id
                release.resources[i].dependencies = release.resources[i].dependencies.filter(kept.contains)
                guard release.resources[i].kind != "license" else { continue }
                let bytes = release.resources[i].kind == "base" ? base : mismatched
                try bytes.write(to: stage.appendingPathComponent(release.resources[i].filename))
                release.resources[i].byteLength = Int64(bytes.count)
                release.resources[i].sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            }
            return try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        }
        let good = try prepare("2026.11.13.1", base: Data(contentsOf: dictionaryURL()))
        let bad = try prepare("2026.11.14.1", base: mismatched)
        try body(installation, good, bad)
    }

    private func adopt(_ release: InstalledDictionaryRelease, in installation: DictionaryInstallation) throws {
        try installation.finalize(release, validateResource: IOSDictionaryReleaseValidation.validate,
                                  validateRelease: IOSDictionaryReleaseValidation.validate)
        try installation.activate(release)
    }

    @Test func mismatchedLanguageModelCannotReplaceActiveBase() throws {
        // The same LX is usable as an extension: only the base consumes the embedded LM.
        try withLXReleases { installation, good, bad in
            try adopt(good, in: installation)
            #expect(throws: (any Error).self) { try adopt(bad, in: installation) }
            #expect(try installation.active()?.release.releaseID == good.release.releaseID)
            #expect(try installation.receipts(forReleaseID: bad.release.releaseID).isEmpty)
        }
    }

    @Test @MainActor func negativeExtensionTimestampDoesNotPreventColdKeyboardStartup() throws {
        try withLXReleases { installation, good, _ in
            try adopt(good, in: installation)
            let domain = try #require(good.url(kind: "extension"))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: -10)], ofItemAtPath: domain.path)
            let paths = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: installation.root.deletingLastPathComponent())
            #expect(paths.distribution?.extensions.isEmpty == true)
            let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(resources: paths, configuration: IOSConfiguration()))
            defer { engine.destroy() }
            #expect(try engine.dictionaryInfo().path == good.url(kind: "base")?.path)
            let diagnostics = try installation.backfillReceipts { _, _ in }
            #expect(diagnostics.count == 1 && diagnostics[0].contains("official-domain"))
        }
    }

    @Test @MainActor func coldKeyboardEnforcesManifestCapabilitiesAndReleaseSize() throws {
        try withLXReleases { installation, good, candidate in
            try adopt(good, in: installation)
            let manifest = good.directory.appendingPathComponent("manifest.json")
            var bytes = try Data(contentsOf: manifest)
            let active = installation.root.appendingPathComponent("active.json")
            let pointer = try Data(contentsOf: active)
            func paths() throws -> IOSResourcePaths {
                try IOSResourcePaths.forKeyboard(sharedDirectoryURL: installation.root.deletingLastPathComponent())
            }
            bytes.append(Data(repeating: 32, count: 256 * 1024 - bytes.count))
            try bytes.write(to: manifest)
            let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(resources: paths(), configuration: IOSConfiguration()))
            defer { engine.destroy() }
            #expect(try engine.dictionaryInfo().path == good.url(for: "official-base")?.path)
            bytes.append(32)
            let candidateManifest = candidate.directory.appendingPathComponent("manifest.json")
            var candidateBytes = try Data(contentsOf: candidateManifest)
            candidateBytes.append(Data(repeating: 32, count: 256 * 1024 + 1 - candidateBytes.count))
            try candidateBytes.write(to: candidateManifest)
            #expect(throws: (any Error).self) { try installation.activate(candidate) }
            try bytes.write(to: manifest)
            #expect((try? paths().distribution?.activeReleaseID) == nil)

            var incompatible = good.release
            incompatible.capabilities["lx"] = 99
            let incompatibleBytes = try JSONEncoder().encode(incompatible)
            try incompatibleBytes.write(to: manifest)
            #expect((try? paths().distribution?.activeReleaseID) == nil)
            try FileManager.default.removeItem(at: installation.root.appendingPathComponent("receipts.json"))
            #expect((try? paths().distribution?.activeReleaseID) == nil)
            #expect(try Data(contentsOf: active) == pointer)
            #expect(try Data(contentsOf: manifest) == incompatibleBytes)
        }
    }

    @Test @MainActor func foregroundRenewsTouchedBaseButNotAlteredBytes() throws {
        try withLXReleases { installation, good, _ in
            try adopt(good, in: installation)
            let root = installation.root
            let receipts = root.appendingPathComponent("receipts.json")
            let baseKey = "\(good.release.releaseID)/official-base"
            var index = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: receipts)) as? [String: [String: Any]])
            index[baseKey]?["future_field"] = "preserved"
            try JSONSerialization.data(withJSONObject: index).write(to: receipts)
            let original = try Data(contentsOf: receipts)
            let base = try #require(good.url(for: "official-base"))
            func paths() throws -> IOSResourcePaths { try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root.deletingLastPathComponent()) }
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: base.path)
            #expect((try? paths().distribution?.activeReleaseID) == nil)
            #expect(try Data(contentsOf: receipts) == original)
            try IOSDictionaryReleaseValidation.backfillReceipts(in: root)
            let renewed = try Data(contentsOf: receipts)
            #expect(renewed != original)
            let renewedIndex = try #require(JSONSerialization.jsonObject(with: renewed) as? [String: [String: Any]])
            #expect(renewedIndex[baseKey]?["future_field"] as? String == "preserved")
            let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(resources: paths(), configuration: IOSConfiguration()))
            defer { engine.destroy() }
            #expect(try engine.dictionaryInfo().path == base.path)
            var altered = try Data(contentsOf: base)
            altered[0] ^= 1
            try altered.write(to: base, options: .atomic)
            #expect(throws: (any Error).self) { try IOSDictionaryReleaseValidation.backfillReceipts(in: root) }
            #expect((try? paths().distribution?.activeReleaseID) == nil)
            #expect(try Data(contentsOf: receipts) == renewed)
        }
    }

    @Test func foregroundRejectsHashMatchingBaseWithInvalidNativeFormat() throws {
        try withLXReleases { installation, _, release in
            // Simulate receipts issued by an older validator that did not open the embedded LM.
            try installation.finalize(release) { _, _ in }
            try installation.activate(release)
            let receipts = installation.root.appendingPathComponent("receipts.json")
            let original = try Data(contentsOf: receipts)
            let base = try #require(release.url(for: "official-base"))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 20)], ofItemAtPath: base.path)
            #expect(throws: (any Error).self) { try IOSDictionaryReleaseValidation.backfillReceipts(in: installation.root) }
            #expect(try Data(contentsOf: receipts) == original)
            #expect(try installation.hostResources() == nil)
        }
    }

    private func learningRows(_ directory: URL, _ name: String) throws -> String {
        let manifest = directory.appendingPathComponent("learning-current")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return "" }
        let lines = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n")
        let generation = try #require(lines.first { $0.hasPrefix("generation=") }
            .flatMap { UInt64($0.dropFirst("generation=".count)) })
        return try String(contentsOf: directory.appendingPathComponent("learning-generation-\(generation)/\(name)"), encoding: .utf8)
    }

    @Test
    @MainActor
    func selectedImportsMarshalByKindAndProvenance() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let sample = try dictionaryURL()
        let fixtureDirectory = sample.deletingLastPathComponent()
        let basePath = "base/imported/sample.lx"
        let userPath = "extensions/imported/zang.lx"
        for (source, path) in [(sample, basePath), (fixtureDirectory.appendingPathComponent("zang.lx"), userPath)] {
            let destination = installation.root.appendingPathComponent(path)
            try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: source, to: destination)
        }
        // Install the synthetic fixture records; the engine below opens all three LX files.
        try installation.backfillUserImport(id: "user-base", kind: "base", relativePath: basePath) { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: 1)
        }
        try installation.backfillUserImport(id: "user-extension", kind: "extension", relativePath: userPath) { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: 1)
        }
        let migratedRecords = try installation.importLegacy(
            sources: [(fixtureDirectory.appendingPathComponent("zun.lx"), "extension")]
        ) { _, _ in DictionaryImportValidation(formatVersion: 1, entryCount: 1) }
        let migrated = try #require(migratedRecords.first { $0.provenance == .migratedLegacy })
        try installation.setSelection(DictionarySelectionState(selectedBaseID: "user-base",
            enabledExtensionIDs: [migrated.id, "user-extension"]))
        let paths = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        let distribution = try #require(paths.distribution)
        #expect(distribution.imported.map(\.id) == ["user-base", migrated.id, "user-extension"])
        withDictionaryDistribution(distribution) { raw in
            #expect(raw.imported_count == 3)
            #expect(UnsafeBufferPointer(start: raw.imported, count: Int(raw.imported_count)).map(\.kind) == [0, 1, 2])
        }
        let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            resources: paths, configuration: IOSConfiguration().withScheme(.quanpin)))
        defer { engine.destroy() }
        #expect(try engine.dictionaryInfo().path == installation.root.appendingPathComponent(basePath).path)
        for (keys, word) in [("zun", "尊"), ("zang", "赃")] {
            var frame = try engine.process(.reset(nowMs: 1))
            for (index, byte) in keys.utf8.enumerated() {
                frame = try engine.process(.char(byte, nowMs: UInt64(index + 2)))
            }
            #expect(frame.candidates.contains { $0.text == word })
        }
    }

    @Test
    @MainActor
    func preReceiptOfficialHostRequiresLXAndIsolatesMalformedExtension() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let stage = installation.root.appendingPathComponent("staging/test")
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let sample = try dictionaryURL()
        let originalDomain = try #require(release.resources.first { $0.kind == "extension" })
        var sibling = originalDomain
        sibling.id = "healthy-sibling"
        release.resources.append(sibling)
        release.defaultResourceIDs.append(sibling.id)
        for index in release.resources.indices {
            var resource = release.resources[index]
            let source: URL, filename: String
            switch resource.id {
            case "official-base": (source, filename) = (sample, "base.tsv")
            case originalDomain.id: (source, filename) = (sample.deletingLastPathComponent().appendingPathComponent("zun.lx"), "first.bin")
            case sibling.id: (source, filename) = (sample.deletingLastPathComponent().appendingPathComponent("zang.lx"), "second.bin")
            default: continue
            }
            let bytes = try Data(contentsOf: source)
            resource.filename = filename
            resource.url = resource.url.deletingLastPathComponent().appendingPathComponent(filename)
            resource.byteLength = Int64(bytes.count)
            resource.sha256 = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            try bytes.write(to: stage.appendingPathComponent(filename))
            release.resources[index] = resource
        }
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.activate(installed)
        let base = try #require(installed.url(for: "official-base"))
        let broken = try #require(installed.url(for: originalDomain.id))
        try Data([0, 1, 2]).write(to: broken, options: .atomic)
        let paths = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(paths.distribution?.supportsVersionedABI == false)
        let config = try IOSRustHostConfiguration(resources: paths, configuration: IOSConfiguration().withScheme(.quanpin))
        let engine = try RustFFIEngine(configuration: config)
        #expect(try engine.dictionaryInfo().entryCount == 54)
        var frame = try engine.process(.reset(nowMs: 1))
        for (index, byte) in "zang".utf8.enumerated() {
            frame = try engine.process(.char(byte, nowMs: UInt64(index + 2)))
        }
        #expect(frame.candidates.contains { $0.text == "赃" })
        engine.destroy()

        // Same path and bytes: official kind requires LX; a genuine path caller still reads TSV.
        try Data("你\tni\t100\n".utf8).write(to: base, options: .atomic)
        #expect(throws: IOSHostError.self) { try RustFFIEngine(configuration: config) }
        let legacy = try RustFFIEngine(configuration: IOSRustHostConfiguration(dictionaryPath: base.path))
        defer { legacy.destroy() }
        #expect(try legacy.dictionaryInfo().entryCount == 1)
    }

    @Test
    @MainActor
    func legacyBootstrapImportOnlyAndOfficialReactivation() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let flat = installation.root.appendingPathComponent("base.lx")
        let importedPath = "base/imported/old-flat.lx"
        let imported = installation.root.appendingPathComponent(importedPath)
        try files.createDirectory(at: imported.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: dictionaryURL(), to: flat)
        try files.copyItem(at: flat, to: imported)
        func start() throws -> IOSDictionaryInfoSnapshot {
            let resources = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
            let config = try IOSRustHostConfiguration(resources: resources, configuration: IOSConfiguration())
            let engine = try RustFFIEngine(configuration: config)
            defer { engine.destroy() }
            return try engine.dictionaryInfo()
        }
        let old = try start()
        #expect(old.path == flat.path)
        try installation.backfillUserImport(id: "user-base", kind: "base", relativePath: importedPath) { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: old.entryCount)
        }
        try installation.setSelection(DictionarySelectionState(selectedBaseID: "user-base"))
        let migrated = try #require(try installation.importLegacy(sources: [(flat, "base")]) { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: old.entryCount)
        }.first { $0.provenance == .migratedLegacy })
        let migratedURL = installation.root.appendingPathComponent(migrated.path)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: migratedURL.path)
        try files.removeItem(at: flat)
        let versioned = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(versioned.distribution?.supportsVersionedABI == true)
        #expect(versioned.distribution?.base.id == "user-base")
        #expect(try start().path == imported.path)
        let stage = installation.root.appendingPathComponent("staging/test")
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.resources.removeAll { !["base", "extension", "english", "emoji", "auxiliary", "license"].contains($0.kind) }
        func replace(_ resource: DictionaryResource, with data: Data, in directory: URL) throws -> DictionaryResource {
            var resource = resource
            resource.byteLength = Int64(data.count)
            resource.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try data.write(to: directory.appendingPathComponent(resource.filename))
            return resource
        }
        let fixtureDirectory = try dictionaryURL().deletingLastPathComponent()
        var secondExtension = try #require(release.resources.first { $0.kind == "extension" })
        secondExtension.id = "official-second-domain"
        secondExtension.filename = "domain-second.lx"
        release.resources.append(secondExtension)
        release.resources = try release.resources.map { resource in
            switch resource.id {
            case "official-base": return try replace(resource, with: Data(contentsOf: imported), in: stage)
            case "official-domain": return try replace(resource, with: Data(contentsOf: fixtureDirectory.appendingPathComponent("zun.lx")), in: stage)
            case "official-second-domain": return try replace(resource, with: Data(contentsOf: fixtureDirectory.appendingPathComponent("zang.lx")), in: stage)
            case "english": return try replace(resource, with: Data("# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\nhao\tHao\t1\tmeasured\ttest\ttest\n".utf8), in: stage)
            case "emoji": return try replace(resource, with: Data("# lingxi-emoji-resource-v1 word emoji\n好\t👌\n".utf8), in: stage)
            case "builtin-strokes": return try replace(resource, with: Data("好\tab\n".utf8), in: stage)
            default: return resource
            }
        }
        let keptIDs = Set(release.resources.map(\.id))
        release.defaultResourceIDs = release.defaultResourceIDs.filter(keptIDs.contains) + [secondExtension.id]
        for index in release.resources.indices {
            release.resources[index].dependencies = release.resources[index].dependencies.filter(keptIDs.contains)
        }
        let auxiliaryIndex = try #require(release.resources.firstIndex { $0.id == "builtin-strokes" })
        var metadata = try #require(release.resources.first { $0.kind == "license" })
        metadata.dependencies = [metadata.id]
        metadata.id = "strokes-metadata"
        metadata.kind = "metadata"
        metadata.filename = "aux-strokes-manifest.json"
        release.resources[auxiliaryIndex].dependencies.append(metadata.id)
        func auxiliaryMetadata() throws -> Data {
            try JSONEncoder().encode(AuxiliaryTableManifest(
                id: "builtin-strokes", displayName: "Test Strokes", wordRule: .stroke,
                tableSHA256: release.resources[auxiliaryIndex].sha256, sourceKind: .bundled, sourceName: "fixture",
                redistribution: .bundledAudited, licenseEvidence: "test-only",
                recordCounts: .init(read: 1, usable: 1, skipped: 0)
            ))
        }
        let initialMetadata = try auxiliaryMetadata()
        release.resources.append(try replace(metadata, with: initialMetadata, in: stage))
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try IOSDictionaryReleaseValidation.validate(installed)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        #expect(try start().path == installed.url(for: "official-base")?.path)

        let settings = IOSConfiguration().withScheme(.quanpin)
            .withAuxiliaryCode(.init(enabled: true, showAnnotations: true))
        func configuration(_ settings: IOSConfiguration) throws -> IOSRustHostConfiguration {
            try IOSRustHostConfiguration(resources: IOSResourcePaths.forKeyboard(sharedDirectoryURL: root),
                                         configuration: settings)
        }
        let english = try #require(installed.url(for: "english"))
        let decoy = english.deletingLastPathComponent().appendingPathComponent("levels-en.tsv")
        try Data("A1\thao\n".utf8).write(to: decoy)
        // Old-format official installs use the legacy ABI, but must still ignore a sibling levels decoy.
        let receipts = installation.root.appendingPathComponent("receipts.json")
        let heldReceipts = root.appendingPathComponent("held-receipts.json")
        try files.moveItem(at: receipts, to: heldReceipts)
        let oldConfig = try configuration(settings)
        #expect(oldConfig.distribution?.supportsVersionedABI == false)
        #expect(oldConfig.levelsPath == nil)
        let oldEngine = try RustFFIEngine(configuration: oldConfig)
        try oldEngine.setStatisticsDay(20270128)
        #expect(try !oldEngine.statistics().levelsAvailable)
        oldEngine.destroy()
        let legacy = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: oldConfig.dictionaryPath, learningDirectoryPath: oldConfig.learningDirectoryPath,
            englishPath: english.path))
        try legacy.setStatisticsDay(20270128)
        #expect(try legacy.statistics().levelsAvailable)
        legacy.destroy()
        try files.moveItem(at: heldReceipts, to: receipts)

        // Hide two sidecars and one verified extension at creation, then restore on the same handle.
        let hidden = try [secondExtension.id, "english", "emoji"].map { id in
            (try #require(installed.url(for: id)), root.appendingPathComponent("held-\(id)"))
        }
        for (path, held) in hidden { try files.moveItem(at: path, to: held) }
        let config = try configuration(settings)
        #expect(config.englishCandidatesEnabled && config.emojiCandidatesEnabled)
        #expect(config.englishPath == nil && config.emojiPath == nil)
        let engine = try RustFFIEngine(configuration: config)
        defer { engine.destroy() }
        func type(_ keys: String) throws -> IOSFrame {
            var frame = try engine.process(.reset(nowMs: 1))
            for (index, byte) in keys.utf8.enumerated() {
                frame = try engine.process(.char(byte, nowMs: UInt64(index + 2)))
            }
            return frame
        }
        func candidates(_ keys: String) throws -> [String] { try type(keys).candidates.map(\.text) }
        func annotation() throws -> String? {
            try type("hao").candidates.first { $0.text == "好" }?.auxiliaryCode
        }
        #expect(try candidates("zun").contains("尊"))
        #expect(try !candidates("zang").contains("赃"))
        let before = try candidates("hao")
        #expect(!before.contains("Hao") && !before.contains("👌"))
        #expect(try annotation() == "ab")
        for (path, held) in hidden { try files.moveItem(at: held, to: path) }
        try engine.reloadDistribution(configuration(settings))
        // The selected table is unchanged, so it is not loaded again and must have survived the reload.
        #expect(try annotation() == "ab")
        #expect(engine.auxiliaryDiagnostic == nil)
        #expect(try candidates("zun").contains("尊"))
        #expect(try candidates("zang").contains("赃"))
        let selected = try candidates("hao")
        #expect(selected.contains("Hao"))
        #expect(selected.contains("👌"))

        // Every table load advances the generation, so an unchanged one must cost no more than no table.
        func generationAdvance(_ settings: IOSConfiguration) throws -> UInt64 {
            let start = try engine.process(.reset(nowMs: 1)).generation
            try engine.reloadDistribution(configuration(settings))
            return try engine.process(.reset(nowMs: 1)).generation - start
        }
        let withTable = try generationAdvance(settings)
        let off = settings.withAuxiliaryCode(.init())
        try engine.reloadDistribution(configuration(off))
        #expect(try generationAdvance(off) == withTable)
        try engine.reloadDistribution(configuration(settings))
        #expect(try annotation() == "ab")

        let nextStage = installation.root.appendingPathComponent("staging/next")
        try files.createDirectory(at: nextStage, withIntermediateDirectories: true)
        release.releaseID = "2026.11.13.2"
        release.resources[auxiliaryIndex] = try replace(release.resources[auxiliaryIndex], with: Data("好\tcd\n".utf8), in: nextStage)
        let nextMetadata = try auxiliaryMetadata()
        release.resources = try release.resources.map { original in
            var resource = original
            resource.version = release.releaseID
            switch resource.id {
            case "builtin-strokes": return resource
            case metadata.id: return try replace(resource, with: nextMetadata, in: nextStage)
            default: return try replace(resource, with: Data(contentsOf: #require(installed.url(for: resource.id))), in: nextStage)
            }
        }
        let next = try installation.prepare(stage: nextStage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try IOSDictionaryReleaseValidation.validate(next)
        try installation.finalize(next) { _, _ in }
        try installation.activate(next)
        try engine.reloadDistribution(configuration(settings))
        #expect(try annotation() == "cd")
        try files.removeItem(at: #require(next.url(for: "builtin-strokes")))
        try engine.reloadDistribution(configuration(settings))
        let withoutAuxiliary = try type("hao")
        #expect(!withoutAuxiliary.auxiliary.available)
        #expect(withoutAuxiliary.candidates.contains { $0.text == "好" && $0.auxiliaryCode == nil })
        #expect(engine.auxiliaryDiagnostic != nil)

        let customDirectory = root.appendingPathComponent("auxiliary")
        try files.createDirectory(at: customDirectory, withIntermediateDirectories: true)
        try Data("好\tef\n".utf8).write(to: customDirectory.appendingPathComponent("custom.tsv"))
        let custom = settings.withAuxiliaryCode(.init(enabled: true, showAnnotations: true, customFileName: "custom.tsv"))
        try engine.reloadDistribution(configuration(custom))
        #expect(try annotation() == "ef")
        #expect(engine.auxiliaryDiagnostic == nil)
    }

    @Test(arguments: [true, false])
    @MainActor
    func levelsOnlyLocatorIsNotAnEnglishDictionary(_ hasLearning: Bool) throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: directory) }
        let levels = directory.appendingPathComponent("selected-levels.tsv")
        try Data("A1\tapp\nB2\talgorithm\n".utf8).write(to: levels)
        try Data("app\t1\t0\t0\t20270128\nalgorithm\t3\t1\t0\t20270128\n".utf8)
            .write(to: directory.appendingPathComponent("english-vocabulary-v1.tsv"))
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: hasLearning ? directory.path : nil,
            levelsPath: levels.path)
        #expect(configuration.englishPath == nil)
        let engine = try RustFFIEngine(configuration: configuration)
        defer { engine.destroy() }
        let statistics = try engine.statistics()
        #expect(statistics.levelsAvailable == hasLearning)
        #expect(statistics.vocabulary.levels.map(\.level) == (hasLearning ? ["A1", "A2", "B1", "B2", "C1", "C2"] : []))
        #expect(statistics.vocabulary.levels.map(\.total) == (hasLearning ? [1, 0, 0, 1, 0, 0] : []))
        _ = try engine.process(.char(104, nowMs: 1))
        _ = try engine.process(.char(97, nowMs: 2))
        let frame = try engine.process(.char(111, nowMs: 3))
        #expect(frame.candidates.contains { $0.text == "好" })
    }

    @Test("Real Rust create/process/scheme/maintain/persist/destroy preserves owned frames")
    @MainActor
    func lifecycle() throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path
        )
        let engine = try RustFFIEngine(configuration: configuration)
        defer { engine.destroy() }
        _ = try engine.process(.char(104, nowMs: 1))
        _ = try engine.process(.char(97, nowMs: 2))
        let first = try engine.process(.char(111, nowMs: 3))
        #expect(first.markedText == "hao")
        #expect(first.candidates.contains { $0.text == "好" })
        let savedCandidates = first.candidates
        let savedPreedit = first.preedit
        let second = try engine.process(.backspace(nowMs: 4))
        #expect(second.generation > first.generation)
        #expect(first.markedText == "hao")
        #expect(first.preedit == savedPreedit && first.candidates == savedCandidates)
        #expect(first.candidates[0].identity.generation == first.generation)
        #expect(second.candidates[0].identity != first.candidates[0].identity)
        _ = try engine.process(.reset(nowMs: 5))
        let switched = try engine.setScheme(.xiaohe)
        #expect(switched.preedit.isEmpty)
        for (offset, byte) in "hcde".utf8.enumerated() {
            _ = try engine.process(.char(byte, nowMs: UInt64(6 + offset)))
        }
        let maintained = try #require(try engine.maintain(nowMs: 1000))
        #expect(maintained.displayPinyin == "haode")
        #expect(maintained.preedit.filter { $0.kind != .committed }.map(\.text).joined() == "hcde")
        #expect(try engine.process(.enter(nowMs: 1001)).commit == "hcde")
        _ = try engine.process(.char(104, nowMs: 1002))
        _ = try engine.process(.char(99, nowMs: 1003))
        #expect(try engine.process(.space(nowMs: 1004)).commit?.isEmpty == false)
        try engine.persist()
        #expect(!(try FileManager.default.contentsOfDirectory(atPath: learning.path)).isEmpty)
        engine.destroy()
        engine.destroy()
        #expect(throws: IOSHostError.destroyed) { try engine.process(.reset(nowMs: 1005)) }
        #expect(throws: IOSHostError.destroyed) { try engine.setScheme(.quanpin) }
        #expect(throws: IOSHostError.destroyed) { try engine.maintain(nowMs: 1006) }
        #expect(throws: IOSHostError.destroyed) { try engine.persist() }
        #expect(first.markedText == "hao" && first.candidates == savedCandidates)
    }

    @Test("Real explicit selection twice establishes the default preference; passive Space never votes")
    @MainActor
    func activePreference() throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path))
        defer { engine.destroy() }
        func feed() throws -> IOSFrame {
            var frame: IOSFrame?
            for byte in "hao".utf8 { frame = try engine.process(.char(byte, nowMs: 1)) }
            return try #require(frame)
        }
        func preferences() throws -> String {
            try engine.persist()
            return try learningRows(learning, "selection-preferences-v1.tsv")
        }
        #expect(try feed().candidates.first?.text != "号")
        _ = try engine.process(.space(nowMs: 2))
        #expect(!(try preferences()).contains("号"))
        // One explicit selection is only a vote; the second one makes the preference.
        for row in ["号\tV\t1\t", "号\tP\t0\t"] {
            let frame = try feed()
            #expect(frame.candidates.first?.text != "号")
            let choice = try #require(frame.candidates.first { $0.text == "号" })
            _ = try engine.process(.select(index: choice.identity.absoluteIndex, nowMs: 3), selectionIntent: .explicit)
            #expect(try preferences().contains(row))
        }
        _ = try engine.process(.reset(nowMs: 4))
        #expect(try feed().candidates.first?.text == "号")
    }

    @Test("Real L1 commits persist learning and statistics only when neither private nor paused",
          arguments: [(false, false, true, UInt64(2)), (false, true, false, UInt64(0)),
                      (true, false, false, UInt64(0)), (true, true, false, UInt64(0))])
    @MainActor
    func privacyAndPausedLearningPersistence(privacyMode: Bool, learningPaused: Bool,
                                            expectedEnabled: Bool, expectedCommits: UInt64) throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        let settings = IOSConfiguration().withPrivacyMode(privacyMode).withLearningPaused(learningPaused)
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path,
            configuration: settings, statisticsDay: 20270128
        )
        func expectRecords(_ engine: RustFFIEngine) throws {
            let statistics = try engine.statistics()
            #expect(statistics.usage.total.commits == expectedCommits)
            #expect(statistics.usage.total.hanzi == expectedCommits)
            #expect(statistics.usage.today.commits == expectedCommits)
            let learned = try engine.learningStatistics()
            #expect(learned.learningEnabled == expectedEnabled)
            #expect((learned.counts > 0) == expectedEnabled)
            #expect((learned.tick > 0) == expectedEnabled)
            if !expectedEnabled {
                #expect(learned.userWords == 0)
                #expect(learned.ngrams == 0)
                #expect(statistics.vocabulary.seen == 0)
                #expect(statistics.vocabulary.committed == 0)
            }
        }
        let engine = try RustFFIEngine(configuration: configuration)
        defer { engine.destroy() }
        #expect(try engine.statistics().usage.total.commits == 0)
        #expect(try engine.learningStatistics().counts == 0)
        for _ in 0..<2 {
            var frame: IOSFrame?
            for byte in "hao".utf8 { frame = try engine.process(.char(byte, nowMs: 1)) }
            let composed = try #require(frame)
            #expect(composed.markedText == "hao")
            let choice = try #require(composed.candidates.first { $0.text == "号" })
            let committed = try engine.process(.select(index: choice.identity.absoluteIndex, nowMs: 2),
                                               selectionIntent: .explicit)
            #expect(committed.commit == "号")
        }
        try expectRecords(engine)
        try engine.persist()
        engine.destroy()

        let preferences = try learningRows(learning, "selection-preferences-v1.tsv")
        #expect(preferences.contains("号") == expectedEnabled)
        let reopened = try RustFFIEngine(configuration: configuration)
        defer { reopened.destroy() }
        try expectRecords(reopened)
    }

    @Test("A live host attributes commits to the current injected day across midnight")
    @MainActor
    func sameHostStatisticsDayRollover() throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        var day: UInt32 = 20270128
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path, statisticsDay: day)
        let engine = try RustFFIEngine(configuration: configuration, statisticsDayProvider: { day })
        defer { engine.destroy() }
        func commit() throws {
            for byte in "hao".utf8 { _ = try engine.process(.char(byte, nowMs: 1)) }
            #expect(try engine.process(.space(nowMs: 2)).commit?.isEmpty == false)
        }
        try commit()
        #expect(try engine.statistics().usage.today.commits == 1)
        day = 20270129
        #expect(try engine.statistics().usage.today.commits == 0)
        try commit()
        let snapshot = try engine.statistics()
        #expect(snapshot.usage.today.commits == 1)
        #expect(snapshot.usage.total.commits == 2)
        #expect(snapshot.usage.activeDays == 2)
        #expect(snapshot.usage.recent7Days.commits == 2)
        #expect(try engine.statistics().usage == snapshot.usage)
        try engine.persist()
    }

    @Test("Real host supplies statistics day, snapshots resources, and reports clear failures")
    @MainActor
    func statisticsLearningAndClearLifecycle() throws {
        let learning = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: learning) }
        let configuration = try IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path, learningDirectoryPath: learning.path,
            statisticsDay: 20270128
        )
        let engine = try RustFFIEngine(configuration: configuration)
        defer { engine.destroy() }

        try engine.setStatisticsDay(20270128)
        let statistics = try engine.statistics()
        #expect(statistics.usage.today.commits == 0)
        let learningStatistics = try engine.learningStatistics()
        #expect(learningStatistics.learningEnabled)
        let dictionary = try engine.dictionaryInfo()
        let expectedDictionaryPath = try dictionaryURL().path
        #expect(dictionary.path == expectedDictionaryPath)
        #expect(dictionary.hasLearner)

        _ = try engine.process(.char(104, nowMs: 1))
        #expect(throws: IOSHostError.self) { try engine.clearLearningStatistics() }
        _ = try engine.process(.reset(nowMs: 2))
        _ = try engine.clearLearningStatistics()
        try engine.persist()
        #expect(try engine.learningStatistics().userWords == learningStatistics.userWords)
    }

    @Test("Real L1 remains usable without a learner and bad dictionary bytes fail as typed FFI error")
    @MainActor
    func optionalLearnerAndCreateFailure() throws {
        let engine = try RustFFIEngine(configuration: IOSRustHostConfiguration(
            dictionaryPath: dictionaryURL().path,
            learningDirectoryPath: "/missing/lingxi-ios-learning-" + UUID().uuidString
        ))
        defer { engine.destroy() }
        #expect(try engine.process(.char(104, nowMs: 1)).markedText == "h")
        try engine.persist()
        let invalid = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".lx")
        try Data([0]).write(to: invalid)
        defer { try? FileManager.default.removeItem(at: invalid) }
        #expect(throws: IOSHostError.self) {
            try RustFFIEngine(configuration: IOSRustHostConfiguration(dictionaryPath: invalid.path))
        }
    }
}

@MainActor
struct AuxiliaryTableSelectionParseTests {
    @Test func unparseableTableIsNeverSaved() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = AuxiliaryTableLibrary.configured(directory: root)
        // Import does not parse, so this also installs a table the engine cannot read.
        func add(_ name: String, _ text: String) throws -> AuxiliaryTableReference {
            let draft = try library.stageImport(data: Data(text.utf8), sourceName: "\(name).tsv", rule: .none)
            return try library.commitImport(draft, stats: .init(read: 1, usable: 1)).reference
        }
        let good = try add("good", "星\tab\n")
        let bad = try add("bad", "no tab, so no usable record\n")
        var saved: [AuxiliaryTableReference] = []
        func select(_ reference: AuxiliaryTableReference) throws {
            try library.saveSelection(reference, inspect: {
                _ = try RustFFIEngine.inspectAuxiliaryTable(path: $0, rule: $1)
            }, save: { saved.append($0.reference) })
        }

        #expect(throws: AuxiliaryTableLibraryError.self) { try select(bad) }
        #expect(saved.isEmpty)
        try select(good)
        #expect(saved == [good])
    }
}

#endif

@Test("Extension host configuration resolves an unmigrated table without writing")
func auxiliaryHostConfigurationIsReadOnly() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let dictionary = root.appendingPathComponent("sample.lx")
    try Data("dictionary".utf8).write(to: dictionary)
    let old = root.appendingPathComponent("auxiliary-tables")
    let library = AuxiliaryTableLibrary(root: old)
    let draft = try library.stageImport(data: Data("好\tab\n".utf8), sourceName: "mine.tsv", rule: .none)
    let item = try library.commitImport(draft, stats: .init(read: 1, usable: 1))
    let before = try files.subpathsOfDirectory(atPath: root.path).sorted()

    let settings = IOSConfiguration().withAuxiliaryCode(.init(enabled: true, unclassifiedTableID: item.reference.id))
    let configuration = try IOSRustHostConfiguration(
        resources: IOSResourcePaths(dictionaryPath: dictionary.path, sharedDirectoryURL: root),
        configuration: settings)

    #expect(configuration.auxiliaryTable?.item?.reference == item.reference)
    #expect(try files.subpathsOfDirectory(atPath: root.path).sorted() == before)
}
