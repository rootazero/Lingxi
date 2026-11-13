import CryptoKit
import LingxiDictionaryDistribution
import Foundation

public enum IOSAuxiliaryCompatibility: String, Codable, CaseIterable, Sendable {
    case none
    case ziranma
    case xiaohe
}

public enum IOSAuxiliaryTableSourceKind: String, Codable, Sendable {
    case bundled
    case officialDownload = "official_download"
    case userImported = "user_import"
}

public enum IOSAuxiliaryTableRedistribution: String, Codable, Sendable {
    case bundledAudited = "bundled_audited"
    case userSupplied = "user_supplied"
    case blocked
}

public struct IOSAuxiliaryTableManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let compatibility: IOSAuxiliaryCompatibility
    public let format: String
    public let wordRule: IOSAuxiliaryWordRule
    public let sourceKind: IOSAuxiliaryTableSourceKind
    public let sourceName: String
    public let redistribution: IOSAuxiliaryTableRedistribution
    public let licenseEvidence: String
    public let recordCounts: IOSAuxiliaryImportCounts
    public let tableSHA256: String
    public let provenance: String

    public init(
        schemaVersion: Int = 1, id: String, displayName: String,
        compatibility: IOSAuxiliaryCompatibility, format: String = "lingxi-aux-tsv-v1",
        wordRule: IOSAuxiliaryWordRule, sourceKind: IOSAuxiliaryTableSourceKind,
        sourceName: String, redistribution: IOSAuxiliaryTableRedistribution,
        licenseEvidence: String, recordCounts: IOSAuxiliaryImportCounts,
        tableSHA256: String, provenance: String
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.compatibility = compatibility
        self.format = format
        self.wordRule = wordRule
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.redistribution = redistribution
        self.licenseEvidence = licenseEvidence
        self.recordCounts = recordCounts
        self.tableSHA256 = tableSHA256
        self.provenance = provenance
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case id
        case displayName = "display_name"
        case compatibility
        case format
        case wordRule = "word_rule"
        case sourceKind = "source_kind"
        case sourceName = "source_name"
        case redistribution
        case licenseEvidence = "license_evidence"
        case recordCounts = "record_counts"
        case tableSHA256 = "table_sha256"
        case provenance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        compatibility = try container.decode(IOSAuxiliaryCompatibility.self, forKey: .compatibility)
        format = try container.decode(String.self, forKey: .format)
        wordRule = try IOSAuxiliaryWordRule(named: container.decode(String.self, forKey: .wordRule))
        sourceKind = try container.decode(IOSAuxiliaryTableSourceKind.self, forKey: .sourceKind)
        sourceName = try container.decode(String.self, forKey: .sourceName)
        redistribution = try container.decode(IOSAuxiliaryTableRedistribution.self, forKey: .redistribution)
        licenseEvidence = try container.decode(String.self, forKey: .licenseEvidence)
        recordCounts = try container.decode(IOSAuxiliaryImportCounts.self, forKey: .recordCounts)
        tableSHA256 = try container.decode(String.self, forKey: .tableSHA256)
        provenance = try container.decodeIfPresent(String.self, forKey: .provenance) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(compatibility, forKey: .compatibility)
        try container.encode(format, forKey: .format)
        try container.encode(wordRule.storageKey, forKey: .wordRule)
        try container.encode(sourceKind, forKey: .sourceKind)
        try container.encode(sourceName, forKey: .sourceName)
        try container.encode(redistribution, forKey: .redistribution)
        try container.encode(licenseEvidence, forKey: .licenseEvidence)
        try container.encode(recordCounts, forKey: .recordCounts)
        try container.encode(tableSHA256, forKey: .tableSHA256)
        try container.encode(provenance, forKey: .provenance)
    }
}

public struct IOSAuxiliaryTableLibraryItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let manifest: IOSAuxiliaryTableManifest
    public let tableURL: URL
    public let manifestURL: URL
    public let isBundled: Bool
    public let isDownloaded: Bool
    public var isOfficial: Bool { isBundled || isDownloaded }
    public var sourceKind: IOSAuxiliaryTableSourceKind { isDownloaded ? .officialDownload : manifest.sourceKind }

    public init(manifest: IOSAuxiliaryTableManifest, tableURL: URL, manifestURL: URL, isBundled: Bool, isDownloaded: Bool = false) {
        id = manifest.id
        self.manifest = manifest
        self.tableURL = tableURL
        self.manifestURL = manifestURL
        self.isBundled = isBundled
        self.isDownloaded = isDownloaded
    }
}

