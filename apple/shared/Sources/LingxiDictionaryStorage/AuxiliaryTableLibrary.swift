import CryptoKit
import Foundation

/// How a table derives word codes. A table's manifest is the only source of its rule.
public enum AuxiliaryRule: UInt32, Codable, CaseIterable, Sendable {
    case none = 0
    case firstLast = 1
    case stroke = 2

    public init?(storageKey: String) {
        switch storageKey {
        case "none": self = .none
        case "first_last", "firstLast": self = .firstLast
        case "stroke": self = .stroke
        default: return nil
        }
    }

    public var storageKey: String {
        switch self {
        case .none: "none"
        case .firstLast: "first_last"
        case .stroke: "stroke"
        }
    }

    public var displayName: String {
        switch self {
        case .none: "不派生"
        case .firstLast: "首尾字母"
        case .stroke: "笔画"
        }
    }
}

public enum AuxiliaryTableOrigin: String, Codable, Sendable {
    case official, imported
}

/// An official table and an imported one may share an ID, so a selection needs both parts.
public struct AuxiliaryTableReference: Hashable, Codable, Sendable {
    public let origin: AuxiliaryTableOrigin
    public let id: String

    public init(origin: AuxiliaryTableOrigin, id: String) {
        self.origin = origin
        self.id = id
    }

    public static let defaultTable = Self(origin: .official, id: "builtin-strokes")
}

/// The selection as platform settings hold it, including forms older versions saved.
public enum AuxiliaryStoredSelection: Equatable, Sendable {
    case never
    case reference(AuxiliaryTableReference)
    /// `activeTableID` saved without an origin.
    case unclassified(String)
    /// A table file from before managed tables, with the rule saved beside it.
    case legacyFile(URL, AuxiliaryRule)
    /// A saved file name that must not be read.
    case invalidLegacyFile(String)
}

public enum AuxiliaryTableSourceKind: String, Codable, Sendable {
    case bundled
    case officialDownload = "official_download"
    case userImport = "user_import"
}

public enum AuxiliaryTableRedistribution: String, Codable, Sendable {
    case bundledAudited = "bundled_audited"
    case userSupplied = "user_supplied"
    case blocked
}

public struct AuxiliaryTableImportStats: Codable, Equatable, Sendable {
    public let read: UInt32
    public let usable: UInt32
    public let skipped: UInt32

    public init(read: UInt32 = 0, usable: UInt32 = 0, skipped: UInt32 = 0) {
        self.read = read
        self.usable = usable
        self.skipped = skipped
    }
}

/// Fields that older writers added and nothing reads are ignored on decoding.
public struct AuxiliaryTableManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let format: String
    public let wordRule: AuxiliaryRule
    public let tableSHA256: String
    public let sourceKind: AuxiliaryTableSourceKind
    public let sourceName: String
    public let redistribution: AuxiliaryTableRedistribution
    public let licenseEvidence: String
    public let recordCounts: AuxiliaryTableImportStats

    public init(
        schemaVersion: Int = 1,
        id: String,
        displayName: String,
        format: String = "lingxi-aux-tsv-v1",
        wordRule: AuxiliaryRule,
        tableSHA256: String,
        sourceKind: AuxiliaryTableSourceKind,
        sourceName: String,
        redistribution: AuxiliaryTableRedistribution,
        licenseEvidence: String,
        recordCounts: AuxiliaryTableImportStats
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.format = format
        self.wordRule = wordRule
        self.tableSHA256 = tableSHA256
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.redistribution = redistribution
        self.licenseEvidence = licenseEvidence
        self.recordCounts = recordCounts
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id
        case displayName = "display_name"
        case format
        case wordRule = "word_rule"
        case tableSHA256 = "table_sha256"
        case sourceKind = "source_kind"
        case sourceName = "source_name"
        case redistribution
        case licenseEvidence = "license_evidence"
        case recordCounts = "record_counts"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        format = try container.decode(String.self, forKey: .format)
        let rawRule = try container.decode(String.self, forKey: .wordRule)
        guard let rule = AuxiliaryRule(storageKey: rawRule) else {
            throw AuxiliaryTableLibraryError.unknownWordRule(rawRule)
        }
        wordRule = rule
        tableSHA256 = try container.decode(String.self, forKey: .tableSHA256)
        sourceKind = try container.decode(AuxiliaryTableSourceKind.self, forKey: .sourceKind)
        sourceName = try container.decode(String.self, forKey: .sourceName)
        redistribution = try container.decode(AuxiliaryTableRedistribution.self, forKey: .redistribution)
        licenseEvidence = try container.decode(String.self, forKey: .licenseEvidence)
        recordCounts = try container.decode(AuxiliaryTableImportStats.self, forKey: .recordCounts)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(format, forKey: .format)
        try container.encode(wordRule.storageKey, forKey: .wordRule)
        try container.encode(tableSHA256, forKey: .tableSHA256)
        try container.encode(sourceKind, forKey: .sourceKind)
        try container.encode(sourceName, forKey: .sourceName)
        try container.encode(redistribution, forKey: .redistribution)
        try container.encode(licenseEvidence, forKey: .licenseEvidence)
        try container.encode(recordCounts, forKey: .recordCounts)
    }
}

