import Foundation
import Testing
@testable import LingxiDictionaryDistribution
import LingxiDictionaryStorage

private let capabilities = ["lx": 1, "english": 1, "emoji": 1, "auxiliary": 1]
var fixture: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../distribution/fixtures/synthetic-v1").standardizedFileURL
}
private func manifest() throws -> DictionaryRelease {
    try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: fixture.appendingPathComponent("release/manifest.json")))
}
func temporaryRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@Suite("Dictionary catalog and installation")
struct DictionaryInstallationTests {
    @Test func goldenCatalogSelectsCompatibleReleaseAndRejectsUnsupportedSchema() throws {
        var catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: Data(contentsOf: fixture.appendingPathComponent("channel.json")))
        #expect(try catalog.compatibleRelease(capabilities: capabilities)?.releaseID == "2026.11.13.1")
        #expect(try catalog.compatibleRelease(capabilities: ["lx": 1]) == nil)
        catalog.schemaVersion = 2
        #expect(throws: (any Error).self) { try catalog.compatibleRelease(capabilities: capabilities) }
    }

    @Test func lexicalCompanionsStayBesideEnglishAndSelectByCapability() throws {
        let source = fixture.deletingLastPathComponent().appendingPathComponent("synthetic-v2")
        let catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: Data(contentsOf: source.appendingPathComponent("channel.json")))
        #expect(try catalog.compatibleRelease(capabilities: capabilities)?.releaseID == "2026.11.13.1")
        #expect(try catalog.compatibleRelease(capabilities: DictionaryUpdateService.capabilities)?.releaseID == "2026.11.14.1")
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = root.appendingPathComponent("staging/lexical")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source.appendingPathComponent("release"), to: stage)
        let release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let installed = try DictionaryInstallation(root: root).prepare(stage: stage, release: release, capabilities: DictionaryUpdateService.capabilities)
        #expect(installed.url(kind: "emoji_search")?.deletingLastPathComponent() == installed.url(kind: "english")?.deletingLastPathComponent())
        #expect(installed.url(kind: "levels")?.deletingLastPathComponent() == installed.url(kind: "english")?.deletingLastPathComponent())
    }

    @Test func invalidManifestCannotBeInstalled() throws {
        var release = try manifest()
        try release.validate(capabilities: capabilities)
        release.resources[0].filename = "../outside"
        #expect(throws: (any Error).self) { try release.validate(capabilities: capabilities) }
        release = try manifest()
        release.resources[0].dependencies.append("missing")
        #expect(throws: (any Error).self) { try release.validate(capabilities: capabilities) }
        release = try manifest()
        release.resources.append(release.resources[0])
        #expect(throws: (any Error).self) { try release.validate(capabilities: capabilities) }
    }

    @Test func corruptDependencyAndInterruptedStageLeaveActiveUntouched() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let stage = root.appendingPathComponent("staging/incomplete")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        try Data("broken".utf8).write(to: stage.appendingPathComponent("emoji-annotations.tsv"))
        #expect(throws: (any Error).self) { try installation.prepare(stage: stage, release: manifest(), capabilities: capabilities) }
        #expect(try installation.active() == nil)
        #expect(FileManager.default.fileExists(atPath: stage.path))
    }

    @Test func retryDoesNotReuseCorruptedCompletedRelease() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("staging"), withIntermediateDirectories: true)
        let firstStage = root.appendingPathComponent("staging/first")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: firstStage)
        let installed = try installation.prepare(stage: firstStage, release: manifest(), capabilities: capabilities)
        let base = try #require(installed.url(kind: "base"))
        try Data(repeating: 0, count: Data(contentsOf: base).count).write(to: base)
        let retry = root.appendingPathComponent("staging/retry")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: retry)
        #expect(throws: (any Error).self) { try installation.prepare(stage: retry, release: manifest(), capabilities: capabilities) }
        #expect(try installation.active() == nil)
    }

    @Test func completeInstallRollbackAndImmutableReleaseIdentity() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("staging"), withIntermediateDirectories: true)
        let firstStage = root.appendingPathComponent("staging/first")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: firstStage)
        let first = try installation.prepare(stage: firstStage, release: manifest(), capabilities: capabilities)
        try installation.activate(first)
        #expect(try installation.active()?.release.releaseID == "2026.11.13.1")
        #expect(try installation.active()?.url(for: "official-base")?.lastPathComponent == "base.lx")
        var secondRelease = try manifest()
        secondRelease.releaseID = "2026.11.14.1"
        for index in secondRelease.resources.indices { secondRelease.resources[index].version = secondRelease.releaseID }
        let secondStage = root.appendingPathComponent("staging/second")
        // A terminated install can leave a category directory without its completion manifest.
        let interrupted = root.appendingPathComponent("base/official/\(secondRelease.releaseID)")
        try FileManager.default.createDirectory(at: interrupted, withIntermediateDirectories: true)
        try Data("incomplete".utf8).write(to: interrupted.appendingPathComponent("base.lx"))
        #expect(try installation.active()?.release.releaseID == first.release.releaseID)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: secondStage)
        let second = try installation.prepare(stage: secondStage, release: secondRelease, capabilities: capabilities)
        try installation.activate(second)
        #expect(try installation.previous()?.release.releaseID == "2026.11.13.1")
        try installation.rollback()
        #expect(try installation.active()?.release.releaseID == "2026.11.13.1")
        #expect(try installation.blockedReleaseIDs().contains("2026.11.14.1") == true)
        #expect(throws: (any Error).self) { try installation.rollback() }
        #expect(try installation.active()?.release.releaseID == "2026.11.13.1")
        secondRelease.resources[0].license = "changed immutable metadata"
        let thirdStage = root.appendingPathComponent("staging/third")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: thirdStage)
        #expect(throws: (any Error).self) { try installation.prepare(stage: thirdStage, release: secondRelease, capabilities: capabilities) }
    }

    @Test func entireConfigurationDirectoryCanMoveWithoutOriginalPathsOrNetwork() throws {
        let original = try temporaryRoot()
        let moved = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: original); try? FileManager.default.removeItem(at: moved) }
        try Data("{\"selectedBase\":\"official-base\"}".utf8).write(to: original.appendingPathComponent("config.json"))
        let resources = original.appendingPathComponent("dict")
        let stage = resources.appendingPathComponent("staging/backup")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        let installation = DictionaryInstallation(root: resources)
        try installation.activate(installation.prepare(stage: stage, release: manifest(), capabilities: capabilities))
        let destination = moved.appendingPathComponent("Lingxi")
        try FileManager.default.copyItem(at: original, to: destination)
        try FileManager.default.removeItem(at: original)
        let restored = try #require(try DictionaryInstallation(root: destination.appendingPathComponent("dict")).active())
        let base = try #require(restored.url(for: "official-base"))
        #expect(restored.directory.path.hasPrefix(destination.path))
        #expect(base.path == destination.appendingPathComponent("dict/base/official/2026.11.13.1/base.lx").path)
        #expect(restored.url(for: "official-domain")?.path == destination.appendingPathComponent("dict/extensions/official/2026.11.13.1/domain.lx").path)
        #expect(restored.url(kind: "auxiliary")?.path == destination.appendingPathComponent("dict/auxiliary/official/2026.11.13.1/aux-strokes.tsv").path)
        #expect(try String(contentsOf: base, encoding: .utf8) == "Synthetic licensed test data\n")
        #expect(try String(contentsOf: destination.appendingPathComponent("config.json"), encoding: .utf8) == "{\"selectedBase\":\"official-base\"}")
    }

    @Test func fileIdentityUsesRustContractKeys() throws {
        let encoded = try JSONEncoder().encode(DictionaryFileIdentity(modifiedSeconds: 7, modifiedNanoseconds: 9))
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["modified_seconds"] as? Int == 7)
        #expect(object["modified_nanoseconds"] as? Int == 9)
        #expect(object["modifiedSeconds"] == nil)
    }

    @Test func symlinkedStageResourceIsRejected() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = root.appendingPathComponent("staging/symlink")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        let external = root.appendingPathComponent("outside.lx")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release/base.lx"), to: external)
        let base = stage.appendingPathComponent("base.lx")
        try FileManager.default.removeItem(at: base)
        try FileManager.default.createSymbolicLink(at: base, withDestinationURL: external)
        #expect(throws: (any Error).self) {
            try DictionaryInstallation(root: root).prepare(stage: stage, release: manifest(), capabilities: capabilities)
        }
    }
    @Test func installWritesBoundReceiptAndTamperingRequiresBackfillValidation() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = root.appendingPathComponent("staging/receipt")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        let installation = DictionaryInstallation(root: root)
        let expectedRelease = try manifest()
        let installed = try installation.prepare(stage: stage, release: expectedRelease, capabilities: capabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        let receipt = try #require(try installation.receipts()["official-base"])
        let allReceipts = try installation.receipts(forReleaseID: expectedRelease.releaseID)
        #expect(allReceipts["official-base"] == receipt)

        #expect(receipt.releaseID == expectedRelease.releaseID)
        #expect(receipt.relativePath == "base/official/2026.11.13.1/base.lx")
        let installedLength = try Data(contentsOf: installed.url(for: "official-base")!).count
        #expect(receipt.byteLength == UInt64(installedLength))
        try Data("tampered\n".utf8).write(to: installed.url(for: "official-base")!)
        #expect(throws: (any Error).self) { try installation.backfillReceipts(validate: { _, _ in }) }
    }

    @Test func legacyImportUsesHostValidationAndRecordVisibilityWithOfficialPrecedence() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("Dictionaries/base.lx")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("legacy base\n".utf8).write(to: legacy)
        let installation = DictionaryInstallation(root: root)
        let imported = try installation.importLegacy(sources: [(legacy, "base")]) { url, kind in
            #expect(kind == "base")
            #expect(url == legacy)
            return DictionaryImportValidation(formatVersion: 1, entryCount: 4)
        }
        let record = try #require(imported.first)
        #expect(record.path.hasPrefix("base/imported/"))
        #expect(record.path.hasSuffix(".lx"))
        #expect(FileManager.default.fileExists(atPath: legacy.path))
        try installation.setSelection(DictionarySelectionState(selectedBaseID: record.id))
        let importedSelection = try installation.selectedResources()
        #expect(importedSelection.base?.path == root.appendingPathComponent(record.path).path)
        try installation.setSelection(DictionarySelectionState(selectedBaseID: record.id, enabledExtensionIDs: []))
        try installOfficialForTest(installation: installation, root: root)
        let officialSelection = try installation.selectedResources()
        #expect(officialSelection.base?.path.contains("official") == true)
    }

    private func installOfficialForTest(installation: DictionaryInstallation, root: URL) throws {
        let stage = root.appendingPathComponent("staging/official")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        try installation.activate(installation.prepare(stage: stage, release: try manifest(), capabilities: capabilities))
    }
}