public struct IOSAuxiliaryTableLibrarySnapshot: Equatable, Sendable {
    public let items: [IOSAuxiliaryTableLibraryItem]
    public let activeTableID: String?

    public init(items: [IOSAuxiliaryTableLibraryItem], activeTableID: String?) {
        self.items = items
        self.activeTableID = activeTableID
    }
}

public struct IOSAuxiliaryTableImportDraft: Sendable {
    public let id: String
    public let stagedTableURL: URL
    public let sourceName: String
    public let compatibility: IOSAuxiliaryCompatibility
    public let rule: IOSAuxiliaryWordRule

    public init(id: String, stagedTableURL: URL, sourceName: String, compatibility: IOSAuxiliaryCompatibility, rule: IOSAuxiliaryWordRule) {
        self.id = id
        self.stagedTableURL = stagedTableURL
        self.sourceName = sourceName
        self.compatibility = compatibility
        self.rule = rule
    }
}

public enum IOSAuxiliaryTableLibraryError: LocalizedError, Equatable {
    case invalidSourceName
    case emptyTable
    case invalidTableID
    case unknownTable(String)
    case cannotRemoveBundledTable
    case stagedTableMissing
    case legacyTableMissing

    public var errorDescription: String? {
        switch self {
        case .invalidSourceName: "辅助码表文件名无效。"
        case .emptyTable: "辅助码表不能为空。"
        case .invalidTableID: "辅助码表标识无效。"
        case let .unknownTable(id): "找不到辅助码表：\(id)"
        case .cannotRemoveBundledTable: "不能删除内置辅助码表。"
        case .stagedTableMissing: "辅助码表临时文件不存在。"
        case .legacyTableMissing: "旧辅助码表文件不存在。"
        }
    }
}

public final class IOSAuxiliaryTableLibrary: @unchecked Sendable {
    private struct State: Codable { var activeTableID: String? }
    private let root: URL
    private let tableRoot: URL
    private let stagingRoot: URL
    private let stateURL: URL
    private let bundledTable: URL?
    private let bundledManifest: URL?
    private let installationRoot: URL?
    private let legacyRoot: URL?
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(root: URL, bundledTableURL: URL? = nil, bundledManifestURL: URL? = nil, fileManager: FileManager = .default,
                installationRoot: URL? = nil, legacyRoot: URL? = nil) {
        self.root = root
        tableRoot = root.appendingPathComponent("tables", isDirectory: true)
        stagingRoot = root.appendingPathComponent(".staging", isDirectory: true)
        stateURL = root.appendingPathComponent("state.json")
        bundledTable = bundledTableURL
        bundledManifest = bundledManifestURL
        self.fileManager = fileManager
        self.installationRoot = installationRoot
        self.legacyRoot = legacyRoot
    }

    public static func configured(sharedDirectory: URL, bundledDirectory: URL? = nil) -> IOSAuxiliaryTableLibrary {
        IOSAuxiliaryTableLibrary(root: sharedDirectory.appendingPathComponent("dict/auxiliary/imported"),
                                 bundledTableURL: bundledDirectory?.appendingPathComponent("aux-strokes.tsv"),
                                 bundledManifestURL: bundledDirectory?.appendingPathComponent("aux-strokes-manifest.json"),
                                 installationRoot: sharedDirectory.appendingPathComponent("dict"),
                                 legacyRoot: sharedDirectory.appendingPathComponent("auxiliary-tables"))
    }

    public func snapshot() throws -> IOSAuxiliaryTableLibrarySnapshot {
        try lock.withLock { try snapshotUnlocked() }
    }

    public func stageImport(data: Data, sourceName: String, compatibility: IOSAuxiliaryCompatibility, rule: IOSAuxiliaryWordRule) throws -> IOSAuxiliaryTableImportDraft {
        try lock.withLock { try stageImportUnlocked(data: data, sourceName: sourceName, compatibility: compatibility, rule: rule) }
    }

    @discardableResult
    public func commitImport(_ draft: IOSAuxiliaryTableImportDraft, stats: IOSAuxiliaryImportCounts) throws -> IOSAuxiliaryTableLibrarySnapshot {
        try lock.withLock { try commitImportUnlocked(draft, stats: stats) }
    }

