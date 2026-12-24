import CryptoKit
import Foundation
import Testing
import LingxiDictionaryStorage
@testable import LingxiIOSShared

@Suite("Downloaded App Group dictionaries")
struct DownloadedDictionaryTests {
    private let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1/release").standardizedFileURL

    private func install(_ root: URL) throws {
        let stage = root.appendingPathComponent("dict/staging/test")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: stage)
        let release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        try installation.activate(installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities))
    }

    @Test func hostAndKeyboardUseTheSameCompletedReleaseWithoutAnEmbeddedBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try install(root)
        let host = try IOSResourcePaths.forSettingsApp(sharedDirectoryURL: root)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(IOSResourcePaths.learningDirectoryName).path))
        let keyboard = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(host.dictionaryPath == keyboard.dictionaryPath)
        #expect(host.domainPath == keyboard.domainPath)
        #expect(host.englishPath == keyboard.englishPath)
        #expect(host.emojiPath == keyboard.emojiPath)
        #expect(host.diagnostics.dictionarySource == .downloaded)
        #expect(keyboard.dictionaryPath.contains("/dict/base/official/"))
        #expect(keyboard.domainPath?.contains("/dict/extensions/official/") == true)
        #expect(keyboard.englishPath != nil && keyboard.emojiPath != nil)
        #expect(!keyboard.learningStorageUnavailable)
    }

    @Test func interruptedDownloadCannotBecomeKeyboardResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("dict/staging/incomplete"), withIntermediateDirectories: true)
        #expect(throws: IOSResourceError.dictionaryUnavailable) { try IOSResourcePaths.forSettingsApp(sharedDirectoryURL: root) }
    }

    @Test func migrationPendingUsesFlatPathsUntilOfficialActivation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let flat = root.appendingPathComponent("dict/base.lx")
        try FileManager.default.createDirectory(at: flat.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("base.lx"), to: flat)
        let legacy = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(legacy.dictionaryPath == flat.path && legacy.distribution == nil)
        try install(root)
        let reactivated = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(reactivated.dictionaryPath != legacy.dictionaryPath)
        #expect(reactivated.distribution?.activeReleaseID != nil)
    }

    @Test func keepsAllExtensionsAndUsesManifestPathsForIndependentSidecars() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root.appendingPathComponent("dict"))
        let stage = installation.root.appendingPathComponent("staging/test")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: stage)
        let decoder = JSONDecoder()
        var release = try decoder.decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        for index in release.resources.indices where ["english", "emoji", "auxiliary"].contains(release.resources[index].kind) {
            let original = release.resources[index].filename
            let renamed = "explicit-" + original
            try FileManager.default.moveItem(at: stage.appendingPathComponent(original), to: stage.appendingPathComponent(renamed))
            release.resources[index].filename = renamed
        }
        var extensionCopy = try #require(release.resources.first { $0.kind == "extension" })
        try FileManager.default.copyItem(at: stage.appendingPathComponent(extensionCopy.filename), to: stage.appendingPathComponent("extra.lx"))
        extensionCopy.id = "another-extension"
        extensionCopy.filename = "extra.lx"
        release.resources.append(extensionCopy)
        var levels = try #require(release.resources.first { $0.kind == "english" })
        let levelsData = Data("A1\tapp\n".utf8)
        levels.id = "cefr-data"
        levels.kind = "levels"
        levels.filename = "explicit-cefr.tsv"
        levels.byteLength = Int64(levelsData.count)
        levels.sha256 = SHA256.hash(data: levelsData).map { String(format: "%02x", $0) }.joined()
        try levelsData.write(to: stage.appendingPathComponent(levels.filename))
        release.resources.append(levels)
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        let paths = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(paths.distribution?.supportsVersionedABI == true)
        #expect(paths.distribution?.extensions.map(\.id) == ["official-domain", "another-extension"])
        #expect(Set(paths.domainPaths) == Set([try #require(installed.url(for: "official-domain")).path,
                                               try #require(installed.url(for: "another-extension")).path]))
        #expect(paths.englishPath == installed.url(for: "english")?.path)
        #expect(paths.emojiPath == installed.url(for: "emoji")?.path)
        #expect(paths.levelsPath == installed.url(for: "cefr-data")?.path)
        #expect(paths.distribution?.auxiliary.first { $0.id == "builtin-strokes" }?.url.path
            == installed.url(for: "builtin-strokes")?.path)
    }

    @Test func unavailableLearningDoesNotDisableInstalledDictionaries() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try install(root)
        try Data("not a directory".utf8).write(to: root.appendingPathComponent(IOSResourcePaths.learningDirectoryName))
        let paths = try IOSResourcePaths.forKeyboard(sharedDirectoryURL: root)
        #expect(paths.learningStorageUnavailable)
        #expect(paths.diagnostics.dictionarySource == .downloaded)
        #expect(paths.englishPath != nil)
    }
}
