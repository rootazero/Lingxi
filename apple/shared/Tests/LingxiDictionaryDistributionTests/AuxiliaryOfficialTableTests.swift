import Foundation
import Testing
@testable import LingxiDictionaryDistribution
@testable import LingxiDictionaryStorage

/// What the settings pages can show about official tables from the files already on this device.
@Suite("官方辅助码表信息")
struct AuxiliaryOfficialTableTests {
    /// The required set of synthetic-v3 plus `optional`, installed without a network.
    private func install(optional: Set<String> = []) throws
        -> (directory: URL, installed: InstalledDictionaryRelease, library: AuxiliaryTableLibrary) {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let root = directory.appendingPathComponent("dict")
        let stage = root.appendingPathComponent("staging/seed")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v3/release").standardizedFileURL
        try FileManager.default.copyItem(at: source, to: stage)
        let release = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        let installation = DictionaryInstallation(root: root)
        let installed = try installation.prepare(stage: stage, release: release,
                                                 resourceIDs: release.expectedResourceIDs(wanted: optional),
                                                 capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        return (directory, installed, .configured(directory: directory))
    }

    private func file(_ id: String, _ installed: InstalledDictionaryRelease) throws -> URL {
        installed.url(resource: try #require(installed.release.resources.first { $0.id == id }))
    }

    @Test func metadataAndLicensesAreReadableBeforeTheDownload() throws {
        let (directory, installed, library) = try install()
        defer { try? FileManager.default.removeItem(at: directory) }

        let tables = library.officialTables()

        #expect(tables.map(\.reference.id) == ["builtin-strokes", "wanxiang", "moqi"])
        #expect(tables.allSatisfy { $0.reference.origin == .official && !$0.isInstalled && $0.metadataProblem == nil })
        let moqi = try #require(tables.last)
        #expect(moqi.manifest?.displayName == "墨奇辅助码")
        #expect(moqi.manifest?.recordCounts.usable == 1)
        #expect(moqi.licenseURLs == [try file("moqi-notice", installed)])
        #expect(try tables.first?.licenseURLs == [file("strokes-notice", installed), file("strokes-license", installed)])
    }

    @Test func theDownloadChangesOnlyWhetherTheTableIsInstalled() throws {
        let (before, _, library) = try install()
        let (after, _, downloaded) = try install(optional: ["moqi"])
        defer { for directory in [before, after] { try? FileManager.default.removeItem(at: directory) } }
        let old = library.officialTables(), new = downloaded.officialTables()
        #expect(new.map(\.manifest) == old.map(\.manifest))
        #expect(new.map(\.isInstalled) == [false, false, true])
    }

    @Test func aDamagedTableIsNotInstalledButKeepsItsName() throws {
        let (directory, installed, library) = try install(optional: ["moqi"])
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("changed".utf8).write(to: file("moqi", installed))
        let moqi = try #require(library.officialTables().last)
        #expect(!moqi.isInstalled)
        #expect(moqi.manifest?.displayName == "墨奇辅助码")
    }

    @Test(arguments: ["missing", "changed"])
    func untrustedMetadataIsReportedInsteadOfShown(mode: String) throws {
        let (directory, installed, library) = try install()
        defer { try? FileManager.default.removeItem(at: directory) }
        let metadata = try file("moqi-metadata", installed)
        if mode == "missing" { try FileManager.default.removeItem(at: metadata) }
        else {
            // Still valid JSON with the same length: only the release digest can tell.
            let text = try String(contentsOf: metadata, encoding: .utf8)
            try Data(text.replacingOccurrences(of: "\"usable\": 1", with: "\"usable\": 9").utf8).write(to: metadata)
        }
        let tables = library.officialTables()
        #expect(tables.count == 3)
        let moqi = try #require(tables.last)
        #expect(moqi.manifest == nil)
        #expect(moqi.metadataProblem?.isEmpty == false)
        #expect(tables.dropLast().allSatisfy { $0.manifest != nil })
    }

    @Test func aChangedLicenseIsNotOffered() throws {
        let (directory, installed, library) = try install()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("changed".utf8).write(to: file("strokes-notice", installed))
        #expect(try library.officialTables().first?.licenseURLs == [file("strokes-license", installed)])
    }

    @Test func nothingIsListedWithoutAnActiveRelease() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(AuxiliaryTableLibrary.configured(directory: directory).officialTables().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