public struct AuxiliaryTableLibraryItem: Equatable, Identifiable, Sendable {
    public let reference: AuxiliaryTableReference
    public let manifest: AuxiliaryTableManifest
    public let tableURL: URL
    /// Nil for a legacy file that has not been imported yet.
    public let manifestURL: URL?

    public var id: AuxiliaryTableReference { reference }
    public var isOfficial: Bool { reference.origin == .official }
    public var sourceKind: AuxiliaryTableSourceKind { isOfficial ? .officialDownload : manifest.sourceKind }

    public init(reference: AuxiliaryTableReference, manifest: AuxiliaryTableManifest,
                tableURL: URL, manifestURL: URL?) {
        self.reference = reference
        self.manifest = manifest
        self.tableURL = tableURL
        self.manifestURL = manifestURL
    }
}

/// An auxiliary table the installed release publishes, downloaded or not.
public struct AuxiliaryTableOfficialTable: Equatable, Sendable {
    public let reference: AuxiliaryTableReference
    /// Nil when the metadata is missing or invalid; `metadataProblem` then says why.
    public let manifest: AuxiliaryTableManifest?
    public let metadataProblem: String?
    public let licenseURLs: [URL]
    /// The library resolved the table, so its content matches its metadata.
    public let isInstalled: Bool

    public init(reference: AuxiliaryTableReference, manifest: AuxiliaryTableManifest?,
                metadataProblem: String? = nil, licenseURLs: [URL], isInstalled: Bool) {
        self.reference = reference
        self.manifest = manifest
        self.metadataProblem = metadataProblem
        self.licenseURLs = licenseURLs
        self.isInstalled = isInstalled
    }
}

public enum AuxiliaryTableResolution: Equatable, Sendable {
    case available(AuxiliaryTableLibraryItem)
    /// The reason is shown to the user as it is.
    case unavailable(AuxiliaryTableReference, reason: String)

    public var reference: AuxiliaryTableReference {
        switch self {
        case let .available(item): item.reference
        case let .unavailable(reference, _): reference
        }
    }

    public var item: AuxiliaryTableLibraryItem? {
        if case let .available(item) = self { item } else { nil }
    }
}

/// What a live engine has loaded. It starts over at `unknown` whenever the engine is replaced.
public enum AuxiliaryLoadedTable: Equatable, Sendable {
    case unknown, nothing
    case table(AuxiliaryTableLibraryItem)
}

public struct AuxiliaryTableImportDraft: Sendable {
    public let id: String
    public let stagedTableURL: URL
    public let sourceName: String
    public let rule: AuxiliaryRule
}

public enum AuxiliaryTableLibraryError: LocalizedError, Equatable {
    case invalidSourceName
    case emptyTable
    case unknownTable(String)
    case unknownWordRule(String)
    case cannotRemoveOfficialTable
    case tableInUse
    case stagedTableMissing
    case legacyTableMissing
    case directoryUnreadable
    case releaseUnreadable
    case readOnly
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSourceName: "辅助码表文件名无效。"
        case .emptyTable: "辅助码表不能为空。"
        case let .unknownTable(id): "找不到辅助码表：\(id)"
        case let .unknownWordRule(rule): "辅助码表的取码规则未知：\(rule)"
        case .cannotRemoveOfficialTable: "这里不能删除官方辅助码表。"
        case .tableInUse: "正在使用的辅助码表不能删除，请先切换或停用辅助码。"
        case .stagedTableMissing: "辅助码表临时文件不存在。"
        case .legacyTableMissing: "旧辅助码表文件不存在。"
        case .directoryUnreadable: "无法读取辅助码表目录，请检查文件权限。"
        case .releaseUnreadable: "当前词库版本信息无法读取，暂时不能确定所选的辅助码表。"
        case .readOnly: "当前进程只能读取辅助码表。"
        case let .unavailable(reason): reason
        }
    }
}

