import Foundation
import Testing
import LingxiDictionaryDistribution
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
        try installation.activate(installation.prepare(stage: stage, release: release, capabilities: DictionaryUpdateService.capabilities))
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
