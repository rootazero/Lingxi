import Foundation
import LingxiDictionaryStorage

public struct DictionaryLibraryItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let url: URL
    public let isBundled: Bool
    fileprivate let sourceFilename: String?

    public init(id: String, name: String, url: URL, isBundled: Bool = false) {
        self.init(id: id, name: name, url: url, isBundled: isBundled, sourceFilename: nil)
    }

    fileprivate init(id: String, name: String, url: URL, isBundled: Bool, sourceFilename: String?) {
        self.id = id
        self.name = name
        self.url = url
        self.isBundled = isBundled
        self.sourceFilename = sourceFilename
    }
}

public struct DictionaryLibrarySnapshot: Equatable, Sendable {
    public let base: [DictionaryLibraryItem]
    public let extensions: [DictionaryLibraryItem]
    public let activeBaseID: String
    public let enabledExtensionIDs: Set<String>

    public init(
        base: [DictionaryLibraryItem],
        extensions: [DictionaryLibraryItem],
        activeBaseID: String,
        enabledExtensionIDs: Set<String>
    ) {
        self.base = base
        self.extensions = extensions
        self.activeBaseID = activeBaseID
        self.enabledExtensionIDs = enabledExtensionIDs
    }
}

public struct DictionaryLibraryPaths: Equatable, Sendable {
    public let base: String
    public let baseIsBundled: Bool
    public let extensions: [String]

    public init(base: String, baseIsBundled: Bool, extensions: [String]) {
        self.base = base
        self.baseIsBundled = baseIsBundled
        self.extensions = extensions
    }
}

public enum DictionaryLibraryError: LocalizedError {
    case invalidFile
    case missingBase
    case unknownDictionary(String)
    case cannotReplaceActiveBase
    case exportDestinationMissing
    case invalidImportedIdentity(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFile: return "请选择 .lx 词库文件。"
        case .missingBase: return "基础词库不能为空。"
        case let .unknownDictionary(id): return "找不到词库：\(id)"
        case .cannotReplaceActiveBase: return "无法替换当前生效的基础词库。"
        case .exportDestinationMissing: return "导出目录不可用。"
        case let .invalidImportedIdentity(id): return "词库标识不安全：\(id)"
        }
    }
}

/// 管理用户词库文件和启用状态；基础层单选，扩展层多选。
public final class DictionaryLibrary: @unchecked Sendable {
    public static let shared = DictionaryLibrary()

    private struct State: Codable {
        var activeBaseID: String?
        var enabledExtensionIDs: [String]
        // 用户扩展默认关闭，官方扩展默认开启；单独记录显式关闭的官方扩展。
        var disabledBundledExtensionIDs: [String]?
    }

    private let root: URL
    private let baseRoot: URL
    private let extensionRoot: URL
    private let stateURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(
        root: URL? = nil,
        fileManager: FileManager = .default
    ) {
        let support = root ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lingxi", isDirectory: true)
            .appendingPathComponent("dict", isDirectory: true)
        self.root = support
        self.baseRoot = support.appendingPathComponent("base/imported", isDirectory: true)
        self.extensionRoot = support.appendingPathComponent("extensions/imported", isDirectory: true)
        self.stateURL = support.appendingPathComponent("state.json", isDirectory: false)
        self.fileManager = fileManager
    }

    public func snapshot(bundledSeed: URL? = nil, bundledDomain: URL? = nil) throws -> DictionaryLibrarySnapshot {
        try lock.withLock {
            try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
        }
    }