/// Official tables come from the active dictionary release, imported ones from `root/tables`.
/// The selected table lives in platform settings; this type never records one.
public final class AuxiliaryTableLibrary: @unchecked Sendable {
    /// Keyboard extensions open the library read-only: nothing is migrated, created or marked.
    public enum Access: Sendable { case readWrite, readOnly }

    /// Written by versions that kept the selection here. Read once, during migration.
    private struct LegacyState: Codable {
        var activeTableID: String?
    }

    private let root: URL
    private let tableRoot: URL
    private let stagingRoot: URL
    private let installationRoot: URL?
    private let legacyRoot: URL?
    private let access: Access
    private let fileManager = FileManager.default
    private let lock = NSLock()

    public init(root: URL, installationRoot: URL? = nil, legacyRoot: URL? = nil, access: Access = .readWrite) {
        self.root = root
        tableRoot = root.appendingPathComponent("tables", isDirectory: true)
        stagingRoot = root.appendingPathComponent(".staging", isDirectory: true)
        self.installationRoot = installationRoot
        self.legacyRoot = legacyRoot
        self.access = access
    }

    /// `directory` is the configuration directory on macOS and the App Group container on iOS.
    public static func configured(directory: URL, access: Access = .readWrite) -> AuxiliaryTableLibrary {
        AuxiliaryTableLibrary(root: directory.appendingPathComponent("dict/auxiliary/imported"),
                              installationRoot: directory.appendingPathComponent("dict"),
                              legacyRoot: directory.appendingPathComponent("auxiliary-tables"),
                              access: access)
    }

    // MARK: - Reading

    /// Every usable table. An unreadable active release hides only the official ones.
    public func items() throws -> [AuxiliaryTableLibraryItem] {
        try lock.withLock {
            adoptLegacyCatalog()
            var items: [AuxiliaryTableLibraryItem] = []
            if let installed = activeRelease() {
                for resource in installed.release.resources where resource.kind == "auxiliary" {
                    let reference = AuxiliaryTableReference(origin: .official, id: resource.id)
                    if let item = try resolveUnlocked(reference).item { items.append(item) }
                }
            }
            items += importedItems()
            return items.sorted {
                let order = $0.manifest.displayName.localizedStandardCompare($1.manifest.displayName)
                return order == .orderedSame ? $0.isOfficial && !$1.isOfficial : order == .orderedAscending
            }
        }
    }

    /// Every table the active release publishes, in manifest order, downloaded or not. Metadata and
    /// license files are required resources, so they are read only once they match the release.
    public func officialTables() -> [AuxiliaryTableOfficialTable] {
        lock.withLock {
            guard let installationRoot, let installed = activeRelease() else { return [] }
            let installation = DictionaryInstallation(root: installationRoot)
            return installed.release.resources.filter { $0.kind == "auxiliary" }.map { resource in
                let reference = AuxiliaryTableReference(origin: .official, id: resource.id)
                var manifest: AuxiliaryTableManifest?
                var problem: String? = "官方码表“\(resource.id)”的元数据缺失或已损坏。"
                for url in installation.verifiedDependencies(of: resource, kind: "metadata", in: installed) {
                    switch readOfficialManifest(reference, at: url) {
                    case let .success(found):
                        manifest = found
                        problem = nil
                    case let .failure(failure): problem = failure.reason
                    }
                    if manifest != nil { break }
                }
                return AuxiliaryTableOfficialTable(
                    reference: reference, manifest: manifest, metadataProblem: problem,
                    licenseURLs: installation.verifiedDependencies(of: resource, kind: "license", in: installed),
                    isInstalled: resolveOfficial(reference).item != nil)
            }
        }
    }

