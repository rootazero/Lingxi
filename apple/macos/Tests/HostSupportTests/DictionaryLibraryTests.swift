import XCTest
import LingxiDictionaryStorage
@testable import HostSupport

final class DictionaryLibraryTests: XCTestCase {
    private static let validateFixture: @Sendable (URL, String) throws -> DictionaryImportValidation = { _, _ in
        DictionaryImportValidation(formatVersion: 1, entryCount: 1)
    }
    func testRejectsLinkedImportParentBeforePreparingDirectories() throws {
        let files = FileManager.default
        let sandbox = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: sandbox) }
        let root = sandbox.appendingPathComponent("dict")
        let outside = sandbox.appendingPathComponent("outside")
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: root.appendingPathComponent("extensions"), withDestinationURL: outside)
        let registry = root.appendingPathComponent("imports.json")
        let original = Data("[]\n".utf8)
        try original.write(to: registry)
        let source = sandbox.appendingPathComponent("custom.lx")
        try Data([1]).write(to: source)
        let library = DictionaryLibrary(root: root)
        XCTAssertThrowsError(try library.importExtension(from: source, validate: Self.validateFixture))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: outside.path), [])
        XCTAssertEqual(try Data(contentsOf: registry), original)
        XCTAssertFalse(files.fileExists(atPath: root.appendingPathComponent("base").path))
    }

    func testKeepsOneSelectedBaseAndAllowsMultipleEnabledExtensions() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictionaryLibraryTests-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let base = source.appendingPathComponent("base.lx")
        let extensionOne = source.appendingPathComponent("tone.lx")
        let extensionTwo = source.appendingPathComponent("names.lx")
        try Data([1, 2, 3]).write(to: base)
        try Data([4, 5, 6]).write(to: extensionOne)
        try Data([7, 8, 9]).write(to: extensionTwo)

        let library = DictionaryLibrary(root: root.appendingPathComponent("library", isDirectory: true))
        let baseSnapshot = try library.importBase(from: base, validate: Self.validateFixture)
        XCTAssertEqual(baseSnapshot.base.count, 1)
        XCTAssertEqual(baseSnapshot.activeBaseID, baseSnapshot.base[0].id)

        _ = try library.importExtension(from: extensionOne, validate: Self.validateFixture)
        _ = try library.importExtension(from: extensionTwo, validate: Self.validateFixture)
        let extensions = try library.snapshot()
        XCTAssertEqual(extensions.extensions.count, 2)
        for item in extensions.extensions {
            _ = try library.setExtensionEnabled(item.id, enabled: true)
        }

        let active = try library.snapshot()
        XCTAssertEqual(active.enabledExtensionIDs, Set(active.extensions.map(\.id)))
        let paths = try library.paths()
        XCTAssertEqual(paths.extensions.count, 2)
        XCTAssertFalse(paths.baseIsBundled)
    }

    func testBundledSeedIsTheFallbackBaseAndCanBeReplacedByImport() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictionaryLibrarySeedTests-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let seed = source.appendingPathComponent("seed.lx")
        let imported = source.appendingPathComponent("custom.lx")
        try Data([1]).write(to: seed)
        try Data([2]).write(to: imported)

        let library = DictionaryLibrary(root: root.appendingPathComponent("library", isDirectory: true))
        let fallback = try library.snapshot(bundledSeed: seed)
        XCTAssertEqual(fallback.base.count, 1)
        XCTAssertEqual(fallback.activeBaseID, "bundled-seed")
        XCTAssertTrue(try library.paths(bundledSeed: seed).baseIsBundled)

        let selected = try library.importBase(from: imported, bundledSeed: seed, validate: Self.validateFixture)
        XCTAssertEqual(selected.base.count, 2)
        XCTAssertEqual(selected.activeBaseID, "bundled-seed")
        XCTAssertTrue(try library.paths(bundledSeed: seed).baseIsBundled)

        let switched = try library.selectBase(
            selected.base.first(where: { $0.id != "bundled-seed" })!.id,
            bundledSeed: seed
        )
        XCTAssertFalse(switched.base.first(where: { $0.id == switched.activeBaseID })?.isBundled == true)
        XCTAssertFalse(try library.paths(bundledSeed: seed).baseIsBundled)

        let replacement = source.appendingPathComponent("replacement.lx")
        try Data([3]).write(to: replacement)
        let replaced = try library.importBase(from: replacement, bundledSeed: seed, validate: Self.validateFixture)
        XCTAssertEqual(replaced.base.count, 3)
        XCTAssertEqual(replaced.activeBaseID, switched.activeBaseID)
    }

    func testBundledDomainDefaultsOnAndCanBeDisabledAndReenabled() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("DictionaryLibraryBundledDomainTests-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let seed = source.appendingPathComponent("seed.lx")
        let domain = source.appendingPathComponent("domain.lx")
        try Data([1]).write(to: seed)
        try Data([2]).write(to: domain)
        let library = DictionaryLibrary(root: root.appendingPathComponent("library", isDirectory: true))

        let initial = try library.snapshot(bundledSeed: seed, bundledDomain: domain)
        XCTAssertEqual(initial.extensions.map(\.id), ["bundled-domain"])
        XCTAssertEqual(initial.enabledExtensionIDs, ["bundled-domain"])
        XCTAssertEqual(try library.paths(bundledSeed: seed, bundledDomain: domain).extensions, [domain.path])

        let disabled = try library.setExtensionEnabled(
            "bundled-domain",
            enabled: false,
            bundledSeed: seed,
            bundledDomain: domain
        )
        XCTAssertTrue(disabled.enabledExtensionIDs.isEmpty)
        XCTAssertTrue(try library.paths(bundledSeed: seed, bundledDomain: domain).extensions.isEmpty)
        XCTAssertTrue(try library.snapshot(bundledSeed: seed, bundledDomain: domain).enabledExtensionIDs.isEmpty)

        let reenabled = try library.setExtensionEnabled(
            "bundled-domain",
            enabled: true,
            bundledSeed: seed,
            bundledDomain: domain
        )
        XCTAssertEqual(reenabled.enabledExtensionIDs, ["bundled-domain"])
        XCTAssertEqual(try library.paths(bundledSeed: seed, bundledDomain: domain).extensions, [domain.path])
    }
}
