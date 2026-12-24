import Foundation
import Testing
@testable import LingxiDictionaryStorage

private let distributionFixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../../distribution/fixtures").standardizedFileURL
private let releaseFiles = distributionFixtures.appendingPathComponent("synthetic-v3/release")
private let tables: Set<String> = ["builtin-strokes", "wanxiang", "moqi"]
private let capabilities = DictionaryCatalog.supportedCapabilities.merging(["wubi86": 1]) { _, new in new }

private struct ScopeCase: Decodable {
    struct Manifest: Decodable {
        struct Resource: Decodable { let id: String; let kind: String; let dependencies: [String] }
        let default_resource_ids: [String]
        let resources: [Resource]
    }
    let name: String
    let manifest: Manifest
    let wanted: [String]
    let required: [String]
    let optional: [String]
    let expected: [String]
}

/// `synthetic-v3` publishes no optional extension or Wubi table, so tests that need one add a copy of its domain lexicon.
private func release(id: String? = nil, extraExtension: Bool = false, wubi: Bool = false,
                     tablesNeedExtraExtension: Bool = false) throws -> DictionaryRelease {
    var release = try DictionaryRelease.decodeManifest(Data(contentsOf: releaseFiles.appendingPathComponent("manifest.json")))
    if extraExtension {
        var extra = try #require(release.resources.first { $0.id == "official-domain" })
        extra.id = "extra-domain"
        extra.filename = "extra.lx"
        release.resources.append(extra)
    }
    if wubi {
        var table = try #require(release.resources.first { $0.id == "official-domain" })
        table.id = "official-wubi86"
        table.kind = "wubi86"
        table.filename = "wubi86.lx"
        release.resources.append(table)
        release.capabilities["wubi86"] = 1
    }
    if tablesNeedExtraExtension {
        for index in release.resources.indices where ["wanxiang", "moqi"].contains(release.resources[index].id) {
            release.resources[index].dependencies.append("extra-domain")
        }
    }
    if let id {
        release.releaseID = id
        for index in release.resources.indices { release.resources[index].version = id }
    }
    return release
}

private struct Sandbox {
    let root: URL
    let installation: DictionaryInstallation
    var wantedFile: URL { root.appendingPathComponent("optional-resources.json") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        installation = DictionaryInstallation(root: root)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func stage(_ release: DictionaryRelease, files ids: Set<String>) throws -> URL {
        let stage = root.appendingPathComponent("staging/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        for resource in release.resources where ids.contains(resource.id) {
            let source = ["extra-domain", "official-wubi86"].contains(resource.id) ? "domain.lx" : resource.filename
            try FileManager.default.copyItem(at: releaseFiles.appendingPathComponent(source),
                                             to: stage.appendingPathComponent(resource.filename))
        }
        return stage
    }

    @discardableResult
    func install(_ release: DictionaryRelease, _ ids: Set<String>) throws -> InstalledDictionaryRelease {
        let installed = try installation.prepare(stage: stage(release, files: ids), release: release, resourceIDs: ids,
                                                 capabilities: capabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        return installed
    }

    func file(_ id: String) throws -> URL {
        try #require(installation.active()?.url(for: id))
    }

    func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    func complete() throws -> Bool {
        let active = try #require(try installation.active())
        return installation.isComplete(active, expecting: active.release.expectedResourceIDs(wanted: try installation.wantedResourceIDs()))
    }
}

private func ids(_ release: DictionaryRelease) -> Set<String> { Set(release.resources.map(\.id)) }

@Suite("Dictionary resource scope")
struct DictionaryResourceScopeTests {
    @Test func scopeMatchesSharedCases() throws {
        let cases = try JSONDecoder().decode([ScopeCase].self,
            from: Data(contentsOf: distributionFixtures.appendingPathComponent("resource-scope/cases.json")))
        #expect(cases.count == 7)
        for item in cases {
            let release = DictionaryRelease(schemaVersion: 1, releaseID: "2026.12.22.1", toolRevision: "", sourceRevision: "",
                capabilities: [:], defaultResourceIDs: item.manifest.default_resource_ids,
                resources: item.manifest.resources.map {
                    DictionaryResource(id: $0.id, kind: $0.kind, version: "2026.12.22.1", formatVersion: 1,
                        url: URL(string: "https://example.invalid/\($0.id)")!, filename: $0.id, byteLength: 1,
                        sha256: "", dependencies: $0.dependencies, license: "test")
                })
            #expect(release.requiredResourceIDs.sorted() == item.required, "\(item.name)")
            #expect(release.optionalResources.map(\.id).sorted() == item.optional, "\(item.name)")
            #expect(release.expectedResourceIDs(wanted: Set(item.wanted)).sorted() == item.expected, "\(item.name)")
        }
    }

    @Test(arguments: [true, false])
    func missingWantedFileAdoptsVerifiedInstalledOptionals(hasReceipts: Bool) throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, ids(release))
        if !hasReceipts { try FileManager.default.removeItem(at: sandbox.root.appendingPathComponent("receipts.json")) }
        #expect(try sandbox.installation.wantedResourceIDs() == tables)
        try Data("corrupt".utf8).write(to: sandbox.file("moqi"))
        #expect(try sandbox.installation.wantedResourceIDs() == ["builtin-strokes", "wanxiang"])
        try FileManager.default.removeItem(at: sandbox.file("wanxiang"))
        #expect(try sandbox.installation.wantedResourceIDs() == ["builtin-strokes"])
        _ = try sandbox.installation.hostResources()
        #expect(!sandbox.exists(sandbox.wantedFile))
    }