    /// Reads only the referenced table. Nil means the user never selected one.
    public func resolve(_ reference: AuxiliaryTableReference?) throws -> AuxiliaryTableResolution {
        try lock.withLock {
            adoptLegacyCatalog()
            return try resolveUnlocked(reference ?? .defaultTable)
        }
    }

    /// Resolves a selection that may not have been migrated yet, without migrating it.
    public func resolve(stored: AuxiliaryStoredSelection) throws -> AuxiliaryTableResolution {
        try lock.withLock {
            adoptLegacyCatalog()
            switch stored {
            case let .reference(reference):
                return try resolveUnlocked(reference)
            case let .unclassified(id):
                return try resolveUnlocked(try classify(id))
            case .never:
                return try resolveUnlocked(legacyStateID().map { try classify($0) } ?? .defaultTable)
            case let .legacyFile(url, rule):
                return resolveLegacyFile(url, rule: rule)
            case let .invalidLegacyFile(name):
                return .unavailable(.init(origin: .imported, id: name), reason: "旧辅助码表文件名无效。")
            }
        }
    }

    // MARK: - Selecting

    /// Calls `save` only once `reference` resolves and the native parser accepts its table, so one
    /// that cannot be used never replaces the current choice. Nothing is recorded here.
    public func saveSelection<Saved>(
        _ reference: AuxiliaryTableReference,
        inspect: (_ path: String, _ rule: AuxiliaryRule) throws -> Void,
        save: (AuxiliaryTableLibraryItem) throws -> Saved
    ) throws -> Saved {
        switch try resolve(reference) {
        case let .unavailable(_, reason):
            throw AuxiliaryTableLibraryError.unavailable(reason)
        case let .available(item):
            do {
                try inspect(item.tableURL.path, item.manifest.wordRule)
            } catch {
                NSLog("Auxiliary table %@ did not parse: %@", reference.id, String(describing: error))
                throw AuxiliaryTableLibraryError.unavailable(
                    "无法解析辅助码表“\(item.manifest.displayName)”：内容无效或与取码规则不符。")
            }
            return try save(item)
        }
    }

    // MARK: - Writing

    /// The reference a stored selection means, importing a legacy file first. Nil: never selected.
    public func migrate(_ stored: AuxiliaryStoredSelection) throws -> AuxiliaryTableReference? {
        try lock.withLock {
            adoptLegacyCatalog()
            switch stored {
            case let .reference(reference): return reference
            case let .unclassified(id): return try classify(id)
            case .never: return try legacyStateID().map { try classify($0) }
            case let .legacyFile(url, rule): return try migrateLegacyTableUnlocked(at: url, rule: rule).reference
            case .invalidLegacyFile: throw AuxiliaryTableLibraryError.invalidSourceName
            }
        }
    }

    @discardableResult
    public func migrateLegacyTable(at url: URL, rule: AuxiliaryRule) throws -> AuxiliaryTableLibraryItem {
        try lock.withLock {
            adoptLegacyCatalog()
            return try migrateLegacyTableUnlocked(at: url, rule: rule)
        }
    }

    public func stageImport(data: Data, sourceName: String, rule: AuxiliaryRule) throws -> AuxiliaryTableImportDraft {
        try lock.withLock {
            adoptLegacyCatalog()
            return try stageImportUnlocked(data: data, sourceName: sourceName, rule: rule)
        }
    }

    @discardableResult
    public func commitImport(_ draft: AuxiliaryTableImportDraft,
                             stats: AuxiliaryTableImportStats) throws -> AuxiliaryTableLibraryItem {
        try lock.withLock {
            adoptLegacyCatalog()
            return try commitImportUnlocked(draft, stats: stats)
        }
    }

    /// `inUse` is the selection while auxiliary codes or their annotations are on, otherwise nil.
    public func remove(_ reference: AuxiliaryTableReference, inUse: AuxiliaryTableReference?) throws {
        try lock.withLock {
            guard access == .readWrite else { throw AuxiliaryTableLibraryError.readOnly }
            guard reference.origin == .imported else { throw AuxiliaryTableLibraryError.cannotRemoveOfficialTable }
            guard reference != inUse else { throw AuxiliaryTableLibraryError.tableInUse }
            guard isSafeID(reference.id) else { throw AuxiliaryTableLibraryError.unknownTable(reference.id) }
            do {
                try copyLegacyCatalog()
            } catch {
                // The next copy would bring back a table the old directory still holds.
                if let legacyTableRoot, itemExists(legacyTableRoot.appendingPathComponent(reference.id)) { throw error }
            }
            let directory = tableRoot.appendingPathComponent(reference.id, isDirectory: true)
            guard itemExists(directory) else { throw AuxiliaryTableLibraryError.unknownTable(reference.id) }
            try fileManager.removeItem(at: directory)
        }
    }

