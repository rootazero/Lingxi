import Foundation
import HostSupport
@testable import RustHostBridge
import XCTest

/// `HostConfig.domainPath`（独立 `domain.lx`）的解析规则：
/// 默认空（只用 base），`installedBundle` 只认
/// `~/Library/Application Support/Lingxi/dict/domain.lx` 且要求可读。
final class HostDomainConfigTests: XCTestCase {
    func testInitDefaultsDomainPathToEmpty() {
        let config = HostConfig(dictPath: "/tmp/base.lx", learnDir: "", pageSize: 9, scheme: HostConfig.schemeQuanpin)
        XCTAssertEqual(config.domainPath, "")
    }

    func testInitCarriesExplicitDomainPath() {
        let config = HostConfig(
            dictPath: "/tmp/base.lx",
            learnDir: "",
            pageSize: 9,
            scheme: HostConfig.schemeQuanpin,
            domainPath: "/tmp/domain.lx"
        )
        XCTAssertEqual(config.domainPath, "/tmp/domain.lx")
        XCTAssertEqual(config.dictPath, "/tmp/base.lx")
    }

    func testInstalledBundleResolvesLegacyDomainAsManageableDefault() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(at: dictDirectory, withIntermediateDirectories: true)
        let domain = dictDirectory.appendingPathComponent("domain.lx")
        try Data([3]).write(to: domain)

        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))
        XCTAssertEqual(
            HostConfig.defaultDomain(bundle: bundle, applicationSupportDirectory: support)?.path,
            domain.path
        )
        var config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)
        XCTAssertEqual(config.domainPath, domain.path)

        let library = DictionaryLibrary(root: support.appendingPathComponent("Lingxi/dictionaries", isDirectory: true))
        _ = try library.setExtensionEnabled(
            "bundled-domain",
            enabled: false,
            bundledSeed: bundle.resourceURL?.appendingPathComponent("seed.lx"),
            bundledDomain: domain
        )
        config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)
        XCTAssertEqual(config.domainPaths, [])
    }

    func testInstalledBundleDefaultsToBundledDomainAndHonorsDisable() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(at: dictDirectory, withIntermediateDirectories: true)
        try Data([1]).write(to: dictDirectory.appendingPathComponent("domain.lx"))
        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]), domainContents: Data([3]))
        let bundledDomain = bundleRoot.appendingPathComponent("Fixture.bundle/Contents/Resources/domain.lx")

        var config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)
        XCTAssertEqual(config.domainPaths, [bundledDomain.path])

        let library = DictionaryLibrary(root: support.appendingPathComponent("Lingxi/dictionaries", isDirectory: true))
        _ = try library.setExtensionEnabled(
            "bundled-domain",
            enabled: false,
            bundledSeed: bundle.resourceURL?.appendingPathComponent("seed.lx"),
            bundledDomain: bundledDomain
        )
        config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)
        XCTAssertEqual(config.domainPaths, [])
    }

    func testInstalledBundleResolvesMultipleManagedExtensionsSeparately() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        let extensionDirectory = support.appendingPathComponent("Lingxi/dictionaries/extensions", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionDirectory, withIntermediateDirectories: true)
        let first = extensionDirectory.appendingPathComponent("one.lx")
        let second = extensionDirectory.appendingPathComponent("two.lx")
        try Data([1]).write(to: first)
        try Data([2]).write(to: second)
        let state = "{\"activeBaseID\":\"bundled-seed\",\"enabledExtensionIDs\":[\"one.lx\",\"two.lx\"]}"
        try Data(state.utf8).write(to: support.appendingPathComponent("Lingxi/dictionaries/state.json"))

        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([3]))
        let config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)

        XCTAssertEqual(config.domainPaths.map { URL(fileURLWithPath: $0).lastPathComponent }, ["one.lx", "two.lx"])
        XCTAssertEqual(config.domainPath.split(separator: "\n").map { URL(fileURLWithPath: String($0)).lastPathComponent }, ["one.lx", "two.lx"])
    }

    func testInstalledBundleLeavesDomainEmptyWhenMissing() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        // 只有下载的 base.lx，没有 domain.lx：领域词典是增强项，必须留空。
        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(at: dictDirectory, withIntermediateDirectories: true)
        try Data([1]).write(to: dictDirectory.appendingPathComponent("base.lx"))

        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))
        let config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)

        XCTAssertEqual(config.domainPath, "")
        XCTAssertEqual(config.dictPath, dictDirectory.appendingPathComponent("base.lx").path)
    }

    func testInstalledBundleNeverUsesBundledSeedAsDomain() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        // bundle 里只有 seed.lx：领域词典不进安装包，不能被顶替。
        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))
        let config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)

        XCTAssertFalse(config.dictPath.isEmpty)
        XCTAssertEqual(config.domainPath, "")
    }

    func testInstalledBundleSkipsUnreadableDomainPath() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        // 目录占位：目录本身「可读」（root 下必然如此），但只有普通文件才算词典，
        // 宿主不得把目录交给 FFI。
        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dictDirectory.appendingPathComponent("domain.lx", isDirectory: true),
            withIntermediateDirectories: true
        )

        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))
        let config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)

        XCTAssertEqual(config.domainPath, "")
    }

    func testInstalledBundleSkipsDomainPlaceholderThatIsNotRegularFile() throws {
        let support = try Self.makeTemporaryDirectory()
        let bundleRoot = try Self.makeTemporaryDirectory()
        defer { Self.remove(support); Self.remove(bundleRoot) }

        // 悬空符号链接：`fileExists` 为 false（目标不存在），同样不能当成领域词典下发。
        let dictDirectory = support.appendingPathComponent("Lingxi/dict", isDirectory: true)
        try FileManager.default.createDirectory(at: dictDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: dictDirectory.appendingPathComponent("domain.lx").path,
            withDestinationPath: dictDirectory.appendingPathComponent("missing.lx").path
        )

        let bundle = try Self.makeBundle(in: bundleRoot, seedContents: Data([2]))
        let config = HostConfig.installedBundle(bundle: bundle, applicationSupportDirectory: support)

        XCTAssertEqual(config.domainPath, "")
    }

    func testIsReadableRegularFileDistinguishesFilesFromDirectories() throws {
        let root = try Self.makeTemporaryDirectory()
        defer { Self.remove(root) }

        let file = root.appendingPathComponent("file.lx")
        try Data([1]).write(to: file)
        let directory = root.appendingPathComponent("dir.lx", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        XCTAssertTrue(HostConfig.isReadableRegularFile(atPath: file.path))
        XCTAssertFalse(HostConfig.isReadableRegularFile(atPath: directory.path))
        XCTAssertFalse(HostConfig.isReadableRegularFile(atPath: ""))
        XCTAssertFalse(
            HostConfig.isReadableRegularFile(atPath: root.appendingPathComponent("absent.lx").path)
        )
    }

    private static func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func makeBundle(
        in root: URL,
        seedContents: Data,
        domainContents: Data? = nil
    ) throws -> Bundle {
        let bundlePath = root.appendingPathComponent("Fixture.bundle", isDirectory: true)
        let resources = bundlePath.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try seedContents.write(to: resources.appendingPathComponent("seed.lx"))
        try domainContents?.write(to: resources.appendingPathComponent("domain.lx"))
        guard let bundle = Bundle(path: bundlePath.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return bundle
    }

    private static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
