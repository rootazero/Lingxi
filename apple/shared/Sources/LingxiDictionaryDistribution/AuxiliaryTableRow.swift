import Foundation
import LingxiDictionaryStorage

/// One row of the auxiliary code table list. Hosts read the metadata and the snapshot and show
/// what `rows` returns; they never work out a state of their own.
public struct AuxiliaryTableRow: Equatable, Sendable, Identifiable {
    public enum Action: Equatable, Sendable {
        case download, retry, remove

        public var title: String {
            switch self {
            case .download: "下载"
            case .retry: "重试"
            case .remove: "删除"
            }
        }
    }

    public let reference: AuxiliaryTableReference
    public let title: String
    /// Source and state, e.g. `官方 · 使用中 · 46102 条`.
    public let detail: String
    /// The user's selection, also when that table cannot be used.
    public let isSelected: Bool
    public let canSelect: Bool
    public let action: Action?
    /// NOTICE and license files. They are required resources, so they are readable before the download.
    public let licenseURLs: [URL]
    public let sourceDescription: String?

    public var id: AuxiliaryTableReference { reference }
}

extension AuxiliaryTableRow {
    /// Official tables in manifest order, then the imports among `items`.
    ///
    /// `inUse` means auxiliary codes or annotations are on. `selectionProblem` is why the selected
    /// table cannot be used; it is shown when no other row stands for that table.
    public static func rows(official: [AuxiliaryTableOfficialTable], items: [AuxiliaryTableLibraryItem],
                            states: [DictionaryOptionalResourceState], selected: AuxiliaryTableReference?,
                            inUse: Bool, selectionProblem: String? = nil) -> [AuxiliaryTableRow] {
        let stateByID = Dictionary(states.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func row(_ reference: AuxiliaryTableReference, title: String, state: String, canSelect: Bool,
                 action: Action?, licenseURLs: [URL] = [], source: String? = nil) -> AuxiliaryTableRow {
            .init(reference: reference, title: title,
                  detail: "\(reference.origin == .official ? "官方" : "用户导入") · \(state)",
                  isSelected: reference == selected, canSelect: canSelect, action: action,
                  licenseURLs: licenseURLs, sourceDescription: source)
        }

        func usable(_ reference: AuxiliaryTableReference, _ manifest: AuxiliaryTableManifest)
            -> (state: String, canSelect: Bool, action: Action?) {
            let isSelected = reference == selected
            let usage = isSelected ? (inUse ? "使用中" : "已选择") : "可用"
            return ("\(usage) · \(manifest.recordCounts.usable) 条", true, isSelected && inUse ? nil : .remove)
        }

        var rows = official.map { table in
            guard let manifest = table.manifest else {
                return row(table.reference, title: table.reference.id,
                           state: table.metadataProblem ?? "缺少元数据。",
                           canSelect: false, action: nil, licenseURLs: table.licenseURLs)
            }
            let resource = stateByID[table.reference.id]
            let shown: (state: String, canSelect: Bool, action: Action?)
            switch resource?.phase {
            case .queued: shown = ("等待下载", false, nil)
            case .downloading: shown = ("正在下载", false, nil)
            // A failed download leaves an intact installed table usable.
            case .failed(let reason): shown = (reason, table.isInstalled, .retry)
            case .installed where !table.isInstalled: shown = (DictionaryUserMessage.damaged, false, .retry)
            case .installed: shown = usable(table.reference, manifest)
            // The snapshot lists optional resources only: this one is part of the release defaults.
            case nil where table.isInstalled:
                let table = usable(table.reference, manifest)
                shown = (table.state, table.canSelect, nil)
            case .notDownloaded, nil:
                let size = resource.map {
                    " · " + ByteCountFormatter.string(fromByteCount: $0.byteLength, countStyle: .file)
                } ?? ""
                shown = ("未下载\(size)", false, resource == nil ? nil : .download)
            }
            return row(table.reference, title: manifest.displayName, state: shown.state,
                       canSelect: shown.canSelect, action: shown.action,
                       licenseURLs: table.licenseURLs, source: manifest.sourceName)
        }
        rows += items.filter { !$0.isOfficial }.map { item in
            let shown = usable(item.reference, item.manifest)
            return row(item.reference, title: item.manifest.displayName, state: shown.state,
                       canSelect: shown.canSelect, action: shown.action, source: item.manifest.sourceName)
        }
        // A selection that is gone keeps its row, so no other table appears to have replaced it.
        if let selected, !rows.contains(where: \.isSelected) {
            rows.append(row(selected, title: selected.id, state: selectionProblem ?? "找不到选中的辅助码表。",
                            canSelect: false, action: nil))
        }
        return rows
    }
}