    @Test func malformedWantedFileIsRebuiltWithoutLosingBase() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, release.expectedResourceIDs(wanted: ["moqi"]))
        let broken = Data("not JSON".utf8)
        try broken.write(to: sandbox.wantedFile)
        #expect(try sandbox.installation.wantedResourceIDs() == ["moqi"])
        let host = try #require(try sandbox.installation.hostResources())
        #expect(host.base.id == "official-base")
        #expect(host.auxiliary.map(\.id) == ["moqi"])
        #expect(try Data(contentsOf: sandbox.wantedFile) == broken)
        try sandbox.installation.recordWantedResourceIDs(["wanxiang"])
        #expect(try sandbox.installation.wantedResourceIDs() == ["moqi", "wanxiang"])
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: sandbox.wantedFile)) as? [String: Any])
        #expect(written["schema_version"] as? Int == 1)
        #expect(written["resource_ids"] as? [String] == ["moqi", "wanxiang"])
    }

    @Test func unknownWantedSchemaIsNotOverwritten() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, ids(release))
        let future = Data(#"{"schema_version":2,"tables":{"moqi":true}}"#.utf8)
        try future.write(to: sandbox.wantedFile)
        #expect(throws: (any Error).self) { try sandbox.installation.wantedResourceIDs() }
        #expect(throws: (any Error).self) { try sandbox.installation.recordWantedResourceIDs(["moqi"]) }
        #expect(throws: (any Error).self) { try sandbox.installation.removeOptionalResource("moqi") }
        let host = try #require(try sandbox.installation.hostResources())
        #expect(host.base.id == "official-base")
        #expect(host.extensions.map(\.id) == ["official-domain"])
        #expect(host.auxiliary.isEmpty)
        #expect(!host.diagnostics.isEmpty)
        let active = try #require(try sandbox.installation.active())
        #expect(Set(active.expectedResources.map(\.id)) == release.requiredResourceIDs)
        #expect(sandbox.exists(try sandbox.file("moqi")))
        #expect(try Data(contentsOf: sandbox.wantedFile) == future)
    }

    @Test func releaseWithoutOptionalFilesIsComplete() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, release.requiredResourceIDs)
        #expect(try sandbox.installation.wantedResourceIDs().isEmpty)
        #expect(try sandbox.complete())
        let active = try #require(try sandbox.installation.active())
        #expect(Set(active.expectedResources.map(\.id)) == release.requiredResourceIDs)
        #expect(try !sandbox.installation.needsReceiptBackfill(active))
        #expect(try sandbox.installation.backfillReceipts { _, _ in }.isEmpty)
        try sandbox.installation.preflight(active) { _ in }
        #expect(try #require(try sandbox.installation.hostResources()).diagnostics.isEmpty)
        try sandbox.installation.recordWantedResourceIDs(["moqi"])
        #expect(try !sandbox.complete())
    }

    @Test func sameReleaseAddsOnlyTheMissingTable() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, release.requiredResourceIDs)
        let added = try sandbox.installation.prepare(stage: sandbox.stage(release, files: ["moqi"]), release: release,
            resourceIDs: release.expectedResourceIDs(wanted: ["moqi"]), capabilities: DictionaryCatalog.supportedCapabilities)
        #expect(added.hasStagedRepairs)
        try sandbox.installation.finalize(added) { _, _ in }
        #expect(sandbox.exists(try sandbox.file("moqi")))
        #expect(try sandbox.installation.receipts()["moqi"] != nil)
        try sandbox.installation.recordWantedResourceIDs(["moqi"])
        #expect(try sandbox.complete())
    }

    @Test func inactivePublishedReleaseTakesOnlyVerifiedCopies() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        func prepare(_ ids: Set<String>, files: Set<String>) throws -> InstalledDictionaryRelease {
            try sandbox.installation.prepare(stage: sandbox.stage(release, files: files), release: release,
                resourceIDs: ids, capabilities: DictionaryCatalog.supportedCapabilities)
        }
        _ = try prepare(release.requiredResourceIDs, files: release.requiredResourceIDs)
        let expected = release.expectedResourceIDs(wanted: ["moqi"])
        let added = try prepare(expected, files: ["moqi"])
        #expect(!added.hasStagedRepairs)
        let moqi = try #require(added.url(for: "moqi"))
        #expect(sandbox.exists(moqi))
        try sandbox.installation.finalize(added) { _, _ in }
        // A file that is present but wrong is damage, and only a verified copy replaces it.
        let original = try Data(contentsOf: moqi)
        try Data("corrupt".utf8).write(to: moqi)
        #expect(throws: (any Error).self) { try prepare(expected, files: []) }
        #expect(try Data(contentsOf: moqi) == Data("corrupt".utf8))
        _ = try prepare(expected, files: ["moqi"])
        #expect(try Data(contentsOf: moqi) == original)
    }

    @Test func prepareRejectsAnIncompleteSelection() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        for selection in [
            release.requiredResourceIDs.subtracting(["official-base"]),
            release.requiredResourceIDs.union(["moqi"]).subtracting(["moqi-notice"]),
            release.requiredResourceIDs.union(["not-in-manifest"]),
        ] {
            #expect(throws: (any Error).self) {
                try sandbox.installation.prepare(stage: sandbox.stage(release, files: ids(release)), release: release,
                    resourceIDs: selection, capabilities: DictionaryCatalog.supportedCapabilities)
            }
        }
        #expect(!sandbox.exists(sandbox.root.appendingPathComponent("releases")))
    }

    @Test func removingOptionalKeepsSharedDependencies() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release(extraExtension: true, tablesNeedExtraExtension: true)
        try sandbox.install(release, release.expectedResourceIDs(wanted: ["wanxiang", "moqi"]))
        // Written directly: deriving from disk would also adopt extra-domain as wanted in its own right.
        try Data(#"{"schema_version":1,"resource_ids":["dropped-table","moqi","wanxiang"]}"#.utf8).write(to: sandbox.wantedFile)
        let wanxiang = try sandbox.file("wanxiang"), moqi = try sandbox.file("moqi"), extra = try sandbox.file("extra-domain")

        for id in ["official-base", "moqi-metadata", "moqi-notice", "not-in-manifest"] {
            #expect(throws: (any Error).self) { try sandbox.installation.removeOptionalResource(id) }
        }
        try sandbox.installation.removeOptionalResource("wanxiang")
        #expect(!sandbox.exists(wanxiang))
        #expect(sandbox.exists(moqi))
        #expect(sandbox.exists(extra))
        #expect(try sandbox.installation.receipts()["wanxiang"] == nil)
        #expect(try sandbox.installation.receipts()["extra-domain"] != nil)
        #expect(try sandbox.installation.wantedResourceIDs() == ["moqi", "dropped-table"])
        #expect(try sandbox.complete())

        try sandbox.installation.removeOptionalResource("moqi")
        #expect(!sandbox.exists(moqi))
        #expect(!sandbox.exists(extra))
        #expect(try sandbox.installation.receipts()["extra-domain"] == nil)
        #expect(try sandbox.installation.wantedResourceIDs() == ["dropped-table"])
        #expect(try sandbox.complete())
    }

    @Test func interruptedRemovalCanBeRetried() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, ids(release))
        // The list was written, then the process stopped before the receipt and file were deleted.
        try Data(#"{"schema_version":1,"resource_ids":["wanxiang"]}"#.utf8).write(to: sandbox.wantedFile)
        let moqi = try sandbox.file("moqi")
        #expect(sandbox.exists(moqi))
        #expect(try #require(try sandbox.installation.hostResources()).auxiliary.map(\.id) == ["wanxiang"])
        #expect(try sandbox.complete())
        try sandbox.installation.removeOptionalResource("moqi")
        #expect(!sandbox.exists(moqi))
        #expect(try sandbox.installation.receipts()["moqi"] == nil)
        try sandbox.installation.removeOptionalResource("moqi")
        #expect(try sandbox.installation.wantedResourceIDs() == ["wanxiang"])
    }

    @Test func rollbackAllowsMissingWantedOptional() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let old = try release(), new = try release(id: "2026.12.22.4")
        try sandbox.install(old, old.requiredResourceIDs)
        try sandbox.install(new, new.expectedResourceIDs(wanted: ["moqi"]))
        try sandbox.installation.recordWantedResourceIDs(["moqi"])

        let target = try sandbox.installation.rollback(validateResource: { _, _, _ in }) { installed in
            #expect(Set(installed.expectedResources.map(\.id)) == old.requiredResourceIDs)
        }
        #expect(target.release.releaseID == old.releaseID)
        #expect(try sandbox.installation.activeReleaseID() == old.releaseID)
        #expect(try sandbox.installation.wantedResourceIDs() == ["moqi"])
        let host = try #require(try sandbox.installation.hostResources())
        #expect(host.base.id == "official-base")
        #expect(host.auxiliary.isEmpty)
        let active = try #require(try sandbox.installation.active())
        #expect(try !sandbox.installation.needsReceiptBackfill(active))
        _ = try sandbox.installation.backfillReceipts { _, _ in }
        #expect(try !sandbox.complete())
    }

    @Test(arguments: ["official-base", "moqi"])
    func rollbackStillRejectsDamagedResources(damaged: String) throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let old = try release(), new = try release(id: "2026.12.22.4")
        let installedOld = try sandbox.install(old, old.expectedResourceIDs(wanted: ["moqi"]))
        try sandbox.install(new, new.expectedResourceIDs(wanted: ["moqi"]))
        try sandbox.installation.recordWantedResourceIDs(["moqi"])
        let file = try #require(installedOld.url(for: damaged))
        // A required file may not be absent; a wanted table that is present may not be corrupt.
        if damaged == "official-base" { try FileManager.default.removeItem(at: file) }
        else { try Data("corrupt".utf8).write(to: file) }
        #expect(throws: (any Error).self) {
            try sandbox.installation.rollback(validateResource: { _, _, _ in }, validateRelease: { _ in })
        }
        #expect(try sandbox.installation.activeReleaseID() == new.releaseID)
    }

    @Test func switchingReleasesRecordsTheInstalledOptionals() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let old = try release(), new = try release(id: "2026.12.22.4")
        try sandbox.install(old, ids(old))
        #expect(!sandbox.exists(sandbox.wantedFile))
        try sandbox.install(new, new.requiredResourceIDs)
        #expect(try sandbox.installation.wantedResourceIDs() == tables)
        #expect(try !sandbox.complete())
    }

    @Test func undownloadedWubiIsDistinguishedFromDamage() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release(wubi: true)
        try sandbox.install(release, release.requiredResourceIDs)
        let host = try #require(try sandbox.installation.hostResources(capabilities: capabilities))
        #expect(host.wubi86 == nil)
        #expect(host.wubi86NotDownloaded)
        #expect(host.diagnostics.isEmpty)

        try sandbox.install(release, release.expectedResourceIDs(wanted: ["official-wubi86"]))
        try sandbox.installation.recordWantedResourceIDs(["official-wubi86"])
        try FileManager.default.removeItem(at: try sandbox.file("official-wubi86"))
        let damaged = try #require(try sandbox.installation.hostResources(capabilities: capabilities))
        #expect(damaged.wubi86 == nil)
        #expect(!damaged.wubi86NotDownloaded)
    }

    @Test func undownloadedExtensionIsNotDiagnosed() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release(extraExtension: true)
        try sandbox.install(release, release.requiredResourceIDs)
        let host = try #require(try sandbox.installation.hostResources())
        #expect(host.diagnostics.isEmpty)
        #expect(host.extensions.map(\.id) == ["official-domain"])
        #expect(host.undownloadedExtensions.map(\.id) == ["extra-domain"])
        #expect(host.undownloadedExtensions.first?.url == (try sandbox.file("extra-domain")))

        // Downloaded and then lost is damage, not "not downloaded".
        try sandbox.install(release, release.expectedResourceIDs(wanted: ["extra-domain"]))
        try sandbox.installation.recordWantedResourceIDs(["extra-domain"])
        try FileManager.default.removeItem(at: try sandbox.file("extra-domain"))
        let damaged = try #require(try sandbox.installation.hostResources())
        #expect(damaged.undownloadedExtensions.isEmpty)
        #expect(damaged.diagnostics.contains { $0.contains("extra-domain") })
    }

    @Test func rollbackTargetWithoutWantedOptionalsIsNotDamaged() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let old = try release(extraExtension: true, wubi: true)
        let new = try release(id: "2026.12.22.4", extraExtension: true, wubi: true)
        let wanted: Set<String> = ["extra-domain", "moqi", "official-wubi86"]
        try sandbox.install(old, old.requiredResourceIDs)
        try sandbox.install(new, new.expectedResourceIDs(wanted: wanted))
        try sandbox.installation.recordWantedResourceIDs(wanted)

        try sandbox.installation.rollback(capabilities: capabilities, validateResource: { _, _, _ in }) { _ in }
        #expect(try sandbox.installation.activeReleaseID() == old.releaseID)
        let host = try #require(try sandbox.installation.hostResources(capabilities: capabilities))
        #expect(host.base.id == "official-base")
        #expect(host.diagnostics.isEmpty)
        #expect(host.auxiliary.isEmpty)
        #expect(host.undownloadedExtensions.map(\.id) == ["extra-domain"])
        #expect(host.wubi86 == nil)
        #expect(host.wubi86NotDownloaded)
        #expect(try sandbox.installation.wantedResourceIDs() == wanted)
    }

    enum WantedDamage: CaseIterable { case deletedAfterInstall, malformedReceipt, danglingLink }

    @Test(arguments: WantedDamage.allCases)
    func missingWantedOptionalWithEvidenceIsDamaged(damage: WantedDamage) throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release(extraExtension: true, wubi: true)
        let wanted: Set<String> = ["extra-domain", "moqi", "official-wubi86"]
        try sandbox.install(release, damage == .deletedAfterInstall
            ? release.expectedResourceIDs(wanted: wanted) : release.requiredResourceIDs)
        try sandbox.installation.recordWantedResourceIDs(wanted)

        switch damage {
        case .deletedAfterInstall:
            for id in wanted { try FileManager.default.removeItem(at: try sandbox.file(id)) }
        case .malformedReceipt:
            let index = sandbox.root.appendingPathComponent("receipts.json")
            var entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
            for id in wanted { entries["\(release.releaseID)/\(id)"] = [String: String]() }
            try JSONSerialization.data(withJSONObject: entries).write(to: index)
        case .danglingLink:
            for id in wanted {
                let file = try sandbox.file(id)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(at: file, withDestinationURL: sandbox.root.appendingPathComponent("nowhere"))
            }
        }

        let host = try #require(try sandbox.installation.hostResources(capabilities: capabilities))
        #expect(host.diagnostics.contains { $0.hasPrefix("extra-domain:") })
        #expect(host.diagnostics.contains { $0.hasPrefix("moqi:") })
        #expect(host.undownloadedExtensions.isEmpty)
        #expect(host.wubi86 == nil)
        #expect(!host.wubi86NotDownloaded)
    }

    @Test func inactivePublishedReleaseRefusesALinkedParent() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let outside = try Sandbox(); defer { outside.remove() }
        let release = try release()
        func prepare(_ ids: Set<String>, files: Set<String>) throws -> InstalledDictionaryRelease {
            try sandbox.installation.prepare(stage: sandbox.stage(release, files: files), release: release,
                resourceIDs: ids, capabilities: DictionaryCatalog.supportedCapabilities)
        }
        _ = try prepare(release.requiredResourceIDs, files: release.requiredResourceIDs)
        let linked = sandbox.root.appendingPathComponent("auxiliary/official")
        try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: outside.root)

        #expect(throws: (any Error).self) { try prepare(release.expectedResourceIDs(wanted: ["moqi"]), files: ["moqi"]) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.root.path).isEmpty)
    }

    @Test func removalInterruptedAfterReceiptsCanBeRepeated() throws {
        let sandbox = try Sandbox(); defer { sandbox.remove() }
        let release = try release()
        try sandbox.install(release, ids(release))
        // The list and receipts were updated, then the process stopped before the file was deleted.
        try Data(#"{"schema_version":1,"resource_ids":["wanxiang"]}"#.utf8).write(to: sandbox.wantedFile)
        let index = sandbox.root.appendingPathComponent("receipts.json")
        var entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [String: Any])
        #expect(entries.removeValue(forKey: "\(release.releaseID)/moqi") != nil)
        try JSONSerialization.data(withJSONObject: entries).write(to: index)
        let moqi = try sandbox.file("moqi")

        try sandbox.installation.removeOptionalResource("moqi")
        #expect(!sandbox.exists(moqi))
        #expect(try sandbox.installation.receipts()["moqi"] == nil)
        #expect(try sandbox.installation.wantedResourceIDs() == ["wanxiang"])
        #expect(try sandbox.complete())
        #expect(try #require(try sandbox.installation.hostResources()).diagnostics.isEmpty)
    }
}