    @discardableResult
    public func migrateLegacyTable(at url: URL, rule: IOSAuxiliaryWordRule) throws -> IOSAuxiliaryTableLibrarySnapshot {
        try lock.withLock {
            guard isRegularFile(url) else { throw IOSAuxiliaryTableLibraryError.legacyTableMissing }
            let data = try Data(contentsOf: url)
            let draft = try stageImportUnlocked(data: data, sourceName: url.lastPathComponent, compatibility: .none, rule: rule)
            let count = UInt32(data.split(separator: 10, omittingEmptySubsequences: true).count)
            return try commitImportUnlocked(draft, stats: IOSAuxiliaryImportCounts(read: count, usable: count, skipped: 0))
        }
    }

    @discardableResult
    public func select(_ id: String) throws -> IOSAuxiliaryTableLibrarySnapshot {
        try lock.withLock {
            guard isSafeID(id), (try snapshotUnlocked()).items.contains(where: { $0.id == id }) else {
                throw IOSAuxiliaryTableLibraryError.unknownTable(id)
            }
            try saveState(State(activeTableID: id))
            return try snapshotUnlocked()
        }
    }

    @discardableResult
    public func remove(_ id: String) throws -> IOSAuxiliaryTableLibrarySnapshot {
        try lock.withLock {
            let current = try snapshotUnlocked()
            guard let item = current.items.first(where: { $0.id == id }) else { throw IOSAuxiliaryTableLibraryError.unknownTable(id) }
            guard !item.isOfficial else { throw IOSAuxiliaryTableLibraryError.cannotRemoveBundledTable }
            try fileManager.removeItem(at: item.tableURL.deletingLastPathComponent())
            if try loadState().activeTableID == id { try saveState(State(activeTableID: nil)) }
            return try snapshotUnlocked()
        }
    }

    private func snapshotUnlocked() throws -> IOSAuxiliaryTableLibrarySnapshot {
        try migrateLegacyCatalog()
        var items: [IOSAuxiliaryTableLibraryItem] = []
        if let installationRoot, let installed = try DictionaryInstallation(root: installationRoot).active() {
            for resource in installed.release.resources where resource.kind == "auxiliary" {
                for dependency in resource.dependencies {
                    guard let metadata = installed.release.resources.first(where: { $0.id == dependency && $0.kind == "metadata" }),
                          let item = loadItem(tableURL: installed.url(resource: resource), manifestURL: installed.url(resource: metadata), isBundled: true),
                          item.id == resource.id, item.manifest.redistribution == .bundledAudited else { continue }
                    items.append(IOSAuxiliaryTableLibraryItem(manifest: item.manifest, tableURL: item.tableURL, manifestURL: item.manifestURL,
                                                             isBundled: false, isDownloaded: true))
                    break
                }
            }
        }
        if let bundledTable, let bundledManifest, let item = loadItem(tableURL: bundledTable, manifestURL: bundledManifest, isBundled: true),
           !items.contains(where: { $0.id == item.id }) {
            items.append(item)
        }
        if fileManager.fileExists(atPath: tableRoot.path), let directories = try? fileManager.contentsOfDirectory(at: tableRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for directory in directories where isDirectory(directory) {
                let tableURL = directory.appendingPathComponent("table.tsv")
                let manifestURL = directory.appendingPathComponent("manifest.json")
                if let item = loadItem(tableURL: tableURL, manifestURL: manifestURL, isBundled: false), directory.lastPathComponent == item.id {
                    items.append(item)
                }
            }
        }
        items.sort { $0.manifest.displayName.localizedStandardCompare($1.manifest.displayName) == .orderedAscending }
        let activeID = try loadState().activeTableID.flatMap { id in items.contains(where: { $0.id == id }) ? id : nil } ?? items.first(where: { $0.isOfficial })?.id
        return IOSAuxiliaryTableLibrarySnapshot(items: items, activeTableID: activeID)
    }

    private func migrateLegacyCatalog() throws {
        guard let legacyRoot, legacyRoot != root else { return }
        let marker = root.appendingPathComponent("legacy-migrated")
        guard !fileManager.fileExists(atPath: marker.path) else { return }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["tables", "state.json"] {
            let source = legacyRoot.appendingPathComponent(name)
            let destination = root.appendingPathComponent(name)
            if fileManager.fileExists(atPath: source.path), !fileManager.fileExists(atPath: destination.path) {
                try fileManager.copyItem(at: source, to: destination)
            }
        }
        try Data().write(to: marker, options: .atomic)
    }