    // MARK: - Resolution

    private func resolveUnlocked(_ reference: AuxiliaryTableReference) throws -> AuxiliaryTableResolution {
        switch reference.origin {
        case .official: resolveOfficial(reference)
        case .imported: try resolveImported(reference)
        }
    }

    private func activeRelease() -> InstalledDictionaryRelease? {
        guard let installationRoot else { return nil }
        return try? DictionaryInstallation(root: installationRoot).active()
    }

    private func resolveOfficial(_ reference: AuxiliaryTableReference) -> AuxiliaryTableResolution {
        let id = reference.id
        let notDownloaded = AuxiliaryTableResolution.unavailable(reference, reason: "官方码表“\(id)”尚未下载。")
        let damaged = AuxiliaryTableResolution.unavailable(reference, reason: "官方码表“\(id)”已损坏，请重新下载。")
        guard let installationRoot else { return notDownloaded }
        let installation = DictionaryInstallation(root: installationRoot)
        let installed: InstalledDictionaryRelease
        do {
            guard let active = try installation.active() else { return notDownloaded }
            installed = active
        } catch {
            NSLog("Cannot read the active dictionary release: %@", error.localizedDescription)
            return .unavailable(reference, reason: "官方词库版本已损坏，无法读取码表“\(id)”。")
        }
        let resources = installed.release.resources
        guard let resource = resources.first(where: { $0.id == id && $0.kind == "auxiliary" }) else {
            return .unavailable(reference, reason: "当前词库版本不提供官方码表“\(id)”。")
        }
        let descriptors = resource.dependencies.compactMap { dependency in
            resources.first { $0.id == dependency && $0.kind == "metadata" }
        }
        switch installation.officialCondition(of: resource, descriptors: descriptors, in: installed) {
        case .notDownloaded: return notDownloaded
        case let .damaged(reason):
            NSLog("Official auxiliary table %@ is damaged: %@", id, reason)
            return damaged
        case .installed: break
        }
        var failure = AuxiliaryTableResolution.unavailable(reference, reason: "官方码表“\(id)”缺少元数据。")
        for descriptor in descriptors {
            let manifestURL = installed.url(resource: descriptor)
            switch readOfficialManifest(reference, at: manifestURL) {
            case let .success(manifest):
                let resolution = load(reference, manifest: manifest, tableURL: installed.url(resource: resource),
                                      manifestURL: manifestURL)
                if resolution.item != nil { return resolution }
                failure = resolution
            case let .failure(problem): failure = .unavailable(reference, reason: problem.reason)
            }
        }
        return failure
    }

    private func resolveImported(_ reference: AuxiliaryTableReference) throws -> AuxiliaryTableResolution {
        guard isSafeID(reference.id) else { return .unavailable(reference, reason: "辅助码表标识无效。") }
        try requireReadable(tableRoot)
        if let legacyTableRoot, !legacyCatalogAdopted { try requireReadable(legacyTableRoot) }
        guard let directory = importedDirectory(reference.id) else {
            return .unavailable(reference, reason: "导入的码表“\(reference.id)”已缺失。")
        }
        guard isDirectory(directory) else {
            return .unavailable(reference, reason: "导入的码表“\(reference.id)”已损坏。")
        }
        try requireReadable(directory)
        let manifestURL = directory.appendingPathComponent("manifest.json")
        switch readManifest(reference, at: manifestURL, sourceKinds: [.userImport]) {
        case let .success(manifest):
            return load(reference, manifest: manifest, tableURL: directory.appendingPathComponent("table.tsv"),
                        manifestURL: manifestURL)
        case let .failure(problem): return .unavailable(reference, reason: problem.reason)
        }
    }

    /// Why a manifest cannot be used, as shown to the user.
    private struct ManifestProblem: Error { let reason: String }

