import Foundation
import Testing
@testable import LingxiDictionaryDistribution
@testable import LingxiDictionaryStorage

/// The row model is pure: it turns facts the caller read into the rows the settings pages show.
@Suite("辅助码表行模型")
struct AuxiliaryTableRowTests {
    private func manifest(_ id: String, name: String, count: UInt32 = 12,
                          source: String = "测试来源") -> AuxiliaryTableManifest {
        AuxiliaryTableManifest(schemaVersion: 1, id: id, displayName: name, wordRule: .stroke,
                               tableSHA256: "sha", sourceKind: .officialDownload, sourceName: source,
                               redistribution: .bundledAudited, licenseEvidence: "notice",
                               recordCounts: AuxiliaryTableImportStats(read: count, usable: count, skipped: 0))
    }

    private func item(_ reference: AuxiliaryTableReference, name: String,
                      count: UInt32 = 12) -> AuxiliaryTableLibraryItem {
        AuxiliaryTableLibraryItem(reference: reference, manifest: manifest(reference.id, name: name, count: count),
                                  tableURL: URL(fileURLWithPath: "/tmp/\(reference.id).tsv"),
                                  manifestURL: URL(fileURLWithPath: "/tmp/\(reference.id).json"))
    }

    private func state(_ id: String, _ phase: DictionaryOptionalResourceState.Phase,
                       bytes: Int64 = 2048) -> DictionaryOptionalResourceState {
        DictionaryOptionalResourceState(id: id, kind: "auxiliary", byteLength: bytes, phase: phase)
    }

    private func official(_ reference: AuxiliaryTableReference, _ manifest: AuxiliaryTableManifest?,
                          problem: String? = nil, installed: Bool = false,
                          licenses: [URL] = []) -> AuxiliaryTableOfficialTable {
        AuxiliaryTableOfficialTable(reference: reference, manifest: manifest, metadataProblem: problem,
                                     licenseURLs: licenses, isInstalled: installed)
    }

    private func rows(official: [AuxiliaryTableOfficialTable] = [], items: [AuxiliaryTableLibraryItem] = [],
                      states: [DictionaryOptionalResourceState] = [], selected: AuxiliaryTableReference? = nil,
                      inUse: Bool = false, problem: String? = nil) -> [AuxiliaryTableRow] {
        AuxiliaryTableRow.rows(official: official, items: items, states: states,
                               selected: selected, inUse: inUse, selectionProblem: problem)
    }

    // MARK: - Every row of the state table

