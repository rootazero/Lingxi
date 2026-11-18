import CryptoKit
import Foundation
import LingxiDictionaryStorage

public enum AuxiliaryCompatibility: String, Codable, CaseIterable, Sendable {
    case none
    case ziranma
    case xiaohe

    public var displayName: String {
        switch self {
        case .none: "通用辅助码"
        case .ziranma: "自然码兼容"
        case .xiaohe: "小鹤兼容"
        }
    }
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

public struct AuxiliaryTableManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let compatibility: AuxiliaryCompatibility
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
        compatibility: AuxiliaryCompatibility,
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
        self.compatibility = compatibility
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
        case compatibility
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
        compatibility = try container.decode(AuxiliaryCompatibility.self, forKey: .compatibility)
        format = try container.decode(String.self, forKey: .format)
        let rawRule = try container.decode(String.self, forKey: .wordRule)
        wordRule = AuxiliaryRule.named(rawRule)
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
        try container.encode(compatibility, forKey: .compatibility)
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
    public let id: String
    public let manifest: AuxiliaryTableManifest
    public let tableURL: URL
    public let manifestURL: URL
    public let isBundled: Bool
    public let isDownloaded: Bool
    public var isOfficial: Bool { isBundled || isDownloaded }
    public var sourceKind: AuxiliaryTableSourceKind { isDownloaded ? .officialDownload : manifest.sourceKind }

    public init(manifest: AuxiliaryTableManifest, tableURL: URL, manifestURL: URL, isBundled: Bool, isDownloaded: Bool = false) {
        id = manifest.id
        self.manifest = manifest
        self.tableURL = tableURL
        self.manifestURL = manifestURL
        self.isBundled = isBundled
        self.isDownloaded = isDownloaded
    }
}

public struct AuxiliaryTableLibrarySnapshot: Equatable, Sendable {
    public let items: [AuxiliaryTableLibraryItem]
    public let activeTableID: String?

    public init(items: [AuxiliaryTableLibraryItem], activeTableID: String?) {
        self.items = items
        self.activeTableID = activeTableID
    }
}

public struct AuxiliaryTableImportDraft: Sendable {
    public let id: String
    public let stagedTableURL: URL
    public let sourceName: String
    public let compatibility: AuxiliaryCompatibility
    public let rule: AuxiliaryRule

    public init(id: String, stagedTableURL: URL, sourceName: String, compatibility: AuxiliaryCompatibility, rule: AuxiliaryRule) {
        self.id = id
        self.stagedTableURL = stagedTableURL
        self.sourceName = sourceName
        self.compatibility = compatibility
        self.rule = rule
    }
}

public enum AuxiliaryTableLibraryError: LocalizedError, Equatable {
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

public final class AuxiliaryTableLibrary: @unchecked Sendable {
    private struct State: Codable {
        var activeTableID: String?
    }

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

    public init(root: URL, bundledTable: URL? = nil, bundledManifest: URL? = nil,
                installationRoot: URL? = nil, legacyRoot: URL? = nil, fileManager: FileManager = .default) {
        self.root = root
        tableRoot = root.appendingPathComponent("tables", isDirectory: true)
        stagingRoot = root.appendingPathComponent(".staging", isDirectory: true)
        stateURL = root.appendingPathComponent("state.json")
        self.bundledTable = bundledTable
        self.bundledManifest = bundledManifest
        self.installationRoot = installationRoot
        self.legacyRoot = legacyRoot
        self.fileManager = fileManager
    }

    public static func configured(configurationDirectory: URL, bundle: Bundle = .main) -> AuxiliaryTableLibrary {
        AuxiliaryTableLibrary(
            root: configurationDirectory.appendingPathComponent("dict/auxiliary/imported"),
            bundledTable: bundle.url(forResource: "aux-strokes", withExtension: "tsv")
                ?? bundle.url(forResource: "aux-strokes", withExtension: "tsv", subdirectory: "Dictionaries"),
            bundledManifest: bundle.url(forResource: "aux-strokes-manifest", withExtension: "json")
                ?? bundle.url(forResource: "aux-strokes-manifest", withExtension: "json", subdirectory: "Dictionaries"),
            installationRoot: configurationDirectory.appendingPathComponent("dict"),
            legacyRoot: configurationDirectory.appendingPathComponent("auxiliary-tables"))
    }