    public func paths(bundledSeed: URL? = nil, bundledDomain: URL? = nil) throws -> DictionaryLibraryPaths {
        let snapshot = try snapshot(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
        guard let base = snapshot.base.first(where: { $0.id == snapshot.activeBaseID }) else {
            throw DictionaryLibraryError.missingBase
        }
        let extensions = snapshot.extensions
            .filter { snapshot.enabledExtensionIDs.contains($0.id) }
            .map(\.url.path)
        return DictionaryLibraryPaths(
            base: base.url.path,
            baseIsBundled: base.isBundled,
            extensions: extensions
        )
    }

    @discardableResult
    public func importBase(from source: URL, bundledSeed: URL? = nil, bundledDomain: URL? = nil,
                           license: String = "unknown", attribution: String = "unknown",
                           validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> DictionaryLibrarySnapshot {
        try lock.withLock {
            try migrateLegacy()
            let state = try loadState()
            let installation = DictionaryInstallation(root: root.resolvingSymlinksInPath())
            let record = try copyAndRegister(source, kind: "base", in: installation,
                license: license, attribution: attribution, validate: validate)
            let activeBaseID = state.activeBaseID ?? (bundledSeed == nil ? record.id : "bundled-seed")
            if activeBaseID == record.id {
                try setRegisteredBase(record.id, in: installation)
            }
            try saveState(State(
                activeBaseID: activeBaseID,
                enabledExtensionIDs: state.enabledExtensionIDs,
                disabledBundledExtensionIDs: state.disabledBundledExtensionIDs
            ))
            return try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
        }
    }

    @discardableResult
    public func importExtension(from source: URL, bundledSeed: URL? = nil, bundledDomain: URL? = nil,
                                license: String = "unknown", attribution: String = "unknown",
                                validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> DictionaryLibrarySnapshot {
        try lock.withLock {
            try migrateLegacy()
            let installation = DictionaryInstallation(root: root.resolvingSymlinksInPath())
            _ = try copyAndRegister(source, kind: "extension", in: installation,
                license: license, attribution: attribution, validate: validate)
            return try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
        }
    }

    private func copyAndRegister(_ source: URL, kind: String, in installation: DictionaryInstallation,
                                 license: String, attribution: String,
                                 validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> DictionaryImportedResource {
        try self.validate(source)
        try prepareDirectories()
        // The native catalog uses the physical basename, not the source filename.
        let id = "import-\(UUID().uuidString.lowercased())"
        let relativePath = "\(kind == "base" ? "base" : "extensions")/imported/\(id).lx"
        let destination = installation.root.appendingPathComponent(relativePath)
        try fileManager.copyItem(at: source.resolvingSymlinksInPath(), to: destination)
        do {
            return try installation.backfillUserImport(id: id, kind: kind, relativePath: relativePath,
                sourceFilename: source.lastPathComponent, license: license, attribution: attribution, validate: validate)
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    private func setRegisteredBase(_ id: String?, in installation: DictionaryInstallation) throws {
        var selection = try installation.selection()
        guard selection.selectedBaseID != id else { return }
        selection.selectedBaseID = id
        try installation.setSelection(selection)
    }

    /// Upgrade old filename selections once, on the owning host's startup path.
    public func backfillLegacyImports(validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws {
        try lock.withLock {
            let marker = root.appendingPathComponent("legacy-library-imports-registered")
            try migrateLegacy()
            let installation = DictionaryInstallation(root: root.resolvingSymlinksInPath())
            // The migration marker skips migrateLegacy's own check, so the import parents are verified
            // here before any record, selection, or state write.
            try validateImportDirectories(in: installation)
            // Earlier builds could write the marker while still registering unsafe basenames.
            let byID = Dictionary(grouping: try installation.importedResources(), by: \.id)
            for id in byID.keys.sorted() {
                guard let matches = byID[id], let existing = matches.first, existing.provenance == .user,
                      matches.allSatisfy({ $0 == existing }),
                      !Self.isNativeFilename(URL(fileURLWithPath: existing.path).lastPathComponent),
                      installation.importReceiptMatches(existing) else { continue }
                try withNativePayload(path: existing.path, id: id, in: installation) { path in
                    try installation.rebindUserImport(existing, to: path)
                }
            }
            guard !fileManager.fileExists(atPath: marker.path) else { return }
            let existing = try installation.importedResources()
            var state = try loadState()
            var selection = try installation.selection()
            let previousSelection = selection
            var hasPendingImports = false
            for (kind, directory, prefix) in [("base", baseRoot, "base"), ("extension", extensionRoot, "extensions")] {
                for item in try items(in: directory, bundled: false) {
                    let path = "\(prefix)/imported/\(item.id)"
                    let record: DictionaryImportedResource
                    if let registered = existing.first(where: { ($0.path == path || $0.sourceRelativePath == path) && $0.kind == kind }) {
                        guard installation.importReceiptMatches(registered) else {
                            hasPendingImports = true
                            continue
                        }
                        record = registered
                    } else {
                        do {
                            let id = "import-\(UUID().uuidString.lowercased())"
                            record = try withNativePayload(path: path, id: id, in: installation) { nativePath in
                                try installation.backfillUserImport(id: id, kind: kind, relativePath: nativePath,
                                    sourceFilename: item.id, sourceRelativePath: path, validate: validate)
                            }
                        } catch {
                            hasPendingImports = true
                            NSLog("Could not register legacy dictionary %@: %@", item.url.path, error.localizedDescription)
                            continue
                        }
                    }
                    if kind == "base", state.activeBaseID == item.id {
                        state.activeBaseID = record.id
                        selection.selectedBaseID = record.id
                    } else if kind == "extension", state.enabledExtensionIDs.contains(item.id) {
                        state.enabledExtensionIDs.removeAll { $0 == item.id }
                        selection.enabledExtensionIDs.insert(record.id)
                    }
                }
            }
            if selection != previousSelection { try installation.setSelection(selection) }
            try saveState(state)
            // Keep successful remaps, but do not mistake an I/O or validation failure for completion.
            if !hasPendingImports { try Data().write(to: marker, options: .atomic) }
        }
    }

    /// Transfer the historical default-on domain preference for the effective source only.
    public func adoptMigratedDomain(_ id: String, replacing previousID: String? = nil) throws {
        try lock.withLock {
            try migrateLegacy()
            let installation = DictionaryInstallation(root: root)
            var selection = try installation.selection()
            let disabled = try loadState().disabledBundledExtensionIDs ?? []
            let previousSelection = selection
            if let previousID, previousID != id { selection.enabledExtensionIDs.remove(previousID) }
            if !disabled.contains("bundled-domain") { selection.enabledExtensionIDs.insert(id) }
            if selection != previousSelection { try installation.setSelection(selection) }
        }
    }

    @discardableResult
    public func selectBase(_ id: String, bundledSeed: URL? = nil, bundledDomain: URL? = nil) throws -> DictionaryLibrarySnapshot {
        try lock.withLock {
            let state = try loadState()
            let current = try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
            guard current.base.contains(where: { $0.id == id }) else { throw DictionaryLibraryError.unknownDictionary(id) }
            let installation = DictionaryInstallation(root: root)
            let registered = try installation.importedResources().contains { $0.id == id && $0.kind == "base" }
            try setRegisteredBase(registered ? id : nil, in: installation)
            try saveState(State(
                activeBaseID: id,
                enabledExtensionIDs: Array(current.enabledExtensionIDs),
                disabledBundledExtensionIDs: state.disabledBundledExtensionIDs
            ))
            return try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
        }
    }

    @discardableResult
    public func setExtensionEnabled(
        _ id: String,
        enabled: Bool,
        bundledSeed: URL? = nil,
        bundledDomain: URL? = nil
    ) throws -> DictionaryLibrarySnapshot {
        try lock.withLock {
            let state = try loadState()
            let current = try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
            guard let item = current.extensions.first(where: { $0.id == id }) else {
                throw DictionaryLibraryError.unknownDictionary(id)
            }
            var enabledIDs = current.enabledExtensionIDs
            var disabledBundledIDs = Set(state.disabledBundledExtensionIDs ?? [])
            if enabled {
                enabledIDs.insert(id)
                disabledBundledIDs.remove(id)
                if id == "official-domain" { disabledBundledIDs.remove("bundled-domain") }
            } else {
                enabledIDs.remove(id)
                if item.isBundled { disabledBundledIDs.insert(id) }
            }
            let installation = DictionaryInstallation(root: root)
            if (try? installation.importedResources())?.contains(where: { $0.id == id && $0.kind == "extension" }) == true {
                var selection = try installation.selection()
                if enabled { selection.enabledExtensionIDs.insert(id) }
                else { selection.enabledExtensionIDs.remove(id) }
                try installation.setSelection(selection)
            }
            try saveState(State(
                activeBaseID: state.activeBaseID,
                enabledExtensionIDs: Array(enabledIDs).sorted(),
                disabledBundledExtensionIDs: Array(disabledBundledIDs).sorted()
            ))
            return try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
        }
    }

    public func exportBase(to destination: URL, bundledSeed: URL? = nil) throws {
        let paths = try paths(bundledSeed: bundledSeed)
        try exportFile(URL(fileURLWithPath: paths.base), to: destination)
    }

    public func exportExtensions(to directory: URL, bundledSeed: URL? = nil, bundledDomain: URL? = nil) throws {
        try lock.withLock {
            let snapshot = try snapshotUnlocked(bundledSeed: bundledSeed, bundledDomain: bundledDomain)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            for item in snapshot.extensions where snapshot.enabledExtensionIDs.contains(item.id) {
                let filename = item.sourceFilename ?? item.url.lastPathComponent
                var stem = (filename as NSString).deletingPathExtension
                let ext = (filename as NSString).pathExtension
                var number = 1
                while true {
                    var name = filename
                    if number > 1 {
                        let suffix = " (\(number)).\(ext)"
                        let stemBudget = 255 - suffix.utf8.count
                        // macOS can expand composed characters in its filesystem representation.
                        while max(stem.utf8.count, strlen((stem as NSString).fileSystemRepresentation)) > stemBudget {
                            stem.removeLast()
                        }
                        name = stem + suffix
                    }
                    do {
                        try fileManager.copyItem(at: item.url, to: directory.appendingPathComponent(name))
                        break
                    } catch let error as CocoaError where error.code == .fileWriteFileExists {
                        number += 1
                    }
                }
            }
        }
    }

    private func snapshotUnlocked(bundledSeed: URL?, bundledDomain: URL?) throws -> DictionaryLibrarySnapshot {
        try migrateLegacy()
        let state = try loadState()
        let installation = DictionaryInstallation(root: root)
        let distribution = try? installation.hostResources(capabilities: MacDictionaryCapabilities.supported)
        let records = (try? installation.importedResources()) ?? []
        let selection = (try? installation.selection()) ?? DictionarySelectionState()
        func imported(_ kind: String, in directory: URL) throws -> [DictionaryLibraryItem] {
            var seenEnabledExtensions: Set<String> = []
            let catalog = records.filter { $0.kind == kind }.compactMap { record -> DictionaryLibraryItem? in
                let url = root.appendingPathComponent(record.path)
                guard installation.importReceiptMatches(record), fileManager.isReadableFile(atPath: url.path),
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
                if let distribution, kind == "extension", selection.enabledExtensionIDs.contains(record.id) {
                    // Keep registered paths consistent with the versioned projection.
                    guard !distribution.conflictingImportIDs.contains(record.id),
                          seenEnabledExtensions.insert(record.id).inserted else { return nil }
                }
                // Only a basename from catalog metadata may become an export path component.
                let sourceFilename = record.sourceFilename.flatMap { filename in
                    let path = filename as NSString
                    return path.lastPathComponent == filename && path.pathExtension.lowercased() == "lx"
                        ? filename : nil
                }
                let filename = sourceFilename ?? url.lastPathComponent
                return DictionaryLibraryItem(id: record.id, name: (filename as NSString).deletingPathExtension,
                    url: url, isBundled: false, sourceFilename: sourceFilename)
            }
            let registeredPaths = Set(records.filter { $0.kind == kind }.flatMap { record in
                [record.path, record.sourceRelativePath].compactMap { $0 }.map {
                    root.appendingPathComponent($0).resolvingSymlinksInPath().path
                }
            })
            return try catalog + items(in: directory, bundled: false).filter {
                !registeredPaths.contains($0.url.resolvingSymlinksInPath().path)
            }
        }
        var base = try imported("base", in: baseRoot)
        if let official = distribution?.base, distribution?.activeReleaseID != nil {
            base.insert(.init(id: official.id, name: "灵犀完整基础词库", url: official.url, isBundled: true), at: 0)
        } else if let bundledSeed, !base.contains(where: { $0.url.path == bundledSeed.path }) {
            let name = bundledSeed.lastPathComponent == "base.lx" ? "灵犀完整基础词库" : "内置基础词库"
            base.insert(.init(id: "bundled-seed", name: name, url: bundledSeed, isBundled: true), at: 0)
        }
        guard !base.isEmpty else { throw DictionaryLibraryError.missingBase }
        let flatLegacy = root.appendingPathComponent("base.lx").path
        let preferred = distribution?.base.id ?? base.first { $0.url.path == flatLegacy }?.id
        let activeID = preferred ?? state.activeBaseID.flatMap { id in base.contains(where: { $0.id == id }) ? id : nil }
            ?? base.first(where: \.isBundled)?.id ?? ""
        var extensions = try imported("extension", in: extensionRoot)
        if let distribution, distribution.activeReleaseID != nil {
            let importedIDs = Set(distribution.imported.map(\.id))
            extensions.insert(contentsOf: distribution.extensions.filter { !importedIDs.contains($0.id) }.map {
                .init(id: $0.id, name: $0.url.deletingPathExtension().lastPathComponent, url: $0.url, isBundled: true)
            }, at: 0)
        } else if let bundledDomain {
            extensions.insert(.init(id: "bundled-domain", name: "灵犀领域扩展词库", url: bundledDomain, isBundled: true), at: 0)
        }
        let availableIDs = Set(extensions.map(\.id))
        let catalogIDs = Set(records.map(\.id))
        let disabledBundledIDs = Set(state.disabledBundledExtensionIDs ?? [])
        // A downloaded optional extension waits for the user to enable it; the release defaults do not.
        let optInIDs = Set((try? installation.active())?.release.optionalResources.map(\.id) ?? [])
        let enabled = Set(state.enabledExtensionIDs.filter { availableIDs.contains($0) && !catalogIDs.contains($0) })
            .union(selection.enabledExtensionIDs.intersection(availableIDs))
            .union(extensions.filter {
                $0.isBundled && !optInIDs.contains($0.id) && !disabledBundledIDs.contains($0.id)
                    && !($0.id == "official-domain" && disabledBundledIDs.contains("bundled-domain"))
            }.map(\.id))
        return DictionaryLibrarySnapshot(base: base, extensions: extensions, activeBaseID: activeID, enabledExtensionIDs: enabled)
    }

    private func migrateLegacy() throws {
        let marker = root.appendingPathComponent("legacy-library-migrated")
        guard !fileManager.fileExists(atPath: marker.path) else { return }
        let legacy = root.deletingLastPathComponent().appendingPathComponent("dictionaries")
        let sources = [(legacy.appendingPathComponent("base"), baseRoot),
                       (legacy.appendingPathComponent("extensions"), extensionRoot),
                       (root.appendingPathComponent("base"), baseRoot),
                       (root.appendingPathComponent("extensions"), extensionRoot)]
        try prepareDirectories()
        for (source, destination) in sources where fileManager.fileExists(atPath: source.path) {
            for item in try items(in: source, bundled: false) {
                let target = destination.appendingPathComponent(item.id)
                if !fileManager.fileExists(atPath: target.path) {
                    try fileManager.copyItem(at: item.url.resolvingSymlinksInPath(), to: target)
                }
            }
        }
        let oldState = legacy.appendingPathComponent("state.json")
        if !fileManager.fileExists(atPath: stateURL.path), fileManager.fileExists(atPath: oldState.path) {
            try fileManager.copyItem(at: oldState, to: stateURL)
        }
        // Keep originals for rollback; subsequent removals must not resurrect migrated imports.
        try Data().write(to: marker, options: .atomic)
    }

    private func items(in directory: URL, bundled: Bool) throws -> [DictionaryLibraryItem] {
        guard fileManager.fileExists(atPath: directory.path) else { return [] }
        return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            .filter { try $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true }
            .filter { $0.pathExtension.lowercased() == "lx" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { DictionaryLibraryItem(id: $0.lastPathComponent, name: $0.deletingPathExtension().lastPathComponent, url: $0, isBundled: bundled) }
    }

    private func validate(_ source: URL) throws {
        var directory: ObjCBool = false
        guard source.isFileURL, fileManager.fileExists(atPath: source.path, isDirectory: &directory), !directory.boolValue,
              source.pathExtension.lowercased() == "lx" else { throw DictionaryLibraryError.invalidFile }
    }

    private func prepareDirectories() throws {
        let installation = DictionaryInstallation(root: root)
        try validateImportDirectories(in: installation)
        try fileManager.createDirectory(at: baseRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: extensionRoot, withIntermediateDirectories: true)
    }

    /// Both canonical import directories share one trust policy with the receipt path.
    private func validateImportDirectories(in installation: DictionaryInstallation) throws {
        try installation.validateImportDirectory(
            installation.root.appendingPathComponent("base/imported", isDirectory: true))
        try installation.validateImportDirectory(
            installation.root.appendingPathComponent("extensions/imported", isDirectory: true))
    }

    private func loadState() throws -> State {
        guard fileManager.fileExists(atPath: stateURL.path) else {
            return State(activeBaseID: nil, enabledExtensionIDs: [], disabledBundledExtensionIDs: nil)
        }
        return try JSONDecoder().decode(State.self, from: Data(contentsOf: stateURL))
    }

    private func saveState(_ state: State) throws {
        try prepareDirectories()
        let data = try JSONEncoder().encode(state)
        try data.write(to: stateURL, options: .atomic)
    }

    private static func isNativeFilename(_ name: String) -> Bool {
        // Match the local-manifest filename contract in core/crates/dict/src/manifest.rs.
        name.utf8.count <= 128 && !name.hasPrefix(".") && name.hasSuffix(".lx")
            && name.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil
    }

    private func withNativePayload<T>(path: String, id: String, in installation: DictionaryInstallation,
                                      publish: (String) throws -> T) throws -> T {
        let source = installation.root.appendingPathComponent(path)
        guard !Self.isNativeFilename(source.lastPathComponent) else { return try publish(path) }
        // The directory is checked first, then the record identity, so nothing is linked before both hold.
        let directory = source.deletingLastPathComponent()
        try installation.validateImportDirectory(directory)
        let prefix = (path as NSString).deletingLastPathComponent
        // Keep the old filename and inode available. A symlink is not a valid receipt payload.
        let stem = String(id.prefix(100))
        guard DictionaryRelease.validName(stem) else { throw DictionaryLibraryError.invalidImportedIdentity(id) }
        var suffix = 0
        while true {
            let filename = suffix == 0 ? "\(stem).lx" : "\(stem)-\(suffix).lx"
            let nativePath = "\(prefix)/\(filename)"
            let destination = directory.appendingPathComponent(filename)
            guard destination.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
                throw DictionaryLibraryError.invalidImportedIdentity(id)
            }
            do {
                try fileManager.linkItem(at: source, to: destination)
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                suffix += 1
                continue
            }
            do {
                return try publish(nativePath)
            } catch {
                try? fileManager.removeItem(at: destination)
                throw error
            }
        }
    }

    private func exportFile(_ source: URL, to destination: URL) throws {
        guard fileManager.fileExists(atPath: source.path) else { throw DictionaryLibraryError.missingBase }
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        try fileManager.copyItem(at: source, to: destination)
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// Product-specific capabilities; the shared and iOS defaults remain unchanged.
public enum MacDictionaryCapabilities {
    public static let supported = DictionaryCatalog.supportedCapabilities.merging(["wubi86": 1]) { _, macOS in macOS }
}