    private func readOfficialManifest(_ reference: AuxiliaryTableReference,
                                      at url: URL) -> Result<AuxiliaryTableManifest, ManifestProblem> {
        readManifest(reference, at: url, sourceKinds: [.bundled, .officialDownload]).flatMap {
            $0.redistribution == .bundledAudited ? .success($0)
                : .failure(.init(reason: "官方码表“\(reference.id)”的元数据无效。"))
        }
    }

    private func readManifest(_ reference: AuxiliaryTableReference, at url: URL,
                              sourceKinds: [AuxiliaryTableSourceKind]) -> Result<AuxiliaryTableManifest, ManifestProblem> {
        let id = reference.id
        guard isRegularFile(url), let data = try? Data(contentsOf: url) else {
            return .failure(.init(reason: "码表“\(id)”已损坏：元数据缺失。"))
        }
        let manifest: AuxiliaryTableManifest
        do { manifest = try JSONDecoder().decode(AuxiliaryTableManifest.self, from: data) }
        catch let error as AuxiliaryTableLibraryError {
            return .failure(.init(reason: "码表“\(id)”不可用：\(error.localizedDescription)"))
        } catch {
            return .failure(.init(reason: "码表“\(id)”已损坏：元数据无效。"))
        }
        guard manifest.id == id, sourceKinds.contains(manifest.sourceKind) else {
            return .failure(.init(reason: "码表“\(id)”已损坏：元数据无效。"))
        }
        return .success(manifest)
    }

    private func load(_ reference: AuxiliaryTableReference, manifest: AuxiliaryTableManifest,
                      tableURL: URL, manifestURL: URL) -> AuxiliaryTableResolution {
        let id = reference.id
        guard isRegularFile(tableURL), let table = try? Data(contentsOf: tableURL) else {
            return .unavailable(reference, reason: "码表“\(id)”已损坏：文件缺失。")
        }
        guard sha256(table) == manifest.tableSHA256 else {
            return .unavailable(reference, reason: "码表“\(id)”已损坏：内容与元数据摘要不符。")
        }
        return .available(.init(reference: reference, manifest: manifest, tableURL: tableURL, manifestURL: manifestURL))
    }

    private func resolveLegacyFile(_ url: URL, rule: AuxiliaryRule) -> AuxiliaryTableResolution {
        guard isRegularFile(url), let data = try? Data(contentsOf: url), !data.isEmpty else {
            return .unavailable(.init(origin: .imported, id: url.lastPathComponent),
                                reason: "旧辅助码表文件缺失或无法读取。")
        }
        let digest = sha256(data)
        let reference = AuxiliaryTableReference(origin: .imported, id: newImportedID(digest: digest, rule: rule))
        let manifest = userManifest(id: reference.id, sourceName: url.lastPathComponent, rule: rule,
                                    digest: digest, stats: legacyStats(data))
        return .available(.init(reference: reference, manifest: manifest, tableURL: url, manifestURL: nil))
    }

    /// Where an imported table is now: the current directory, or the old one until it is adopted.
    private func importedDirectory(_ id: String) -> URL? {
        importedDirectories().first { $0.lastPathComponent == id }
    }

    private func importedDirectories() -> [URL] {
        var found: [String: URL] = [:]
        var roots = [tableRoot]
        if let legacyTableRoot, !legacyCatalogAdopted { roots.append(legacyTableRoot) }
        for directoryRoot in roots {
            let entries = (try? fileManager.contentsOfDirectory(at: directoryRoot, includingPropertiesForKeys: nil,
                                                                options: [.skipsHiddenFiles])) ?? []
            for entry in entries where found[entry.lastPathComponent] == nil {
                found[entry.lastPathComponent] = directoryRoot.appendingPathComponent(entry.lastPathComponent,
                                                                                    isDirectory: true)
            }
        }
        return found.sorted { $0.key < $1.key }.map(\.value)
    }

    private func importedItems() -> [AuxiliaryTableLibraryItem] {
        importedDirectories().compactMap { directory in
            (try? resolveImported(.init(origin: .imported, id: directory.lastPathComponent)))?.item
        }
    }

    // MARK: - Migration