    public func snapshot() throws -> AuxiliaryTableLibrarySnapshot {
        try lock.withLock { try snapshotUnlocked() }
    }

    public func stageImport(data: Data, sourceName: String, compatibility: AuxiliaryCompatibility, rule: AuxiliaryRule) throws -> AuxiliaryTableImportDraft {
        try lock.withLock { try stageImportUnlocked(data: data, sourceName: sourceName, compatibility: compatibility, rule: rule) }
    }

    @discardableResult
    public func commitImport(_ draft: AuxiliaryTableImportDraft, stats: AuxiliaryTableImportStats) throws -> AuxiliaryTableLibrarySnapshot {
        try lock.withLock { try commitImportUnlocked(draft, stats: stats) }
    }

    @discardableResult
    public func migrateLegacyTable(at url: URL, rule: AuxiliaryRule) throws -> AuxiliaryTableLibrarySnapshot {
        try lock.withLock {
            guard isRegularFile(url) else { throw AuxiliaryTableLibraryError.legacyTableMissing }
            let data = try Data(contentsOf: url)
            let draft = try stageImportUnlocked(data: data, sourceName: url.lastPathComponent, compatibility: .none, rule: rule)
            let count = UInt32(data.split(separator: 10, omittingEmptySubsequences: true).count)
            return try commitImportUnlocked(draft, stats: AuxiliaryTableImportStats(read: count, usable: count, skipped: 0))
        }
    }

    @discardableResult
    public func select(_ id: String) throws -> AuxiliaryTableLibrarySnapshot {
        try lock.withLock {
            guard isSafeID(id), (try snapshotUnlocked()).items.contains(where: { $0.id == id }) else {
                throw AuxiliaryTableLibraryError.unknownTable(id)
            }
            try saveState(State(activeTableID: id))
            return try snapshotUnlocked()
        }
    }

    @discardableResult
    public func remove(_ id: String) throws -> AuxiliaryTableLibrarySnapshot {
        try lock.withLock {
            let current = try snapshotUnlocked()
            guard let item = current.items.first(where: { $0.id == id }) else { throw AuxiliaryTableLibraryError.unknownTable(id) }
            guard !item.isOfficial else { throw AuxiliaryTableLibraryError.cannotRemoveBundledTable }
            try fileManager.removeItem(at: item.tableURL.deletingLastPathComponent())
            if try loadState().activeTableID == id { try saveState(State(activeTableID: nil)) }
            return try snapshotUnlocked()
        }
    }

    private func snapshotUnlocked() throws -> AuxiliaryTableLibrarySnapshot {
        try migrateLegacyLibrary()
        var items: [AuxiliaryTableLibraryItem] = []
        if let installationRoot {
            let installation = DictionaryInstallation(root: installationRoot)
            if let installed = try? installation.active() {
                let bound = (try? installation.boundOfficialResources(in: installed, kinds: ["auxiliary", "metadata"])) ?? []
                for resource in installed.release.resources where resource.kind == "auxiliary" && bound.contains(resource.id) {
                    for dependency in resource.dependencies where bound.contains(dependency) {
                        guard let descriptor = installed.release.resources.first(where: { $0.id == dependency && $0.kind == "metadata" }),
                              let item = loadItem(tableURL: installed.url(resource: resource),
                                                  manifestURL: installed.url(resource: descriptor), isBundled: false, isDownloaded: true),
                              item.id == resource.id, item.manifest.redistribution == .bundledAudited else { continue }
                        items.append(item)
                        break
                    }
                }
            }
        }
        if let bundledTable, let bundledManifest, let item = loadItem(tableURL: bundledTable, manifestURL: bundledManifest, isBundled: true),
           !items.contains(where: { $0.id == item.id }) {
            items.append(item)
        }
        if fileManager.fileExists(atPath: tableRoot.path),
           let directories = try? fileManager.contentsOfDirectory(at: tableRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for directory in directories where directory.lastPathComponent != ".staging" && isDirectory(directory) {
                let tableURL = directory.appendingPathComponent("table.tsv")
                let manifestURL = directory.appendingPathComponent("manifest.json")
                if let item = loadItem(tableURL: tableURL, manifestURL: manifestURL, isBundled: false), directory.lastPathComponent == item.id {
                    items.append(item)
                }
            }
        }
        items.sort { $0.manifest.displayName.localizedStandardCompare($1.manifest.displayName) == .orderedAscending }
        let activeID = try loadState().activeTableID.flatMap { id in items.contains(where: { $0.id == id }) ? id : nil }
            ?? items.first(where: { $0.isOfficial })?.id
        return AuxiliaryTableLibrarySnapshot(items: items, activeTableID: activeID)
    }