@Suite("Dictionary update scheduling")
struct DictionaryPolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func successExpiresAfterOneDayAndManualCheckOverridesDisable() {
        var policy = DictionaryUpdatePolicy()
        #expect(policy.shouldCheck(at: now, manual: false))
        policy.succeeded(at: now, jitter: 0)
        #expect(!policy.shouldCheck(at: now.addingTimeInterval(86_399), manual: false))
        #expect(policy.shouldCheck(at: now.addingTimeInterval(86_400), manual: false))
        policy.automaticChecks = false
        #expect(!policy.shouldCheck(at: now.addingTimeInterval(100_000), manual: false))
        #expect(policy.shouldCheck(at: now, manual: true))
    }

    @Test func failuresBackOffAndHonorRetryAfter() {
        var policy = DictionaryUpdatePolicy()
        for delay in [300.0, 1800, 7200, 86400, 86400] {
            policy.failed(at: now)
            #expect(policy.nextCheck == now.addingTimeInterval(delay))
            #expect(!policy.shouldCheck(at: now.addingTimeInterval(delay - 1), manual: false))
        }
        policy.failed(at: now, retryAfter: 100_000)
        #expect(policy.nextCheck == now.addingTimeInterval(100_000))
        policy.succeeded(at: now, jitter: 100)
        #expect(policy.failureCount == 0)
        #expect(policy.nextCheck == now.addingTimeInterval(86_500))
    }

    @Test func ignoredAndRolledBackVersionsNeverHideWithdrawal() {
        var policy = DictionaryUpdatePolicy()
        policy.ignoredReleaseID = "2026.11.14.1"
        #expect(!policy.shouldOffer("2026.11.14.1", withdrawn: false, blocked: []))
        #expect(policy.shouldOffer("2026.11.15.1", withdrawn: false, blocked: []))
        #expect(!policy.shouldOffer("2026.11.15.1", withdrawn: false, blocked: ["2026.11.15.1"]))
        #expect(policy.shouldOffer("2026.11.14.1", withdrawn: true, blocked: ["2026.11.14.1"]))
    }
}