    private var legacyTableRoot: URL? { legacyRoot?.appendingPathComponent("tables", isDirectory: true) }
    private var legacyMarker: URL { root.appendingPathComponent("legacy-migrated") }
    private var legacyCatalogAdopted: Bool { fileManager.fileExists(atPath: legacyMarker.path) }

    /// A failed copy is not fatal: lookups keep reading the old directory until one succeeds.
    private func adoptLegacyCatalog() {
        do { try copyLegacyCatalog() }
        catch { NSLog("Could not adopt the old auxiliary tables: %@", error.localizedDescription) }
    }

    private func copyLegacyCatalog() throws {
        guard access == .readWrite, let legacyRoot, let legacyTableRoot, legacyRoot != root,
              fileManager.fileExists(atPath: legacyRoot.path), !legacyCatalogAdopted else { return }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: legacyTableRoot.path) {
            try fileManager.createDirectory(at: tableRoot, withIntermediateDirectories: true)
            for name in try fileManager.contentsOfDirectory(atPath: legacyTableRoot.path) where !name.hasPrefix(".") {
                let destination = tableRoot.appendingPathComponent(name)
                guard !itemExists(destination) else { continue }
                let temporary = tableRoot.appendingPathComponent(".\(name)-\(UUID().uuidString).tmp")
                defer { try? fileManager.removeItem(at: temporary) }
                try fileManager.copyItem(at: legacyTableRoot.appendingPathComponent(name), to: temporary)
                try fileManager.moveItem(at: temporary, to: destination)
            }
        }
        try Data().write(to: legacyMarker, options: .atomic)
    }

    /// A damaged record counts as no selection. It is left in place, and an older one is not read
    /// in its stead, because that one may name an outdated table.
    private func legacyStateID() -> String? {
        for directory in [root, legacyRoot].compactMap({ $0 }) {
            let file = directory.appendingPathComponent("state.json")
            guard itemExists(file) else { continue }
            do {
                guard isRegularFile(file) else { throw CocoaError(.fileReadUnknown) }
                return try JSONDecoder().decode(LegacyState.self, from: Data(contentsOf: file)).activeTableID
            } catch {
                NSLog("Ignoring the damaged auxiliary selection record %@: %@", file.path,
                      error.localizedDescription)
                return nil
            }
        }
        return nil
    }

    /// An official ID wins over an imported one, as the versions that saved bare IDs resolved it.
    /// Throws when an unreadable release leaves a bare ID open to both readings.
    private func classify(_ id: String) throws -> AuxiliaryTableReference {
        let prefixed = id.hasPrefix("imported-") || id.hasPrefix("local-")
        var installed: InstalledDictionaryRelease?
        var unreadable: (any Error)?
        if let installationRoot {
            do { installed = try DictionaryInstallation(root: installationRoot).active() }
            catch { unreadable = error }
        }
        if installed?.release.resources.contains(where: { $0.id == id && $0.kind == "auxiliary" }) == true {
            return .init(origin: .official, id: id)
        }
        let present = importedDirectory(id) != nil
        if let unreadable, present, !prefixed {
            NSLog("Cannot tell which auxiliary table %@ names: %@", id, String(describing: unreadable))
            throw AuxiliaryTableLibraryError.releaseUnreadable
        }
        return .init(origin: present || prefixed ? .imported : .official, id: id)
    }

    private func migrateLegacyTableUnlocked(at url: URL, rule: AuxiliaryRule) throws -> AuxiliaryTableLibraryItem {
        guard isRegularFile(url) else { throw AuxiliaryTableLibraryError.legacyTableMissing }
        let data = try Data(contentsOf: url)
        let draft = try stageImportUnlocked(data: data, sourceName: url.lastPathComponent, rule: rule)
        return try commitImportUnlocked(draft, stats: legacyStats(data))
    }

    private func legacyStats(_ data: Data) -> AuxiliaryTableImportStats {
        let count = UInt32(data.split(separator: 10, omittingEmptySubsequences: true).count)
        return .init(read: count, usable: count, skipped: 0)
    }

    // MARK: - Import

    /// An entry with the same content and rule keeps its ID, whatever format that ID has.
    private func importedID(digest: String, rule: AuxiliaryRule) -> String {
        let existing = importedItems().first {
            $0.manifest.tableSHA256 == digest && $0.manifest.wordRule == rule
        }
        return existing?.reference.id ?? newImportedID(digest: digest, rule: rule)
    }

    private func newImportedID(digest: String, rule: AuxiliaryRule) -> String {
        "imported-\(digest.prefix(16))-\(rule.storageKey.replacingOccurrences(of: "_", with: "-"))"
    }

    private func userManifest(id: String, sourceName: String, rule: AuxiliaryRule, digest: String,
                              stats: AuxiliaryTableImportStats) -> AuxiliaryTableManifest {
        AuxiliaryTableManifest(id: id,
                               displayName: URL(fileURLWithPath: sourceName).deletingPathExtension().lastPathComponent,
                               wordRule: rule, tableSHA256: digest, sourceKind: .userImport, sourceName: sourceName,
                               redistribution: .userSupplied, licenseEvidence: "user_supplied_or_unknown",
                               recordCounts: stats)
    }

    private func stageImportUnlocked(data: Data, sourceName: String,
                                     rule: AuxiliaryRule) throws -> AuxiliaryTableImportDraft {
        guard access == .readWrite else { throw AuxiliaryTableLibraryError.readOnly }
        guard !data.isEmpty else { throw AuxiliaryTableLibraryError.emptyTable }
        guard sourceName == URL(fileURLWithPath: sourceName).lastPathComponent, !sourceName.isEmpty,
              !sourceName.contains("\\") else {
            throw AuxiliaryTableLibraryError.invalidSourceName
        }
        let id = importedID(digest: sha256(data), rule: rule)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stagedURL = stagingRoot.appendingPathComponent("\(id)-\(UUID().uuidString).tsv")
        try data.write(to: stagedURL, options: .atomic)
        return AuxiliaryTableImportDraft(id: id, stagedTableURL: stagedURL, sourceName: sourceName, rule: rule)
    }

    private func commitImportUnlocked(_ draft: AuxiliaryTableImportDraft,
                                      stats: AuxiliaryTableImportStats) throws -> AuxiliaryTableLibraryItem {
        guard access == .readWrite else { throw AuxiliaryTableLibraryError.readOnly }
        guard isSafeID(draft.id), isRegularFile(draft.stagedTableURL) else {
            throw AuxiliaryTableLibraryError.stagedTableMissing
        }
        defer { try? fileManager.removeItem(at: draft.stagedTableURL) }
        let data = try Data(contentsOf: draft.stagedTableURL)
        let reference = AuxiliaryTableReference(origin: .imported, id: draft.id)
        if let existing = try resolveImported(reference).item,
           existing.manifest.wordRule == draft.rule, existing.manifest.tableSHA256 == sha256(data) {
            return existing
        }
        try fileManager.createDirectory(at: tableRoot, withIntermediateDirectories: true)
        let temporary = tableRoot.appendingPathComponent(".\(draft.id)-\(UUID().uuidString).tmp", isDirectory: true)
        defer { try? fileManager.removeItem(at: temporary) }
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        let manifest = userManifest(id: draft.id, sourceName: draft.sourceName, rule: draft.rule,
                                    digest: sha256(data), stats: stats)
        try data.write(to: temporary.appendingPathComponent("table.tsv"), options: .atomic)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(manifest).write(to: temporary.appendingPathComponent("manifest.json"), options: .atomic)
        // Only a damaged entry can still occupy this ID, which names this content and rule.
        let destination = tableRoot.appendingPathComponent(draft.id, isDirectory: true)
        if itemExists(destination) { try fileManager.removeItem(at: destination) }
        try fileManager.moveItem(at: temporary, to: destination)
        guard let item = try resolveImported(reference).item else {
            throw AuxiliaryTableLibraryError.unknownTable(draft.id)
        }
        return item
    }

    // MARK: - Files

    private func requireReadable(_ directory: URL) throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        guard fileManager.isReadableFile(atPath: directory.path),
              fileManager.isExecutableFile(atPath: directory.path) else {
            NSLog("Auxiliary table directory is not readable: %@", directory.path)
            throw AuxiliaryTableLibraryError.directoryUnreadable
        }
    }

    /// True for a dangling link too.
    private func itemExists(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)) != nil
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeDirectory
    }

    private func isRegularFile(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeRegular
    }

    private func isSafeID(_ id: String) -> Bool {
        id.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
