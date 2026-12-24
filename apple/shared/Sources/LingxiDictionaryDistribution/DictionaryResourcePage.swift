import Foundation
import LingxiDictionaryStorage

/// One downloadable official resource other than an auxiliary table: an extension or the Wubi table.
/// Whether an extension is enabled stays with the hosts' own control.
public struct DictionaryResourceRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let detail: String
    public let action: AuxiliaryTableRow.Action?
    public let licenseURLs: [URL]
}

/// What one list row shows on either platform. The state comes from the row models; views add nothing to it.
public struct DictionaryListRow: Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    /// Nil when the row has no selection control.
    public let isSelected: Bool?
    public let canSelect: Bool
    public let action: AuxiliaryTableRow.Action?
    public let hasLicense: Bool

    public init(_ row: AuxiliaryTableRow) {
        id = "\(row.reference.origin.rawValue).\(row.reference.id)"
        title = row.title
        detail = row.detail
        isSelected = row.isSelected
        canSelect = row.canSelect
        action = row.action
        hasLicense = !row.licenseURLs.isEmpty
    }

    public init(_ row: DictionaryResourceRow) {
        id = row.id
        title = row.title
        detail = row.detail
        isSelected = nil
        canSelect = false
        action = row.action
        hasLicense = !row.licenseURLs.isEmpty
    }
}

/// Everything the dictionary page lists, computed from one snapshot and one read of the disk.
///
/// `load` hashes the installed tables, so hosts call it off the main thread, and only when the
/// snapshot, the settings or the imported tables changed.
public struct DictionaryResourcePage: Equatable, Sendable {
    public let tables: [AuxiliaryTableRow]
    public let others: [DictionaryResourceRow]
    /// Why the selected table cannot be used right now.
    public let selectionProblem: String?
    private let names: [String: String]

    /// `activeIDs` are the enabled extensions and the Wubi table while it is the input method.
    public static func load(library: AuxiliaryTableLibrary, dictionaryRoot: URL, stored: AuxiliaryStoredSelection,
                            tableInUse: Bool, states: [DictionaryOptionalResourceState],
                            activeIDs: Set<String>) -> DictionaryResourcePage {
        var selected: AuxiliaryTableReference?
        var problem: String?
        do {
            let resolution = try library.resolve(stored: stored)
            selected = resolution.reference
            if case let .unavailable(_, reason) = resolution { problem = reason }
        } catch {
            if case let .reference(reference) = stored { selected = reference }
            problem = error.localizedDescription
        }
        let official = library.officialTables()
        let descriptions = DictionaryInstallation(root: dictionaryRoot).optionalDescriptions()
        let stateByID = Dictionary(states.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let names = official.compactMap { table in table.manifest.map { (table.reference.id, $0.displayName) } }
            + descriptions.map { ($0.id, $0.name) }
        return .init(
            tables: AuxiliaryTableRow.rows(official: official, items: (try? library.items()) ?? [], states: states,
                                           selected: selected, inUse: tableInUse, selectionProblem: problem),
            others: descriptions.compactMap { item in
                stateByID[item.id].map { row($0, name: item.name, licenseURLs: item.licenseURLs,
                                             isActive: activeIDs.contains(item.id)) }
            },
            selectionProblem: problem,
            names: Dictionary(names, uniquingKeysWith: { first, _ in first }))
    }

    /// The tables an update would drop, by name where the installed release still knows it.
    public func displayNames(of ids: [String]) -> [String] { ids.map { names[$0] ?? $0 } }

    /// The source and the full text of the license files.
    public static func licenseText(source: String?, files: [URL]) -> String {
        let texts = files.map { file in
            "\(file.lastPathComponent)\n\n" + ((try? String(contentsOf: file, encoding: .utf8)) ?? "无法读取这个文件。")
        }
        return ([source.map { "来源：\($0)" }].compactMap { $0 } + texts).joined(separator: "\n\n")
    }

    private static func row(_ state: DictionaryOptionalResourceState, name: String, licenseURLs: [URL],
                            isActive: Bool) -> DictionaryResourceRow {
        let shown: (text: String, action: AuxiliaryTableRow.Action?)
        switch state.phase {
        case .notDownloaded:
            shown = ("未下载 · " + ByteCountFormatter.string(fromByteCount: state.byteLength, countStyle: .file), .download)
        case .queued: shown = ("等待下载", nil)
        case .downloading: shown = ("正在下载", nil)
        case .installed: shown = isActive ? ("使用中", nil) : ("已下载", .remove)
        case .failed(let reason): shown = (reason, .retry)
        }
        return .init(id: state.id, title: name, detail: "官方 · \(shown.text)", action: shown.action,
                     licenseURLs: licenseURLs)
    }
}
