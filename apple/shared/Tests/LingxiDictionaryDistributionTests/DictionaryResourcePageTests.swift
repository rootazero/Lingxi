import Foundation
import Testing
@testable import LingxiDictionaryDistribution
@testable import LingxiDictionaryStorage

@Suite("词库页内容")
struct DictionaryResourcePageTests {
    /// synthetic-v3 with one more extension that is not a default resource.
    private func install(optional: Set<String> = []) throws -> (directory: URL, root: URL) {
        let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString)
        let root = directory.appendingPathComponent("dict")
        let stage = root.appendingPathComponent("staging/seed")
        try FileManager.default.createDirectory(at: stage.deletingLastPathComponent(), withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../distribution/fixtures/synthetic-v3/release").standardizedFileURL
        try FileManager.default.copyItem(at: source, to: stage)
        var release = try DictionaryRelease.decodeManifest(Data(contentsOf: stage.appendingPathComponent("manifest.json")))
        var medical = try #require(release.resources.first { $0.id == "official-domain" })
        try FileManager.default.copyItem(at: stage.appendingPathComponent(medical.filename),
                                         to: stage.appendingPathComponent("medical.lx"))
        medical.id = "medical"
        medical.filename = "medical.lx"
        medical.url = medical.url.deletingLastPathComponent().appendingPathComponent("medical.lx")
        release.resources.append(medical)
        let installation = DictionaryInstallation(root: root)
        let installed = try installation.prepare(stage: stage, release: release,
                                                 resourceIDs: release.expectedResourceIDs(wanted: optional),
                                                 capabilities: DictionaryCatalog.supportedCapabilities)
        try installation.finalize(installed) { _, _ in }
        try installation.activate(installed)
        return (directory, root)
    }

    private func page(_ directory: URL, _ root: URL, stored: AuxiliaryStoredSelection = .never, tableInUse: Bool = false,
                      phases: [String: DictionaryOptionalResourceState.Phase] = [:],
                      activeIDs: Set<String> = []) throws -> DictionaryResourcePage {
        let installation = DictionaryInstallation(root: root)
        let states = try #require(try installation.active()).release.optionalResources.map {
            DictionaryOptionalResourceState(id: $0.id, kind: $0.kind, byteLength: 2_000, phase: phases[$0.id] ?? .notDownloaded)
        }
        return .load(library: .configured(directory: directory), dictionaryRoot: root, stored: stored,
                     tableInUse: tableInUse, states: states, activeIDs: activeIDs)
    }

    @Test func tablesAndOtherResourcesAreListedSeparately() throws {
        let (directory, root) = try install()
        defer { try? FileManager.default.removeItem(at: directory) }
        let page = try page(directory, root)
        #expect(page.tables.map(\.reference.id) == ["builtin-strokes", "wanxiang", "moqi"])
        #expect(page.others.map(\.id) == ["medical"])
        let row = try #require(page.others.first)
        #expect(row.title == "medical")
        #expect(row.detail == "官方 · 未下载 · 2 KB")
        #expect(row.action == .download)
        #expect(row.licenseURLs.map(\.lastPathComponent) == ["NOTICE-base.txt"])
    }

    @Test func otherResourcesFollowTheirState() throws {
        let (directory, root) = try install()
        defer { try? FileManager.default.removeItem(at: directory) }
        func row(_ phase: DictionaryOptionalResourceState.Phase, active: Bool = false) throws -> DictionaryResourceRow {
            try #require(try page(directory, root, phases: ["medical": phase], activeIDs: active ? ["medical"] : []).others.first)
        }
        #expect(try row(.queued).detail == "官方 · 等待下载" && row(.queued).action == nil)
        #expect(try row(.downloading).detail == "官方 · 正在下载" && row(.downloading).action == nil)
        #expect(try row(.installed).detail == "官方 · 已下载" && row(.installed).action == .remove)
        #expect(try row(.installed, active: true).detail == "官方 · 使用中" && row(.installed, active: true).action == nil)
        #expect(try row(.failed("没有网络")).detail == "官方 · 没有网络" && row(.failed("没有网络")).action == .retry)
    }

    @Test func anUnavailableSelectionIsReportedAndStaysSelected() throws {
        let (directory, root) = try install(optional: ["moqi"])
        defer { try? FileManager.default.removeItem(at: directory) }
        let wanxiang = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let missing = try page(directory, root, stored: .reference(wanxiang), tableInUse: true, phases: ["moqi": .installed])
        #expect(missing.selectionProblem?.contains("尚未下载") == true)
        #expect(missing.tables.filter(\.isSelected).map(\.reference) == [wanxiang])
        let moqi = AuxiliaryTableReference(origin: .official, id: "moqi")
        let usable = try page(directory, root, stored: .reference(moqi), tableInUse: true, phases: ["moqi": .installed])
        #expect(usable.selectionProblem == nil)
        #expect(usable.tables.last?.detail == "官方 · 使用中 · 1 条")
    }

    @Test func readFailuresAreExplainedWithoutPaths() throws {
        let (directory, root) = try install()
        let tables = root.appendingPathComponent("auxiliary/imported/tables")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tables.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: tables.appendingPathComponent("mine"), withIntermediateDirectories: true)
        func problem(_ stored: AuxiliaryStoredSelection) -> String? {
            DictionaryResourcePage.load(library: .configured(directory: directory), dictionaryRoot: root, stored: stored,
                                        tableInUse: true, states: [], activeIDs: []).selectionProblem
        }

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: tables.path)
        #expect(problem(.reference(.init(origin: .imported, id: "mine"))) == "无法读取辅助码表目录，请检查文件权限。")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tables.path)

        // A bare ID may name an official or an imported table; only the active release can tell.
        try Data("not json".utf8).write(to: root.appendingPathComponent("active.json"))
        #expect(problem(.unclassified("mine")) == "当前词库版本信息无法读取，暂时不能确定所选的辅助码表。")
    }

    @Test func droppedResourcesAreNamedFromTheirMetadata() throws {
        let (directory, root) = try install()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(try page(directory, root).displayNames(of: ["moqi", "medical", "gone"]) == ["墨奇辅助码", "medical", "gone"])
    }
}