    private func loadItem(tableURL: URL, manifestURL: URL, isBundled: Bool, isDownloaded: Bool = false) -> AuxiliaryTableLibraryItem? {
        guard isRegularFile(tableURL), isRegularFile(manifestURL),
              let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(AuxiliaryTableManifest.self, from: manifestData),
              isSafeID(manifest.id),
              (isDownloaded ? [.bundled, .officialDownload].contains(manifest.sourceKind)
                  : manifest.sourceKind == (isBundled ? .bundled : .userImport)),
              let tableData = try? Data(contentsOf: tableURL),
              sha256(tableData) == manifest.tableSHA256 else { return nil }
        return AuxiliaryTableLibraryItem(manifest: manifest, tableURL: tableURL, manifestURL: manifestURL,
                                         isBundled: isBundled, isDownloaded: isDownloaded)
    }

    private func migrateLegacyLibrary() throws {
        guard let legacyRoot else { return }
        let marker = root.appendingPathComponent("legacy-migrated")
        guard !fileManager.fileExists(atPath: marker.path) else { return }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let oldTables = legacyRoot.appendingPathComponent("tables")
        if fileManager.fileExists(atPath: oldTables.path) {
            try fileManager.createDirectory(at: tableRoot, withIntermediateDirectories: true)
            for old in try fileManager.contentsOfDirectory(at: oldTables, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                let destination = tableRoot.appendingPathComponent(old.lastPathComponent)
                if !fileManager.fileExists(atPath: destination.path) { try fileManager.copyItem(at: old, to: destination) }
            }
        }
        let oldState = legacyRoot.appendingPathComponent("state.json")
        if !fileManager.fileExists(atPath: stateURL.path), fileManager.fileExists(atPath: oldState.path) {
            try fileManager.copyItem(at: oldState, to: stateURL)
        }
        try Data().write(to: marker, options: .atomic)
    }

    private func stageImportUnlocked(data: Data, sourceName: String, compatibility: AuxiliaryCompatibility, rule: AuxiliaryRule) throws -> AuxiliaryTableImportDraft {
        guard !data.isEmpty else { throw AuxiliaryTableLibraryError.emptyTable }
        guard sourceName == URL(fileURLWithPath: sourceName).lastPathComponent, !sourceName.isEmpty, !sourceName.contains("\\") else {
            throw AuxiliaryTableLibraryError.invalidSourceName
        }
        let id = "imported-\(compatibility.rawValue)-\(sha256(data).prefix(16))"
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stagedURL = stagingRoot.appendingPathComponent("\(id)-\(UUID().uuidString).tsv")
        try data.write(to: stagedURL, options: .atomic)
        return AuxiliaryTableImportDraft(id: id, stagedTableURL: stagedURL, sourceName: sourceName, compatibility: compatibility, rule: rule)
    }

    private func commitImportUnlocked(_ draft: AuxiliaryTableImportDraft, stats: AuxiliaryTableImportStats) throws -> AuxiliaryTableLibrarySnapshot {
        guard isSafeID(draft.id), isRegularFile(draft.stagedTableURL) else { throw AuxiliaryTableLibraryError.stagedTableMissing }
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
        defer {
            try? fileManager.removeItem(at: temporaryResourceURL)
            try? fileManager.removeItem(at: draft.stagedTableURL)
        }
        let manifest = AuxiliaryTableManifest(id: draft.id,
                                               displayName: URL(fileURLWithPath: draft.sourceName).deletingPathExtension().lastPathComponent,
                                               compatibility: draft.compatibility,
                                               wordRule: draft.rule,
                                               tableSHA256: sha256(data),
                                               sourceKind: .userImport,
                                               sourceName: draft.sourceName,
                                               redistribution: .userSupplied,
                                               licenseEvidence: "user_supplied_or_unknown",
                                               recordCounts: stats)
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(value)
    }

    private func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private func isSafeID(_ id: String) -> Bool {
        id.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