    @Test func notDownloadedOffersADownload() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"))],
                          states: [state(reference.id, .notDownloaded, bytes: 2048)])
        #expect(result.count == 1)
        #expect(result[0].detail == "官方 · 未下载 · " + ByteCountFormatter.string(fromByteCount: 2048, countStyle: .file))
        #expect(result[0].canSelect == false)
        #expect(result[0].action == .download)
    }

    @Test func queuedAndDownloadingOfferNoAction() {
        for phase in [DictionaryOptionalResourceState.Phase.queued, .downloading] {
            let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
            let result = rows(official: [official(reference, manifest(reference.id, name: "万象"))],
                              states: [state(reference.id, phase)])
            #expect(result.count == 1)
            #expect(result[0].canSelect == false)
            #expect(result[0].action == nil)
            #expect(result[0].detail.contains(phase == .queued ? "等待下载" : "正在下载"))
        }
    }

    @Test func installedUnusedTableCanBeChosenAndRemoved() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"), installed: true)],
                          states: [state(reference.id, .installed)])
        #expect(result.count == 1)
        #expect(result[0].detail == "官方 · 可用 · 12 条")
        #expect(result[0].canSelect == true)
        #expect(result[0].action == .remove)
    }

    @Test func theTableInUseHasNoAction() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"), installed: true)],
                          states: [state(reference.id, .installed)], selected: reference, inUse: true)
        #expect(result.count == 1)
        #expect(result[0].detail == "官方 · 使用中 · 12 条")
        #expect(result[0].canSelect == true)
        #expect(result[0].action == nil)
    }

    @Test func aSelectedTableWithBothSwitchesOffCanBeRemoved() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"), installed: true)],
                          states: [state(reference.id, .installed)], selected: reference, inUse: false)
        #expect(result.count == 1)
        #expect(result[0].detail == "官方 · 已选择 · 12 条")
        #expect(result[0].canSelect == true)
        #expect(result[0].action == .remove)
    }

    @Test func aFailedDownloadOffersARetry() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"))],
                          states: [state(reference.id, .failed("网络不可用"))])
        #expect(result.count == 1)
        #expect(result[0].detail == "官方 · 网络不可用")
        #expect(result[0].canSelect == false)
        #expect(result[0].action == .retry)
    }

    @Test func anIntactTableStaysUsableAfterAFailedDownload() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"), installed: true)],
                          states: [state(reference.id, .failed("网络不可用"))])
        #expect(result.count == 1)
        #expect(result[0].canSelect == true)
        #expect(result[0].action == .retry)
    }

    /// The snapshot looks at file attributes only; the library also checks the content.
    @Test func aTableWithDamagedContentCannotBeChosen() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"))],
                          states: [state(reference.id, .installed)], selected: reference, inUse: true)
        #expect(result[0].detail == "官方 · 文件已损坏，请重新下载。")
        #expect(result[0].isSelected)
        #expect(result[0].canSelect == false)
        #expect(result[0].action == .retry)
    }

    @Test func missingMetadataBlocksTheRowWithoutAnAction() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, nil, problem: "元数据无效。")],
                          states: [state(reference.id, .notDownloaded)])
        #expect(result.count == 1)
        #expect(result[0].detail == "官方 · 元数据无效。")
        #expect(result[0].canSelect == false)
        #expect(result[0].action == nil)
    }

    @Test func anImportedTableIsMarkedAsUserImported() {
        let reference = AuxiliaryTableReference(origin: .imported, id: "local-abc")
        let result = rows(items: [item(reference, name: "我的码表")])
        #expect(result.count == 1)
        #expect(result[0].detail == "用户导入 · 可用 · 12 条")
        #expect(result[0].canSelect == true)
        #expect(result[0].action == .remove)
    }

    @Test func anImportedTableInUseHasNoAction() {
        let reference = AuxiliaryTableReference(origin: .imported, id: "local-abc")
        let result = rows(items: [item(reference, name: "我的码表")], selected: reference, inUse: true)
        #expect(result[0].detail == "用户导入 · 使用中 · 12 条")
        #expect(result[0].action == nil)
    }

    // MARK: - Identity

    @Test func sameNameAndSameIDStayApart() {
        let official = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let imported = AuxiliaryTableReference(origin: .imported, id: "wanxiang")
        let result = rows(official: [officialRowEntry(official)], items: [item(official, name: "万象"), item(imported, name: "万象")],
                          states: [state(official.id, .installed)], selected: imported)
        #expect(result.count == 2)
        #expect(result.filter(\.isSelected).map(\.reference) == [imported])
        #expect(Set(result.map(\.reference)) == [official, imported])
        #expect(result.first { $0.reference.origin == .official }?.detail.hasPrefix("官方") == true)
        #expect(result.first { $0.reference.origin == .imported }?.detail.hasPrefix("用户导入") == true)
    }

    private func officialRowEntry(_ reference: AuxiliaryTableReference) -> AuxiliaryTableOfficialTable {
        official(reference, manifest(reference.id, name: "万象"), installed: true)
    }

    @Test func aSelectionThatIsGoneKeepsARowWithItsReason() {
        let selected = AuxiliaryTableReference(origin: .official, id: "moqi")
        let result = rows(official: [official(AuxiliaryTableReference(origin: .official, id: "wanxiang"),
                                              manifest("wanxiang", name: "万象"))],
                          selected: selected, inUse: true, problem: "官方码表“moqi”尚未下载。")
        #expect(result.count == 2)
        let missing = result.first { $0.reference == selected }
        #expect(missing != nil)
        #expect(missing?.canSelect == false)
        #expect(missing?.action == nil)
        #expect(missing?.detail.contains("尚未下载") == true)
        // No other table pretends to be the selection.
        #expect(result.filter(\.isSelected).map(\.reference) == [selected])
    }

    // MARK: - Name and source do not change with the download

    @Test func theNameAndSourceAreTheSameBeforeAndAfterTheDownload() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let before = rows(official: [official(reference, manifest(reference.id, name: "万象"))],
                          states: [state(reference.id, .notDownloaded)])
        let after = rows(official: [official(reference, manifest(reference.id, name: "万象"), installed: true)],
                         states: [state(reference.id, .installed)])
        #expect(before[0].title == after[0].title)
        #expect(before[0].sourceDescription == after[0].sourceDescription)
    }

    // MARK: - Licenses and source

    @Test func theLicenseFilesTravelWithTheRow() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let notice = URL(fileURLWithPath: "/tmp/NOTICE-wanxiang.txt")
        let license = URL(fileURLWithPath: "/tmp/LICENSE-wanxiang.txt")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象"), licenses: [notice, license])])
        #expect(result[0].licenseURLs == [notice, license])
    }

    @Test func theSourceDescriptionTravelsWithTheRow() {
        let reference = AuxiliaryTableReference(origin: .official, id: "wanxiang")
        let result = rows(official: [official(reference, manifest(reference.id, name: "万象", source: "万象输入法"))])
        #expect(result[0].sourceDescription == "万象输入法")
    }

    /// Older releases install the stroke table by default, so the snapshot does not list it.
    @Test func anInstalledDefaultTableCanBeChosenButNotRemoved() {
        let reference = AuxiliaryTableReference(origin: .official, id: "builtin-strokes")
        let manifest = AuxiliaryTableManifest(
            id: reference.id, displayName: "笔画", wordRule: .stroke, tableSHA256: "sha",
            sourceKind: .bundled, sourceName: "测试", redistribution: .bundledAudited, licenseEvidence: "notice",
            recordCounts: AuxiliaryTableImportStats(read: 3, usable: 3))
        let rows = AuxiliaryTableRow.rows(
            official: [.init(reference: reference, manifest: manifest, licenseURLs: [], isInstalled: true)],
            items: [], states: [], selected: nil, inUse: false)
        #expect(rows.map(\.detail) == ["官方 · 可用 · 3 条"])
        #expect(rows.map(\.canSelect) == [true])
        #expect(rows.map(\.action) == [nil])
    }
}
