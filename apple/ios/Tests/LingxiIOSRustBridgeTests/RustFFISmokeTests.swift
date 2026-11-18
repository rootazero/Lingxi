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
    #expect(!available.englishCandidatesEnabled && !available.emojiCandidatesEnabled)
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
    #expect(!configuration.englishCandidatesEnabled)
    #expect(!configuration.emojiCandidatesEnabled)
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
        #expect(try start().path == imported.path)
        let stage = installation.root.appendingPathComponent("staging/test")
        try files.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.copyItem(at: fixture, to: stage)
        var release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        release.resources.removeAll { !["base", "extension", "english", "emoji", "license"].contains($0.kind) }
        func replace(_ resource: DictionaryResource, with data: Data) throws -> DictionaryResource {
            var resource = resource
            resource.byteLength = Int64(data.count)
            resource.sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try data.write(to: stage.appendingPathComponent(resource.filename))
            return resource
        }
        let fixtureDirectory = try dictionaryURL().deletingLastPathComponent()
        var secondExtension = try #require(release.resources.first { $0.kind == "extension" })
        secondExtension.id = "official-second-domain"
        secondExtension.filename = "domain-second.lx"
        release.resources.append(secondExtension)
        release.resources = try release.resources.map { resource in
            switch resource.id {
            case "official-base": return try replace(resource, with: Data(contentsOf: flat))
            case "official-domain": return try replace(resource, with: Data(contentsOf: fixtureDirectory.appendingPathComponent("zun.lx")))
            case "official-second-domain": return try replace(resource, with: Data(contentsOf: fixtureDirectory.appendingPathComponent("zang.lx")))
            case "english": return try replace(resource, with: Data("# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\nhao\tHao\t1\tmeasured\ttest\ttest\n".utf8))
            case "emoji": return try replace(resource, with: Data("# lingxi-emoji-resource-v1 word emoji\n好\t👌\n".utf8))
            default: return resource
            }
        }
        let keptIDs = Set(release.resources.map(\.id))
        release.defaultResourceIDs = release.defaultResourceIDs.filter(keptIDs.contains) + [secondExtension.id]
        for index in release.resources.indices {
            release.resources[index].dependencies = release.resources[index].dependencies.filter(keptIDs.contains)
        }
        let installed = try installation.prepare(stage: stage, release: release, capabilities: DictionaryCatalog.supportedCapabilities)
        try IOSDictionaryReleaseValidation.validate(installed)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        #expect(try start().path == installed.url(for: "official-base")?.path)

        // Temporarily remove one verified extension, then restore it and reload the same native handle.
        let secondPath = try #require(installed.url(for: secondExtension.id))
        let held = root.appendingPathComponent("held.lx")
        try files.moveItem(at: secondPath, to: held)
        let resources = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        let config = try IOSRustHostConfiguration(resources: resources,
            configuration: IOSConfiguration().withScheme(.quanpin))
        let engine = try RustFFIEngine(configuration: config)
        defer { engine.destroy() }
        func candidates(_ keys: String) throws -> [String] {
            var frame = try engine.process(.reset(nowMs: 1))
            for (index, byte) in keys.utf8.enumerated() {
                frame = try engine.process(.char(byte, nowMs: UInt64(index + 2)))
            }
            return frame.candidates.map(\.text)
        }
        #expect(try candidates("zun").contains("尊"))
        #expect(try !candidates("zang").contains("赃"))
        try files.moveItem(at: held, to: secondPath)
        let restored = try installation.hostResources()
        try engine.reloadDistribution(try #require(restored))
        #expect(try candidates("zun").contains("尊"))
        #expect(try candidates("zang").contains("赃"))
        let selected = try candidates("hao")
        #expect(selected.contains("Hao"))
        #expect(selected.contains("👌"))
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
        #expect(!configuration.englishCandidatesEnabled)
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

    @Test("Real explicit selection establishes the default threshold-one preference; passive Space never votes")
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
        for _ in 1...2 {
            let frame = try feed()
            let choice = try #require(frame.candidates.first { $0.text == "号" })
            _ = try engine.process(.select(index: choice.identity.absoluteIndex, nowMs: 3), selectionIntent: .explicit)
            let rows = try preferences()
            #expect(rows.contains("号"))
            #expect(rows.contains("号\tP\t0\t"))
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
#endif