    private func loadItem(tableURL: URL, manifestURL: URL, isBundled: Bool) -> IOSAuxiliaryTableLibraryItem? {
        guard isRegularFile(tableURL), isRegularFile(manifestURL), let manifestData = try? Data(contentsOf: manifestURL), let manifest = try? JSONDecoder().decode(IOSAuxiliaryTableManifest.self, from: manifestData), isSafeID(manifest.id), manifest.sourceKind == (isBundled ? .bundled : .userImported), let tableData = try? Data(contentsOf: tableURL), sha256(tableData) == manifest.tableSHA256 else { return nil }
        return IOSAuxiliaryTableLibraryItem(manifest: manifest, tableURL: tableURL, manifestURL: manifestURL, isBundled: isBundled)
    }

    private func stageImportUnlocked(data: Data, sourceName: String, compatibility: IOSAuxiliaryCompatibility, rule: IOSAuxiliaryWordRule) throws -> IOSAuxiliaryTableImportDraft {
        try migrateLegacyCatalog()
        guard !data.isEmpty else { throw IOSAuxiliaryTableLibraryError.emptyTable }
        guard sourceName == URL(fileURLWithPath: sourceName).lastPathComponent, !sourceName.isEmpty, !sourceName.contains("\\") else { throw IOSAuxiliaryTableLibraryError.invalidSourceName }
        let id = "imported-\(compatibility.rawValue)-\(sha256(data).prefix(16))"
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stagedURL = stagingRoot.appendingPathComponent("\(id)-\(UUID().uuidString).tsv")
        try data.write(to: stagedURL, options: .atomic)
        return IOSAuxiliaryTableImportDraft(id: id, stagedTableURL: stagedURL, sourceName: sourceName, compatibility: compatibility, rule: rule)
    }

    private func commitImportUnlocked(_ draft: IOSAuxiliaryTableImportDraft, stats: IOSAuxiliaryImportCounts) throws -> IOSAuxiliaryTableLibrarySnapshot {
        try migrateLegacyCatalog()
        guard isSafeID(draft.id), isRegularFile(draft.stagedTableURL) else { throw IOSAuxiliaryTableLibraryError.stagedTableMissing }
        let data = try Data(contentsOf: draft.stagedTableURL)
        try fileManager.createDirectory(at: tableRoot, withIntermediateDirectories: true)
        let resourceURL = tableRoot.appendingPathComponent(draft.id, isDirectory: true)
        if fileManager.fileExists(atPath: resourceURL.path) {
            try? fileManager.removeItem(at: draft.stagedTableURL)
            return try snapshotUnlocked()
        }
        let temporaryResourceURL = tableRoot.appendingPathComponent(".\(draft.id)-\(UUID().uuidString).tmp", isDirectory: true)
        let tableURL = temporaryResourceURL.appendingPathComponent("table.tsv")
        let manifestURL = temporaryResourceURL.appendingPathComponent("manifest.json")
        try fileManager.createDirectory(at: temporaryResourceURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: temporaryResourceURL); try? fileManager.removeItem(at: draft.stagedTableURL) }
        let manifest = IOSAuxiliaryTableManifest(id: draft.id, displayName: URL(fileURLWithPath: draft.sourceName).deletingPathExtension().lastPathComponent, compatibility: draft.compatibility, wordRule: draft.rule, sourceKind: .userImported, sourceName: draft.sourceName, redistribution: .userSupplied, licenseEvidence: "user_supplied_or_unknown", recordCounts: stats, tableSHA256: sha256(data), provenance: "user_import")
        try data.write(to: tableURL, options: .atomic)
        try encoded(manifest).write(to: manifestURL, options: .atomic)
        try fileManager.moveItem(at: temporaryResourceURL, to: resourceURL)
        return try snapshotUnlocked()
    }

    private func loadState() throws -> State {
        guard isRegularFile(stateURL) else { return State(activeTableID: nil) }
        return try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
    }

    private func saveState(_ state: State) throws {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try encoded(state).write(to: stateURL, options: .atomic)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]; return try encoder.encode(value)
    }

    private func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func isSafeID(_ id: String) -> Bool { id.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil }
    private func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

private extension IOSAuxiliaryWordRule {
    var storageKey: String {
        switch self { case .none: "none"; case .firstLast: "first_last"; case .stroke: "stroke" }
    }

    init(named value: String) throws {
        switch value {
        case "none": self = .none
        case "first_last": self = .firstLast
        case "stroke": self = .stroke
        default: throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "unsupported auxiliary word rule"))
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T { lock(); defer { unlock() }; return try body() }
}
