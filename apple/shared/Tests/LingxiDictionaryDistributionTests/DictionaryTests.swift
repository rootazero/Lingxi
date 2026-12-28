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
    /// Unlike the temporary directory, such a root (and the application support directory) yields URLs
    /// without a trailing slash until the release directory exists.
    @Test func newReleaseActivatesBelowARootMadeFromAPath() throws {
        let root = URL(fileURLWithPath: try temporaryRoot().path, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = root.appendingPathComponent("staging/first")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        let release = try manifest()
        let installation = DictionaryInstallation(root: root)
        try installation.activate(installation.prepare(stage: stage, release: release,
            resourceIDs: Set(release.resources.map(\.id)), capabilities: capabilities))
        #expect(try installation.activeReleaseID() == release.releaseID)
    }

    @Test(arguments: ["staging", "base", "base/imported"])
    func legacyImportRejectsLinkedParent(linkPath: String) throws {
        let files = FileManager.default
        let sandbox = try temporaryRoot()
        defer { try? files.removeItem(at: sandbox) }
        let root = sandbox.appendingPathComponent("dict")
        let outside = sandbox.appendingPathComponent("outside")
        let link = root.appendingPathComponent(linkPath)
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: link, withDestinationURL: outside)
        let registry = root.appendingPathComponent("imports.json")
        let original = Data("[]\n".utf8)
        try original.write(to: registry)
        let source = fixture.appendingPathComponent("release/base.lx")
        #expect(throws: (any Error).self) {
            try DictionaryInstallation(root: root).importLegacy(sources: [(source, "base")]) { _, _ in
                DictionaryImportValidation(formatVersion: 1, entryCount: 1)
            }
        }
        #expect(try files.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(try Data(contentsOf: registry) == original)
        if linkPath != "staging" { #expect(!files.fileExists(atPath: root.appendingPathComponent("staging").path)) }
    }

    @Test func legacyImportRejectsLinkedDictionaryRoot() throws {
        let files = FileManager.default
        let sandbox = try temporaryRoot()
        defer { try? files.removeItem(at: sandbox) }
        // `dict` itself is the link, so every child path validates only after the link is followed.
        let outside = sandbox.appendingPathComponent("outside")
        let root = sandbox.appendingPathComponent("dict")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: root, withDestinationURL: outside)
        let source = fixture.appendingPathComponent("release/base.lx")
        #expect(throws: (any Error).self) {
            try DictionaryInstallation(root: root).importLegacy(sources: [(source, "base")]) { _, _ in
                DictionaryImportValidation(formatVersion: 1, entryCount: 1)
            }
        }
        #expect(try files.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    @Test func goldenCatalogSelectsCompatibleReleaseAndRejectsUnsupportedSchema() throws {
        var catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: Data(contentsOf: fixture.appendingPathComponent("channel.json")))
        #expect(try catalog.compatibleRelease(capabilities: capabilities)?.releaseID == "2026.11.13.1")
        #expect(try catalog.compatibleRelease(capabilities: ["lx": 1]) == nil)
        catalog.schemaVersion = 2
        #expect(throws: (any Error).self) { try catalog.compatibleRelease(capabilities: capabilities) }
    }

    @Test func releaseIDsMatchTheSharedCases() throws {
        let file = fixture.deletingLastPathComponent().appendingPathComponent("release-id/cases.json")
        let cases = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file))
        for id in try #require(cases["valid"]) { #expect(DictionaryRelease.validReleaseID(id), "\(id)") }
        for id in try #require(cases["invalid"]) { #expect(!DictionaryRelease.validReleaseID(id), "\(id)") }
        var catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: Data(contentsOf: fixture.appendingPathComponent("channel.json")))
        let template = try #require(catalog.releases.first)
        let ascending = try #require(cases["ascending"])
        for (older, newer) in zip(ascending, ascending.dropFirst()) {
            for ids in [[older, newer], [newer, older]] {
                catalog.releases = ids.enumerated().map { index, id in
                    var entry = template
                    entry.series = "s\(index)"
                    entry.releaseID = id
                    return entry
                }
                #expect(try catalog.compatibleRelease(capabilities: capabilities)?.releaseID == newer)
            }
        }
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
        let installed = try DictionaryInstallation(root: root).prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryUpdateService.capabilities)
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
        #expect(throws: (any Error).self) { try installation.prepare(stage: stage, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities) }
        #expect(try installation.active() == nil)
        #expect(FileManager.default.fileExists(atPath: stage.path))
    }

    @Test func prepareRejectsOversizedEncodedManifestBeforeMovingPayloads() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let stage = root.appendingPathComponent("staging/oversized")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        var release = try manifest()
        release.resources[0].license = String(repeating: "x", count: 256 * 1024)
        #expect(throws: (any Error).self) { try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: capabilities) }
        #expect(FileManager.default.fileExists(atPath: stage.appendingPathComponent("base.lx").path))
        #expect(try installation.active() == nil)
    }

    @Test func retryReplacesACorruptedCompletedReleaseOnlyWithAVerifiedCopy() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("staging"), withIntermediateDirectories: true)
        let firstStage = root.appendingPathComponent("staging/first")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: firstStage)
        let installed = try installation.prepare(stage: firstStage, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities)
        let base = try #require(installed.url(kind: "base"))
        let original = try Data(contentsOf: base)
        let damaged = Data(repeating: 0, count: original.count)
        try damaged.write(to: base)
        let retry = root.appendingPathComponent("staging/retry")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: retry)
        try damaged.write(to: retry.appendingPathComponent(base.lastPathComponent))
        #expect(throws: (any Error).self) { try installation.prepare(stage: retry, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities) }
        #expect(try Data(contentsOf: base) == damaged)

        try original.write(to: retry.appendingPathComponent(base.lastPathComponent))
        _ = try installation.prepare(stage: retry, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities)
        #expect(try Data(contentsOf: base) == original)
        #expect(try installation.active() == nil)
    }

    @Test func completeInstallRollbackAndImmutableReleaseIdentity() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("staging"), withIntermediateDirectories: true)
        let firstStage = root.appendingPathComponent("staging/first")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: firstStage)
        let first = try installation.prepare(stage: firstStage, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities)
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
        let second = try installation.prepare(stage: secondStage, release: secondRelease, resourceIDs: Set(secondRelease.resources.map(\.id)), capabilities: capabilities)
        try installation.activate(second)
        #expect(try installation.previous()?.release.releaseID == "2026.11.13.1")
        try installation.rollback(validateResource: { _, _, _ in }) { _ in }
        #expect(try installation.active()?.release.releaseID == "2026.11.13.1")
        #expect(try installation.blockedReleaseIDs().contains("2026.11.14.1") == true)
        #expect(throws: (any Error).self) { try installation.rollback(validateResource: { _, _, _ in }) { _ in } }
        #expect(try installation.active()?.release.releaseID == "2026.11.13.1")
        secondRelease.resources[0].license = "changed immutable metadata"
        let thirdStage = root.appendingPathComponent("staging/third")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: thirdStage)
        #expect(throws: (any Error).self) { try installation.prepare(stage: thirdStage, release: secondRelease, resourceIDs: Set(secondRelease.resources.map(\.id)), capabilities: capabilities) }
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
        try installation.activate(installation.prepare(stage: stage, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities))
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
            try DictionaryInstallation(root: root).prepare(stage: stage, release: manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities)
        }
    }
    @Test func mixedLegacyMigrationReportsBadOptionalAndContinues() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appendingPathComponent("legacy/base.lx")
        let goodExtension = root.appendingPathComponent("legacy/good.lx")
        let healthyExtension = root.appendingPathComponent("legacy/healthy.lx")
        let badExtension = root.appendingPathComponent("legacy/bad.lx")
        try FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("valid base".utf8).write(to: base); try Data("orphan extension".utf8).write(to: goodExtension); try Data("healthy extension".utf8).write(to: healthyExtension); try Data("bad extension".utf8).write(to: badExtension)
        let orphanID = "legacy-extension-\(try dictionarySHA256(file: goodExtension).prefix(16))"
        let orphan = root.appendingPathComponent("extensions/imported/\(orphanID).lx")
        try FileManager.default.createDirectory(at: orphan.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0, count: Data(contentsOf: goodExtension).count).write(to: orphan)
        let installation = DictionaryInstallation(root: root)
        let result = try installation.importLegacyWithDiagnostics(sources: [(base, "base"), (badExtension, "extension"), (goodExtension, "extension"), (healthyExtension, "extension")]) { url, kind in
            if url == badExtension { throw DictionaryDistributionError.invalid("bad optional source") }
            return DictionaryImportValidation(formatVersion: 1, entryCount: 2)
        }
        #expect(result.records.contains(where: { $0.kind == "base" }))
        #expect(result.records.contains(where: { $0.kind == "extension" }))
        #expect(result.diagnostics.count == 2)
        #expect(result.diagnostics.contains(where: { $0.source == badExtension.path }))
        #expect(result.diagnostics.contains(where: { $0.source == goodExtension.path }))
        #expect(FileManager.default.fileExists(atPath: base.path)); #expect(FileManager.default.fileExists(atPath: badExtension.path))
        #expect(FileManager.default.fileExists(atPath: healthyExtension.path))
    }
    @Test func installWritesBoundReceiptAndTamperingRequiresBackfillValidation() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let stage = root.appendingPathComponent("staging/receipt")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        let installation = DictionaryInstallation(root: root)
        let expectedRelease = try manifest()
        let installed = try installation.prepare(stage: stage, release: expectedRelease, resourceIDs: Set(expectedRelease.resources.map(\.id)), capabilities: capabilities)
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
        try FileManager.default.removeItem(at: root.appendingPathComponent("receipts.json"))
        #expect(throws: (any Error).self) { try installation.backfillReceipts(validate: { _, _ in }) }
    }
    @Test func receiptLifecyclePreservesActiveAndRollbackCoverage() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("staging"), withIntermediateDirectories: true)
        func prepare(_ id: String) throws -> InstalledDictionaryRelease {
            let stage = root.appendingPathComponent("staging/\(id)"); try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
            var release = try manifest(); release.releaseID = id
            for i in release.resources.indices { release.resources[i].version = id }
            return try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: capabilities)
        }
        let a = try prepare("2026.11.13.1"); try installation.finalize(a) { _, _ in }; try installation.activate(a)
        let aReceipt = try #require(try installation.receipts(forReleaseID: a.release.releaseID)["official-base"])
        let b = try prepare("2026.11.14.1")
        #expect(throws: (any Error).self) { try installation.finalize(b) { _, _ in throw DictionaryDistributionError.invalid("native failure") } }
        #expect(try installation.receipts(forReleaseID: a.release.releaseID)["official-base"] == aReceipt)
        let receiptBackup = try Data(contentsOf: root.appendingPathComponent("receipts.json"))
        try FileManager.default.removeItem(at: root.appendingPathComponent("receipts.json"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("receipts.json"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try installation.finalize(b) { _, _ in } }
        try FileManager.default.removeItem(at: root.appendingPathComponent("receipts.json"))
        try receiptBackup.write(to: root.appendingPathComponent("receipts.json"))
        try installation.finalize(b) { _, _ in }; try installation.activate(b); try installation.rollback(validateResource: { _, _, _ in }) { _ in }
        let rolledBackReceipt = try #require(try installation.receipts(forReleaseID: a.release.releaseID)["official-base"])
        #expect(rolledBackReceipt.resourceID == aReceipt.resourceID)
        #expect(rolledBackReceipt.releaseID == aReceipt.releaseID)
        #expect(rolledBackReceipt.relativePath == aReceipt.relativePath)
        #expect(rolledBackReceipt.byteLength == aReceipt.byteLength)
        #expect(rolledBackReceipt.sha256 == aReceipt.sha256)
    }

    @Test func selectionAndUserBackfillPreserveIdentityAndIndependentExtensions() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let user = root.appendingPathComponent("custom/user.lx")
        let ext = root.appendingPathComponent("custom/ext.lx")
        try FileManager.default.createDirectory(at: user.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("user".utf8).write(to: user); try Data("ext".utf8).write(to: ext)
        let userRecord = try installation.backfillUserImport(id: "user-base", kind: "base", relativePath: "custom/user.lx") { _, _ in DictionaryImportValidation(formatVersion: 1, entryCount: 2) }
        let extRecord = try installation.backfillUserImport(id: "user-ext", kind: "extension", relativePath: "custom/ext.lx") { _, _ in DictionaryImportValidation(formatVersion: 1, entryCount: 2) }
        #expect(try installation.selectedResources().base == nil)
        try installation.setSelection(DictionarySelectionState(selectedBaseID: userRecord.id, enabledExtensionIDs: [extRecord.id]))
        let selected = try installation.selectedResources(); #expect(selected.base?.path == user.path); #expect(selected.extensions.count == 1)
        #expect(throws: (any Error).self) { try installation.setSelection(DictionarySelectionState(selectedBaseID: extRecord.id)) }
        try Data("changed".utf8).write(to: user)
        #expect(throws: (any Error).self) { try installation.backfillUserImport(id: userRecord.id, kind: "base", relativePath: userRecord.path) { _, _ in DictionaryImportValidation(formatVersion: 1, entryCount: 2) } }
        #expect(userRecord.path == "custom/user.lx")
    }
    @Test func interruptedLegacyRegistrationReusesExistingTargetWithoutStagingCopy() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("legacy.lx")
        try Data("legacy dictionary".utf8).write(to: source)
        let installation = DictionaryInstallation(root: root)
        let validate: @Sendable (URL, String) throws -> DictionaryImportValidation = { _, _ in
            .init(formatVersion: 1, entryCount: 1)
        }
        #expect(throws: (any Error).self) {
            try installation.importLegacyWithDiagnostics(sources: [(source, "base")], willRegister: { _ in
                throw DictionaryDistributionError.invalid("interrupted before publishing import")
            }, validate: validate)
        }
        #expect(try installation.importedResources().isEmpty)
        let payloads = root.appendingPathComponent("base/imported")
        let existing = try #require(FileManager.default.contentsOfDirectory(at: payloads, includingPropertiesForKeys: []).first)
        let records = try installation.importLegacy(sources: [(source, "base")], validate: validate)
        let record = try #require(records.first)
        #expect(root.appendingPathComponent(record.path).standardizedFileURL.path == existing.standardizedFileURL.path)
        #expect(try installation.importedResources() == records)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("staging").path).isEmpty)
    }

    @Test func importedDeclarationsSurviveRebindingAndOldRecordsDecodeAsUnknown() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let original = root.appendingPathComponent("user.lx")
        try Data("import".utf8).write(to: original)
        let record = try installation.backfillUserImport(id: "user", kind: "base", relativePath: "user.lx",
            license: "CC-BY-4.0", attribution: "Dictionary authors") { _, _ in .init(formatVersion: 1, entryCount: 1) }
        #expect(try installation.importedResources() == [record])
        try FileManager.default.linkItem(at: original, to: root.appendingPathComponent("renamed.lx"))
        try installation.rebindUserImport(record, to: "renamed.lx")
        let rebound = try #require(installation.importedResources().first)
        #expect(rebound.license == "CC-BY-4.0")
        #expect(rebound.attribution == "Dictionary authors")
        var old = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        old.removeValue(forKey: "license")
        old.removeValue(forKey: "attribution")
        let decoded = try JSONDecoder().decode(DictionaryImportedResource.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded.license == "unknown")
        #expect(decoded.attribution == "unknown")
        #expect(decoded.receipt == record.receipt)
    }

    @Test func legacyExtensionDefaultSurvivesSelectionReplacementWithoutUndoingOptOut() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("domain.lx")
        try Data("legacy extension".utf8).write(to: source)
        let installation = DictionaryInstallation(root: root)
        let validate: @Sendable (URL, String) throws -> DictionaryImportValidation = { _, _ in
            DictionaryImportValidation(formatVersion: 1, entryCount: 1)
        }
        let first = try installation.importLegacyWithDiagnostics(sources: [(source, "extension")], willRegister: { _ in
            let registered = try installation.importedResources()
            #expect(registered.isEmpty)
        }, validate: validate)
        let domain = try #require(first.records.first)
        let duplicate = try installation.importLegacyWithDiagnostics(sources: [(source, "extension")], willRegister: { _ in
            Issue.record("A verified duplicate must not create first-registration intent")
        }, validate: validate)
        #expect(duplicate.records == [domain])
        #expect(duplicate.diagnostics.isEmpty)
        try installation.setSelection(.init())
        try installation.enableLegacyExtensionOnce(domain.id, sourceKey: "app-domain")
        #expect(try installation.selection().enabledExtensionIDs == [domain.id])
        try installation.setSelection(.init()) // Opt out before completion can be published.
        try DictionaryInstallation(root: root).enableLegacyExtensionOnce(domain.id, sourceKey: "app-domain")
        #expect(try installation.selection().enabledExtensionIDs.isEmpty)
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

    @Test(arguments: [true, false])
    func unusableOfficialBaseFallsThroughToRegisteredBase(_ migrated: Bool) throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let relative = "base/imported/alternate.lx"
        let alternate = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: alternate.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("alternate".utf8).write(to: alternate)
        let validate: @Sendable (URL, String) throws -> DictionaryImportValidation = { _, _ in
            .init(formatVersion: 1, entryCount: 2)
        }
        if migrated {
            _ = try installation.importLegacy(sources: [(alternate, "base")], validate: validate)
        } else {
            try installation.backfillUserImport(id: "alternate", kind: "base", relativePath: relative, validate: validate)
            try installation.setSelection(.init(selectedBaseID: "alternate"))
        }
        try installOfficialForTest(installation: installation, root: root)
        let official = try #require(try installation.active())
        let base = try #require(official.url(for: "official-base"))
        #expect(try installation.hostResources()?.base.url == base)
        try FileManager.default.removeItem(at: base)
        let fallback = try #require(try installation.hostResources())
        #expect(fallback.base.id == (migrated ? try installation.importedResources().last?.id : "alternate"))
        #expect(fallback.activeReleaseID == nil)
        #expect(fallback.manifest.isEmpty)
        #expect(fallback.supportsVersionedABI)
    }

    @Test(arguments: ["imports.json", "selection.json"], [false, true])
    func optionalMetadataFailureKeepsVerifiedOfficialBase(_ name: String, _ unreadableAsFile: Bool) throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try installOfficialForTest(installation: installation, root: root)
        let official = try #require(try installation.active())
        try installation.finalize(official) { _, _ in }
        let optional = root.appendingPathComponent(name)
        if unreadableAsFile {
            try FileManager.default.createDirectory(at: optional, withIntermediateDirectories: false)
        } else {
            try Data("{broken".utf8).write(to: optional)
        }
        let resources = try #require(try installation.hostResources())
        #expect(resources.base.url == official.url(for: "official-base"))
        #expect(resources.extensions.map(\.id) == ["official-domain"])
        #expect(resources.supportsVersionedABI)
    }

    @Test func officialBinPayloadsResolveByKindWithAndWithoutReceipts() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let stage = root.appendingPathComponent("staging/renamed")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        let lx = try Data(contentsOf: fixture.appendingPathComponent("../../../apple/macos/Tests/Fixtures/candidate-reload.lx"))
        var release = try manifest()
        let filenames = ["base": "base.bin", "extension": "extension.bin"]
        for index in release.resources.indices {
            var resource = release.resources[index]
            guard let name = filenames[resource.kind] else { continue }
            try FileManager.default.removeItem(at: stage.appendingPathComponent(resource.filename))
            try lx.write(to: stage.appendingPathComponent(name))
            resource.filename = name
            resource.url = resource.url.deletingLastPathComponent().appendingPathComponent(name)
            resource.sha256 = dictionarySHA256(lx)
            resource.byteLength = Int64(lx.count)
            release.resources[index] = resource
        }
        let installed = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: capabilities)
        try installation.activate(installed)
        func checkSelection(versioned: Bool) throws {
            let selected = try #require(try installation.hostResources())
            #expect(selected.supportsVersionedABI == versioned)
            #expect(selected.base.url.lastPathComponent == "base.bin")
            #expect(selected.extensions.map(\.url.lastPathComponent) == ["extension.bin"])
            #expect(selected.english?.id == "english")
        }
        try checkSelection(versioned: false)
        try installation.finalize(installed) { file, resource in
            if filenames[resource.kind] != nil {
                let actual = try Data(contentsOf: file)
                #expect(actual == lx)
            }
        }
        try checkSelection(versioned: true)
        let domain = try #require(installed.url(for: "official-domain"))
        try Data("bad".utf8).write(to: domain, options: .atomic)
        let damaged = try #require(try installation.hostResources())
        #expect(damaged.base.url.lastPathComponent == "base.bin")
        #expect(damaged.extensions.isEmpty)
    }

    @Test func officialPayloadSymlinkEscapesAreRejectedWithoutDroppingHealthyBase() throws {
        let files = FileManager.default

        let baseRoot = try temporaryRoot()
        let baseOutside = try temporaryRoot()
        defer { try? files.removeItem(at: baseRoot); try? files.removeItem(at: baseOutside) }
        let baseInstallation = DictionaryInstallation(root: baseRoot)
        try installOfficialForTest(installation: baseInstallation, root: baseRoot)
        let baseRelease = try #require(try baseInstallation.active())
        let base = try #require(baseRelease.url(for: "official-base"))
        try Data(contentsOf: base).write(to: baseOutside.appendingPathComponent(base.lastPathComponent))
        try files.removeItem(at: base.deletingLastPathComponent())
        try files.createSymbolicLink(at: base.deletingLastPathComponent(), withDestinationURL: baseOutside)
        #expect(try baseInstallation.hostResources() == nil)

        let extensionRoot = try temporaryRoot()
        let extensionOutside = try temporaryRoot()
        defer { try? files.removeItem(at: extensionRoot); try? files.removeItem(at: extensionOutside) }
        let extensionInstallation = DictionaryInstallation(root: extensionRoot)
        try installOfficialForTest(installation: extensionInstallation, root: extensionRoot)
        let extensionRelease = try #require(try extensionInstallation.active())
        let healthyBase = try #require(extensionRelease.url(for: "official-base"))
        let extensionFile = try #require(extensionRelease.url(for: "official-domain"))
        try Data(contentsOf: extensionFile).write(to: extensionOutside.appendingPathComponent(extensionFile.lastPathComponent))
        try files.removeItem(at: extensionFile.deletingLastPathComponent())
        try files.createSymbolicLink(at: extensionFile.deletingLastPathComponent(), withDestinationURL: extensionOutside)
        let resources = try #require(try extensionInstallation.hostResources())
        #expect(resources.base.url == healthyBase)
        #expect(resources.extensions.isEmpty)
    }

    @Test func replacedOfficialSidecarsAreOmittedOnlyWhenReceiptsExist() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        let stage = root.appendingPathComponent("staging/sidecars")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        var release = try manifest()
        for (kind, capability) in [("levels", "lexical_tables"), ("emoji_search", "emoji")] {
            let source = try #require(release.resources.first { $0.kind == "emoji" })
            var sidecar = source
            sidecar.id = kind.replacingOccurrences(of: "_", with: "-")
            sidecar.kind = kind
            sidecar.filename = "\(sidecar.id).tsv"
            try FileManager.default.copyItem(at: stage.appendingPathComponent(source.filename), to: stage.appendingPathComponent(sidecar.filename))
            release.resources.append(sidecar)
            release.defaultResourceIDs.append(sidecar.id)
            release.capabilities[capability] = 1
        }
        let official = try installation.prepare(stage: stage, release: release, resourceIDs: Set(release.resources.map(\.id)), capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(official) { _, _ in }
        try installation.activate(official)
        func paths(_ resources: DictionaryHostResources) -> [URL] {
            ([resources.english, resources.emoji, resources.emojiSearch, resources.levels].compactMap { $0 } + resources.auxiliary).map(\.url)
        }
        let verified = paths(try #require(try installation.hostResources()))
        #expect(verified.count == 5)
        for file in verified {
            // Same bytes and length, different file identity after replacement.
            try Data(contentsOf: file).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: file.path)
        }
        let replaced = try #require(try installation.hostResources())
        #expect(paths(replaced).isEmpty)
        #expect(replaced.base.id == "official-base")
        #expect(replaced.supportsVersionedABI)
        try FileManager.default.removeItem(at: root.appendingPathComponent("receipts.json"))
        let preReceipt = try #require(try installation.hostResources())
        #expect(paths(preReceipt) == verified)
        #expect(!preReceipt.supportsVersionedABI)
    }

    @Test func partialReceiptsDoNotDisableBaseVerification() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try installOfficialForTest(installation: installation, root: root)
        let official = try #require(try installation.active())
        try installation.finalize(official) { _, _ in }
        let index = root.appendingPathComponent("receipts.json")
        var receipts = try JSONDecoder().decode([String: DictionaryVerificationReceipt].self, from: Data(contentsOf: index))
        receipts.removeValue(forKey: "\(official.release.releaseID)/official-domain")
        try JSONEncoder().encode(receipts).write(to: index)
        let partial = try #require(try installation.hostResources())
        #expect(partial.supportsVersionedABI)
        #expect(partial.extensions.isEmpty)
        #expect(try installation.backfillReceipts { _, _ in }.isEmpty)
        #expect(try installation.hostResources()?.extensions.map(\.id) == ["official-domain"])
        try JSONEncoder().encode(receipts).write(to: index)
        let diagnostics = try installation.backfillReceipts { _, resource in
            if resource.kind == "extension" { throw DictionaryDistributionError.invalid("native validation failed") }
        }
        #expect(diagnostics.count == 1)
        #expect(try installation.hostResources()?.extensions.isEmpty == true)
        let base = try #require(official.url(for: "official-base"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: base.path)
        #expect(try installation.hostResources() == nil)
    }

    @Test func unchangedReceiptBackfillDoesNotReadVerifiedBaseOrRewriteIndex() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try installOfficialForTest(installation: installation, root: root)
        let official = try #require(try installation.active())
        let base = try #require(official.url(for: "official-base"))
        let optional = try #require(official.url(for: "official-domain"))
        let index = root.appendingPathComponent("receipts.json")
        let extensionPayload = try Data(contentsOf: optional)
        try FileManager.default.removeItem(at: optional)
        let first = try installation.backfillReceipts { _, _ in }
        #expect(first.count == 1)
        #expect(try installation.needsReceiptBackfill(official))
        let names: Set<URLResourceKey> = [.fileResourceIdentifierKey, .contentModificationDateKey]
        let before = try index.resourceValues(forKeys: names)
        let receiptBytes = try Data(contentsOf: index)

        // chmod leaves the receipt's mtime and length unchanged but disallows opening the base.
        let permissions = try FileManager.default.attributesOfItem(atPath: base.path)[.posixPermissions]
        let originalMode = try #require(permissions)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: base.path)
        if !FileManager.default.isReadableFile(atPath: base.path) {
            #expect(throws: (any Error).self) { try dictionarySHA256(file: base) }
        }
        let second = try installation.backfillReceipts { _, _ in Issue.record("Unexpected native revalidation") }
        try FileManager.default.setAttributes([.posixPermissions: originalMode], ofItemAtPath: base.path)
        let after = try URL(fileURLWithPath: index.path).resourceValues(forKeys: names)
        #expect(second == first)
        #expect(before.contentModificationDate == after.contentModificationDate)
        #expect((before.fileResourceIdentifier as? NSObject) == (after.fileResourceIdentifier as? NSObject))
        #expect(try Data(contentsOf: index) == receiptBytes)

        try extensionPayload.write(to: optional)
        #expect(try installation.backfillReceipts { _, _ in }.isEmpty)
        #expect(try !installation.needsReceiptBackfill(official))
    }

    @Test func malformedOptionalReceiptDoesNotRejectVerifiedBase() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try installOfficialForTest(installation: installation, root: root)
        let official = try #require(try installation.active())
        try installation.finalize(official) { _, _ in }
        let index = root.appendingPathComponent("receipts.json")
        var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: [String: Any]])
        let extensionKey = "\(official.release.releaseID)/official-domain"
        try #require(entries[extensionKey]?.removeValue(forKey: "file_identity") != nil)
        try JSONSerialization.data(withJSONObject: entries).write(to: index)

        let selection = try #require(try installation.hostResources())
        #expect(selection.base.url == official.url(for: "official-base"))
        #expect(selection.supportsVersionedABI)
        #expect(selection.extensions.isEmpty)
        #expect(selection.receipts.contains { $0.resourceID == "official-base" })
        #expect(!selection.receipts.contains { $0.resourceID == "official-domain" })
        let diagnostics = try installation.backfillReceipts { _, _ in }
        #expect(diagnostics.contains { $0.contains("official-domain") })
        #expect(try installation.hostResources()?.extensions.isEmpty == true)
    }

    @Test func onlyAbsentReceiptIndexAllowsLegacyOfficialBase() throws {
        let root = try temporaryRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let installation = DictionaryInstallation(root: root)
        try installOfficialForTest(installation: installation, root: root)
        let official = try #require(try installation.active())
        let index = root.appendingPathComponent("receipts.json")
        #expect(try installation.hostResources()?.supportsVersionedABI == false)
        try installation.finalize(official) { _, _ in }
        var entries = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: [String: Any]])
        let baseKey = "\(official.release.releaseID)/official-base"
        try #require(entries[baseKey]?.removeValue(forKey: "file_identity") != nil)
        try JSONSerialization.data(withJSONObject: entries).write(to: index)
        #expect(try installation.hostResources() == nil)
        #expect(throws: (any Error).self) { try installation.backfillReceipts { _, _ in } }
        for invalidIndex in ["{}", "[]", "not JSON"] {
            try Data(invalidIndex.utf8).write(to: index)
            #expect(try installation.hostResources() == nil)
        }
    }

    private func installOfficialForTest(installation: DictionaryInstallation, root: URL) throws {
        let stage = root.appendingPathComponent("staging/official")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("release"), to: stage)
        try installation.activate(installation.prepare(stage: stage, release: try manifest(), resourceIDs: Set(manifest().resources.map(\.id)), capabilities: capabilities))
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
