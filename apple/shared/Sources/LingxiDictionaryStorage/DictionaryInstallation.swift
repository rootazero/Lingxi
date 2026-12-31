import Foundation

package struct DictionaryReceiptRepairRequired: LocalizedError {
    package var errorDescription: String? { "Dictionary verification receipt is invalid; reinstall the dictionary to repair it" }
}

public struct InstalledDictionaryRelease: Sendable {
    public let directory: URL
    public let release: DictionaryRelease
    let manifestBytes: Data
    fileprivate var stagedResources: [String: URL] = [:]
    /// Set while preparing or rolling back; otherwise derived from the wanted list on demand.
    fileprivate var expectedIDs: Set<String>?
    private var root: URL { directory.deletingLastPathComponent().deletingLastPathComponent() }
    /// Required resources plus wanted ones. An unreadable wanted list leaves only the required set.
    public var expectedResources: [DictionaryResource] {
        var ids = expectedIDs
        if ids == nil {
            let wanted = try? DictionaryInstallation(root: root).wantedResourceIDs()
            ids = release.expectedResourceIDs(wanted: wanted ?? [])
        }
        return release.resources.filter { ids?.contains($0.id) == true }
    }
    public var hasStagedRepairs: Bool { !stagedResources.isEmpty }
    /// A prepared candidate follows the wanted list when it changes after preparation.
    package mutating func expect(_ ids: Set<String>) {
        expectedIDs = ids
        stagedResources = stagedResources.filter { ids.contains($0.key) }
    }
    public func url(for id: String) -> URL? {
        release.resources.first(where: { $0.id == id }).map { url(resource: $0) }
    }
    public func url(kind: String) -> URL? {
        release.resources.first(where: { $0.kind == kind }).map { url(resource: $0) }
    }

    public func url(resource: DictionaryResource) -> URL {
        if let staged = stagedResources[resource.id] { return staged }
        return root.appendingPathComponent(resource.installedPath(releaseID: release.releaseID))
    }
}

extension DictionaryResource {
    func installedPath(releaseID: String) -> String {
        let category: String? = switch kind {
        case "base", "english", "emoji", "emoji_search", "levels": "base"
        case "extension": "extensions"
        case "auxiliary": "auxiliary"
        case "wubi86": "wubi86"
        default: nil
        }
        if let category { return "\(category)/official/\(releaseID)/\(filename)" }
        return "releases/\(releaseID)/\(filename)"
    }
}

public struct DictionaryImportDiagnostic: Equatable, Sendable {
    public let source: String
    public let kind: String
    public let message: String
    public init(source: String, kind: String, message: String) { self.source = source; self.kind = kind; self.message = message }
}

public struct DictionaryLegacyImportResult: Sendable {
    public let records: [DictionaryImportedResource]
    public let diagnostics: [DictionaryImportDiagnostic]
    public init(records: [DictionaryImportedResource], diagnostics: [DictionaryImportDiagnostic]) { self.records = records; self.diagnostics = diagnostics }
}
public typealias DictionaryResourceValidator = @Sendable (URL, DictionaryResource, InstalledDictionaryRelease) throws -> Void

public struct DictionaryInstallation: Sendable {
    public let root: URL
    private struct State: Codable {
        var active: String?
        var previous: String?
        var blocked: Set<String> = []
    }

    public init(root: URL) { self.root = root }

    /// Update checks need the pointer even if the outgoing manifest is damaged.
    public func activeReleaseID() throws -> String? {
        let id = try state().active
        if let id, !DictionaryRelease.validReleaseID(id) {
            throw DictionaryDistributionError.invalid("Invalid installed dictionary ID")
        }
        return id
    }

    public func active() throws -> InstalledDictionaryRelease? {
        try load(state().active)
    }
    public func receipts() throws -> [String: DictionaryVerificationReceipt] {
        guard let activeID = try state().active else { return [:] }
        return try receipts(forReleaseID: activeID)
    }

    public func receipts(forReleaseID releaseID: String) throws -> [String: DictionaryVerificationReceipt] {
        try receiptIndex()?.receipts(forReleaseID: releaseID) ?? [:]
    }

    struct ReceiptIndex {
        let originalBytes: Data
        let entries: [String: Any]
        private var decoded: [String: DictionaryVerificationReceipt] = [:]
        private var malformed: Set<String> = []

        init(entries: [String: Any], originalBytes: Data) {
            self.originalBytes = originalBytes
            self.entries = entries
            let decoder = JSONDecoder()
            for (key, entry) in entries {
                guard let data = try? JSONSerialization.data(withJSONObject: entry, options: .fragmentsAllowed),
                      let receipt = try? decoder.decode(DictionaryVerificationReceipt.self, from: data),
                      let releaseID = receipt.releaseID else {
                    malformed.insert(key)
                    continue
                }
                let canonical = "\(releaseID)/\(receipt.resourceID)"
                // Older indexes used a bare resource ID. Prefer any release-qualified entry.
                if key == canonical || (key == receipt.resourceID && entries[canonical] == nil) {
                    decoded[canonical] = receipt
                } else if key != receipt.resourceID {
                    malformed.insert(key)
                }
            }
        }

        func receipts(forReleaseID releaseID: String) -> [String: DictionaryVerificationReceipt] {
            decoded.values.reduce(into: [:]) { result, receipt in
                if receipt.releaseID == releaseID { result[receipt.resourceID] = receipt }
            }
        }

        func isMalformed(releaseID: String, resourceID: String) -> Bool {
            let key = "\(releaseID)/\(resourceID)"
            return malformed.contains(key) || (entries[key] == nil && malformed.contains(resourceID))
        }
    }

    func receiptIndex(onMalformed: ((Data) throws -> Void)? = nil) throws -> ReceiptIndex? {
        let file = root.appendingPathComponent("receipts.json")
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A dangling symlink is an existing, unusable index, not an old installation.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil { throw error }
            return nil
        }
        guard let entries = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            // Only a validated foreground release may replace an undecodable index.
            // Read failures above are never interpreted as missing or malformed data.
            if let onMalformed { try onMalformed(data); return nil }
            throw DictionaryDistributionError.invalid("Invalid dictionary verification receipt index")
        }
        return ReceiptIndex(entries: entries, originalBytes: data)
    }

    public func importedResources() throws -> [DictionaryImportedResource] {
        let file = root.appendingPathComponent("imports.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([DictionaryImportedResource].self, from: Data(contentsOf: file))
    }

    public func selection() throws -> DictionarySelectionState {
        let file = root.appendingPathComponent("selection.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return DictionarySelectionState() }
        return try JSONDecoder().decode(DictionarySelectionState.self, from: Data(contentsOf: file))
    }

    public func setSelection(_ value: DictionarySelectionState) throws {
        var updated = value
        updated.appliedLegacyExtensionDefaults = (try? selection())?.appliedLegacyExtensionDefaults
        try saveSelection(updated)
    }

    /// Persists the first-registration default and its source receipt together.
    public func enableLegacyExtensionOnce(_ id: String, sourceKey: String) throws {
        var value = try selection()
        var applied = value.appliedLegacyExtensionDefaults ?? []
        guard applied.insert(sourceKey).inserted else { return }
        value.enabledExtensionIDs.insert(id)
        value.appliedLegacyExtensionDefaults = applied
        try saveSelection(value)
    }

    private func saveSelection(_ value: DictionarySelectionState) throws {
        let imported = try importedResources()
        let byID = Dictionary(imported.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let base = value.selectedBaseID, byID[base]?.kind != "base" {
            throw DictionaryDistributionError.invalid("Selected dictionary is not a base")
        }
        guard value.enabledExtensionIDs.allSatisfy({ byID[$0]?.kind == "extension" }) else {
            throw DictionaryDistributionError.invalid("Selected dictionary is not an extension")
        }
        if let release = try active()?.release {
            try release.validateLexiconCount(selectedExtensions: value.enabledExtensionIDs.count)
        } else if value.enabledExtensionIDs.count >= DictionaryRelease.maxLexicons {
            // An import-only host still needs one base.
            throw DictionaryDistributionError.tooManyLexicons
        }
        try saveJSON(value, at: root.appendingPathComponent("selection.json"))
    }

    /// Finalizes a prepared release only after host/native validation, then persists its receipts.
    public func finalize(_ installation: InstalledDictionaryRelease,
                         validate: @Sendable (URL, DictionaryResource) throws -> Void) throws {
        try finalize(installation, validateResource: { file, resource, _ in try validate(file, resource) }) { installed in
            for resource in installed.expectedResources { try validate(installed.url(resource: resource), resource) }
        }
    }

    public func preflight(_ installation: InstalledDictionaryRelease,
                          validateRelease: @Sendable (InstalledDictionaryRelease) throws -> Void) throws {
        try installation.release.validateLexiconCount(selectedExtensions: selection().enabledExtensionIDs.count)
        for resource in installation.expectedResources { try verify(resource, at: installation.url(resource: resource)) }
        try validateRelease(installation)
    }

    /// Runs a whole-release validator once before binding receipts to the verified files.
    public func finalize(_ installation: InstalledDictionaryRelease,
                         repairMalformedReceipts: Bool = false,
                         validateResource: DictionaryResourceValidator,
                         validateRelease: @Sendable (InstalledDictionaryRelease) throws -> Void) throws {
        try preflight(installation, validateRelease: validateRelease)
        if installation.hasStagedRepairs {
            guard var current = try active(), current.release == installation.release else {
                throw DictionaryDistributionError.invalid("Active dictionary changed during repair")
            }
            // Added resources are not in the wanted list yet, but need receipts now.
            current.expectedIDs = installation.expectedIDs
            try replaceResources(in: current, staged: installation.stagedResources) {
                try publishReceipts(current, repairMalformedReceipts: repairMalformedReceipts, validateResource: validateResource)
            }
        } else {
            try publishReceipts(installation, repairMalformedReceipts: repairMalformedReceipts, validateResource: validateResource)
        }
    }

    private func replaceResources(in current: InstalledDictionaryRelease, staged: [String: URL], publishReceipts: () throws -> Void) throws {
        let files = FileManager.default
        func publish(_ file: URL, at destination: URL) throws {
            guard rename(file.path, destination.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        var published: [(destination: URL, backup: URL?)] = []
        do {
            // Restore companions before exposing a missing base to pre-receipt readers.
            let resources = current.release.resources
            for resource in resources.filter({ $0.kind != "base" }) + resources.filter({ $0.kind == "base" }) {
                guard let source = staged[resource.id] else { continue }
                let destination = current.url(resource: resource)
                _ = try dictionaryRelativePath(root: root, file: destination)
                let directory = destination.deletingLastPathComponent()
                // Checked before creating: a linked parent would receive the new directories.
                try validateImportDirectory(directory)
                try files.createDirectory(at: directory, withIntermediateDirectories: true)
                let replacement = directory.appendingPathComponent(".repair-\(UUID().uuidString)")
                defer { try? files.removeItem(at: replacement) }
                try files.copyItem(at: source, to: replacement)
                var backup: URL?
                if files.fileExists(atPath: destination.path) {
                    guard try destination.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw DictionaryDistributionError.invalid("Installed dictionary resource is not a regular file")
                    }
                    let link = directory.appendingPathComponent(".backup-\(UUID().uuidString)")
                    try files.linkItem(at: destination, to: link)
                    backup = link
                }
                do { try publish(replacement, at: destination) }
                catch { if let backup { try? files.removeItem(at: backup) }; throw error }
                published.append((destination, backup))
            }
            try publishReceipts()
        } catch {
            for (destination, backup) in published.reversed() {
                if let backup { try publish(backup, at: destination) }
                else { try files.removeItem(at: destination) }
            }
            throw error
        }
        for (_, backup) in published { if let backup { try? files.removeItem(at: backup) } }
    }

    @discardableResult
    private func publishReceipts(_ installation: InstalledDictionaryRelease, repairMalformedReceipts: Bool,
                                 validateResource: DictionaryResourceValidator) throws -> Data? {
        // A failed active.json write must leave the old base bound in the published index.
        var replacedMalformedIndex: Data?
        let index = try receiptIndex {
            guard repairMalformedReceipts else { throw DictionaryReceiptRepairRequired() }
            replacedMalformedIndex = $0
        }
        var updates: [String: Any] = [:]
        // The pointer must decode, but a missing outgoing manifest leaves nothing to backfill.
        // Existing receipts for that release stay in the index.
        if let outgoing = try activeReleaseID(), outgoing != installation.release.releaseID,
           let current = try? load(outgoing) {
            _ = try bindReceipts(for: current, index: index, updates: &updates, skippingFailures: { _ in true }) {
                try validateResource($0, $1, current)
            }
        }
        // All target resources have already passed whole-release native validation.
        _ = try bindReceipts(for: installation, index: index, updates: &updates, onInvalidReceipt: {
            guard repairMalformedReceipts else { throw DictionaryReceiptRepairRequired() }
            replacedMalformedIndex = index?.originalBytes
        }, skippingFailures: { _ in false }) { _, _ in }
        try saveReceiptUpdates(updates, index: index)
        return replacedMalformedIndex
    }

    public func needsReceiptBackfill(_ installed: InstalledDictionaryRelease) throws -> Bool {
        let receipts = try receipts(forReleaseID: installed.release.releaseID)
        return bindableResources(in: installed).contains { resource in
            receipts[resource.id].map { !receiptMatches($0, resource: resource, installed: installed) } ?? true
        }
    }

    /// Only the foreground validator may renew a manifest-bound receipt for a changed file identity.
    @discardableResult
    public func backfillReceipts(capabilities: [String: Int] = DictionaryCatalog.supportedCapabilities,
                                 validate: @Sendable (URL, DictionaryResource) throws -> Void) throws -> [String] {
        guard let installed = try active() else { return [] }
        try installed.release.validate(capabilities: capabilities)
        let index = try receiptIndex()
        var updates: [String: Any] = [:]
        let diagnostics = try bindReceipts(for: installed, index: index, updates: &updates,
                                           skippingFailures: { $0.kind == "extension" }, validate: validate)
        try saveReceiptUpdates(updates, index: index)
        return diagnostics
    }

    private func bindReceipts(for installed: InstalledDictionaryRelease, index: ReceiptIndex?, updates: inout [String: Any],
                              onInvalidReceipt: (() throws -> Void)? = nil,
                              skippingFailures: (DictionaryResource) -> Bool, validate: (URL, DictionaryResource) throws -> Void) throws -> [String] {
        let releaseID = installed.release.releaseID
        let receipts = index?.receipts(forReleaseID: releaseID) ?? [:]
        var diagnostics: [String] = []
        let resources = bindableResources(in: installed)
        for resource in resources.filter({ $0.kind == "base" }) + resources.filter({ $0.kind != "base" }) {
            do {
                let file = installed.url(resource: resource)
                var renewIdentity = false
                do {
                    if index?.isMalformed(releaseID: releaseID, resourceID: resource.id) == true {
                        throw DictionaryDistributionError.invalid("Malformed dictionary verification receipt")
                    }
                    if let existing = receipts[resource.id] {
                        try validateReceiptBinding(existing, resource: resource, releaseID: releaseID, file: file)
                        if existing.fileIdentity == (try dictionaryFileIdentity(file)) { continue }
                        renewIdentity = true
                    }
                } catch {
                    guard let onInvalidReceipt else { throw error }
                    try onInvalidReceipt()
                }
                let value = try receipt(resourceID: resource.id, releaseID: releaseID, file: file)
                guard value.byteLength == UInt64(exactly: resource.byteLength), value.sha256 == resource.sha256 else {
                    throw DictionaryDistributionError.invalid("Dictionary manifest binding mismatch: \(resource.id)")
                }
                try validate(file, resource)
                try validateReceiptIdentity(value, resource: resource, releaseID: releaseID, file: file)
                let key = "\(releaseID)/\(resource.id)"
                if renewIdentity,
                   var previous = (index?.entries[key] ?? index?.entries[resource.id]) as? [String: Any] {
                    // Only identity changed. Keep additional fields written by other host versions.
                    previous[DictionaryVerificationReceipt.CodingKeys.fileIdentity.rawValue] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value.fileIdentity))
                    updates[key] = previous
                } else {
                    updates[key] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
                }
            } catch {
                guard skippingFailures(resource) else { throw error }
                let diagnostic = "\(resource.id): \(error.localizedDescription)"
                diagnostics.append(diagnostic)
                NSLog("Skipping dictionary receipt %@/%@", releaseID, diagnostic)
            }
        }
        return diagnostics
    }

    /// An absent optional resource is not downloaded; there is nothing to bind.
    private func bindableResources(in installed: InstalledDictionaryRelease) -> [DictionaryResource] {
        let required = installed.release.requiredResourceIDs
        return installed.expectedResources.filter {
            required.contains($0.id) || dictionaryItemExists(installed.url(resource: $0))
        }
    }

    /// A link at the dictionary root resolves away, so every child path would validate inside the
    /// link target. Missing roots are created later and have no link to follow yet.
    func requireTrustedRoot() throws {
        guard root.standardizedFileURL.lastPathComponent == root.lastPathComponent else {
            throw DictionaryDistributionError.invalid("Invalid dictionary root: \(root.path)")
        }
        // `attributesOfItem` reports the item itself, so a link is caught even when its target is missing.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: root.path) else { return }
        guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else {
            throw DictionaryDistributionError.invalid("Dictionary root is a symbolic link: \(root.path)")
        }
        let parent = root.deletingLastPathComponent().resolvingSymlinksInPath()
        let expected = parent.appendingPathComponent(root.lastPathComponent, isDirectory: true)
        guard root.resolvingSymlinksInPath() == expected else {
            throw DictionaryDistributionError.invalid("Dictionary root is not the expected directory: \(root.path)")
        }
    }

    /// Check every existing parent before creating any missing directories. Resolving just
    /// the final path can miss a symlink when a later component does not exist yet.
    public func validateImportDirectory(_ directory: URL) throws {
        try requireTrustedRoot()
        guard !directory.pathComponents.contains(where: { $0 == ".." || $0 == "." }) else {
            throw DictionaryDistributionError.invalid("Invalid import directory component")
        }
        let components = directory.standardizedFileURL.pathComponents
        guard components.starts(with: root.standardizedFileURL.pathComponents) else {
            throw DictionaryDistributionError.invalid("Import directory is outside the dictionary root")
        }
        var parent = root.standardizedFileURL
        for component in components.dropFirst(root.standardizedFileURL.pathComponents.count) {
            guard component != "..", component != "." else {
                throw DictionaryDistributionError.invalid("Invalid import directory component")
            }
            parent.appendPathComponent(component, isDirectory: true)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: parent.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                    throw DictionaryDistributionError.invalid("Import parent is not a directory: \(parent.path)")
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            }
        }
    }

    /// Registers an already-placed flat user import without copying or changing its identity.
    @discardableResult
    public func backfillUserImport(id: String, kind: String, relativePath: String,
                                   sourceFilename: String? = nil, sourceRelativePath: String? = nil,
                                   license: String = "unknown", attribution: String = "unknown",
                                   validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> DictionaryImportedResource {
        guard kind == "base" || kind == "extension", DictionaryRelease.validName(id),
              !relativePath.hasPrefix("/"), relativePath.hasSuffix(".lx") else {
            throw DictionaryDistributionError.invalid("Invalid user dictionary identity")
        }
        let file = root.appendingPathComponent(relativePath).standardizedFileURL
        guard file.resolvingSymlinksInPath() == file, file.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw DictionaryDistributionError.invalid("User dictionary path escapes distribution root")
        }
        let validation = try validate(file, kind)
        guard validation.formatVersion == 1, validation.entryCount > 0 else { throw DictionaryDistributionError.invalid("Invalid user dictionary") }
        let record = DictionaryImportedResource(id: id, kind: kind, path: relativePath,
            byteLength: UInt64(try fileLength(file)), entryCount: validation.entryCount, provenance: .user,
            receipt: try receipt(resourceID: id, releaseID: nil, file: file),
            sourceFilename: sourceFilename, sourceRelativePath: sourceRelativePath,
            license: license, attribution: attribution)
        var records = try importedResources()
        if let index = records.firstIndex(where: { $0.id == id }) {
            guard records[index] == record else { throw DictionaryDistributionError.invalid("User dictionary metadata mismatch") }
        } else { records.append(record) }
        try saveJSON(records, at: root.appendingPathComponent("imports.json")); return record
    }
    /// Rebind a verified flat registration to another name for the same payload.
    public func rebindUserImport(_ record: DictionaryImportedResource, to relativePath: String) throws {
        var records = try importedResources()
        guard record.provenance == .user, importReceiptMatches(record),
              records.contains(record), records.allSatisfy({ $0.id != record.id || $0 == record }) else {
            throw DictionaryDistributionError.invalid("Cannot rebind unverified or ambiguous user dictionary")
        }
        let oldReceipt = record.receipt
        let newReceipt = try receipt(resourceID: record.id, releaseID: nil, file: root.appendingPathComponent(relativePath))
        guard newReceipt.relativePath == relativePath, newReceipt.byteLength == oldReceipt.byteLength,
              newReceipt.sha256 == oldReceipt.sha256, newReceipt.fileIdentity == oldReceipt.fileIdentity else {
            throw DictionaryDistributionError.invalid("User dictionary payload changed during rebinding")
        }
        let rebound = DictionaryImportedResource(id: record.id, kind: record.kind, path: relativePath,
            byteLength: record.byteLength, entryCount: record.entryCount, provenance: record.provenance, receipt: newReceipt,
            sourceFilename: record.sourceFilename ?? URL(fileURLWithPath: record.path).lastPathComponent,
            sourceRelativePath: record.sourceRelativePath ?? record.path,
            license: record.license, attribution: record.attribution)
        for index in records.indices where records[index] == record { records[index] = rebound }
        try saveJSON(records, at: root.appendingPathComponent("imports.json"))
    }

    /// Imports each legacy source independently. The record is the visibility marker: an orphaned
    /// staged/payload file is deliberately ignored on the next scan and never deletes its source.
    @discardableResult
    private func importLegacyOne(sources: [(url: URL, kind: String)],
                                 willRegister: (DictionaryImportedResource) throws -> Void,
                                 validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> [DictionaryImportedResource] {
        var records = try importedResources()
        for source in sources {
            guard ["base", "extension"].contains(source.kind), source.url.pathExtension == "lx",
                  FileManager.default.fileExists(atPath: source.url.path) else { continue }
            let validation: DictionaryImportValidation
            do { validation = try validate(source.url, source.kind) }
            catch { throw error }
            guard validation.formatVersion == 1, validation.entryCount > 0 else {
                throw DictionaryDistributionError.invalid("Legacy dictionary format or entry count is invalid")
            }
            let digest = try dictionarySHA256(file: source.url)
            let id = "legacy-\(source.kind)-\(digest.prefix(16))"
            let relative = "\(source.kind == "base" ? "base" : "extensions")/imported/\(id).lx"
            let target = root.appendingPathComponent(relative)
            let staging = root.appendingPathComponent("staging/import-\(id)-\(UUID().uuidString)")
            try validateImportDirectory(target.deletingLastPathComponent())
            if let existing = records.first(where: { $0.id == id }) {
                guard existing.kind == source.kind, existing.provenance == .migratedLegacy,
                      existing.path == relative,
                      existing.receipt.resourceID == existing.id,
                      existing.receipt.relativePath == existing.path,
                      existing.byteLength == existing.receipt.byteLength,
                      existing.receipt.byteLength == UInt64(try fileLength(target)),
                      existing.receipt.fileIdentity == (try dictionaryFileIdentity(target)),
                      existing.receipt.sha256 == digest,
                      existing.receipt.sha256 == (try dictionarySHA256(file: target)) else {
                    throw DictionaryDistributionError.invalid("Existing imported dictionary metadata mismatch")
                }
                continue
            }
            try validateImportDirectory(staging.deletingLastPathComponent())
            defer { try? FileManager.default.removeItem(at: staging) }
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: source.url, to: staging)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: staging, to: target)
            }
            let length = try fileLength(target)
            guard length == (try fileLength(source.url)), try dictionarySHA256(file: target) == digest else {
                throw DictionaryDistributionError.invalid("Imported dictionary placement mismatch")
            }
            let record = DictionaryImportedResource(id: id, kind: source.kind, path: relative,
                byteLength: UInt64(length), entryCount: validation.entryCount,
                provenance: .migratedLegacy,
                receipt: try receipt(resourceID: id, releaseID: nil, file: target))
            try willRegister(record)
            records.append(record)
            try saveJSON(records, at: root.appendingPathComponent("imports.json"))
        }
        return records
    }

    @discardableResult
    public func importLegacy(sources: [(url: URL, kind: String)], validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> [DictionaryImportedResource] {
        try importLegacyWithDiagnostics(sources: sources, validate: validate).records
    }

    /// Runs each source independently so optional validation or placement failures do not hide later sources.
    /// `willRegister` runs before a new record is published, never for a verified duplicate.
    public func importLegacyWithDiagnostics(sources: [(url: URL, kind: String)],
                                            willRegister: (DictionaryImportedResource) throws -> Void = { _ in },
                                            validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> DictionaryLegacyImportResult {
        var records = try importedResources(); var diagnostics: [DictionaryImportDiagnostic] = []
        for source in sources {
            do {
                records = try importLegacyOne(sources: [source], willRegister: willRegister, validate: validate)
            } catch {
                if source.kind == "base" { throw error }
                diagnostics.append(DictionaryImportDiagnostic(source: source.url.path, kind: source.kind, message: error.localizedDescription))
            }
        }
        return DictionaryLegacyImportResult(records: records, diagnostics: diagnostics)
    }

    public func selectedResources() throws -> DictionarySelectedResources {
        let official = try active()
        let records = try importedResources()
        let state = try selection()
        let importedExtensions = records.filter { $0.kind == "extension" && state.enabledExtensionIDs.contains($0.id) }
            .sorted { $0.id < $1.id }.compactMap { root.appendingPathComponent($0.path) }
        if let official, let base = official.url(kind: "base") { return DictionarySelectedResources(base: base, extensions: importedExtensions) }
        let legacy = records.first { $0.kind == "base" && $0.provenance == .migratedLegacy }
        let selected = legacy ?? records.first { $0.kind == "base" && $0.id == state.selectedBaseID }
        return DictionarySelectedResources(base: selected.map { root.appendingPathComponent($0.path) }, extensions: importedExtensions)
    }


    public func previous() throws -> InstalledDictionaryRelease? {
        try load(state().previous)
    }

    public func blockedReleaseIDs() throws -> Set<String> { try state().blocked }

    /// The resources in `ids` that an install of `release` still has to fetch: all of them until the
    /// release is published, then only missing or damaged files.
    package func resourcesToDownload(for release: DictionaryRelease, ids: Set<String>) -> [DictionaryResource] {
        let selected = release.resources.filter { ids.contains($0.id) }
        guard let published = try? load(release.releaseID), published.release == release else { return selected }
        return selected.filter { resource in
            let file = published.url(resource: resource)
            return (try? dictionaryRelativePath(root: root, file: file)) == nil || (try? verify(resource, at: file)) == nil
        }
    }

    /// Drops what an unactivated release holds of resources that are no longer wanted. The active
    /// release and the rollback target keep everything.
    package func removeUnused(_ ids: Set<String>, from installed: InstalledDictionaryRelease) throws {
        let value = try state()
        let releaseID = installed.release.releaseID
        guard releaseID != value.active, releaseID != value.previous else { return }
        try removeResources(ids, of: installed)
    }

    /// `resourceIDs` is the whole set this installation should hold. When the release is already
    /// published, `stage` only needs the files that are missing or damaged.
    public func prepare(stage: URL, release: DictionaryRelease, resourceIDs: Set<String>,
                        capabilities: [String: Int]) throws -> InstalledDictionaryRelease {
        try release.validate(capabilities: capabilities)
        guard resourceIDs.isSuperset(of: release.requiredResourceIDs),
              release.closure(of: resourceIDs) == resourceIDs else {
            throw DictionaryDistributionError.invalid("Incomplete dictionary resource selection")
        }
        let selected = release.resources.filter { resourceIDs.contains($0.id) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let manifestBytes = try encoder.encode(release)
        try DictionaryRelease.validateManifestSize(manifestBytes)
        let stagingRoot = root.appendingPathComponent("staging").standardizedFileURL
        guard stage.standardizedFileURL.path.hasPrefix(stagingRoot.path + "/"),
              stage.resolvingSymlinksInPath() == stage.standardizedFileURL else {
            throw DictionaryDistributionError.invalid("Invalid dictionary staging directory")
        }
        let destination = root.appendingPathComponent("releases/\(release.releaseID)")
        let published = FileManager.default.fileExists(atPath: destination.path)
        for resource in selected {
            let file = stage.appendingPathComponent(resource.filename)
            if !published || dictionaryItemExists(file) { try verify(resource, at: file) }
        }
        if published {
            guard let existing = try load(release.releaseID), existing.release == release else {
                throw DictionaryDistributionError.invalid("Published dictionary release changed: \(release.releaseID)")
            }
            var candidate = existing
            candidate.expectedIDs = resourceIDs
            for resource in selected {
                let installed = existing.url(resource: resource)
                do { try verify(resource, at: installed) }
                catch {
                    let staged = stage.appendingPathComponent(resource.filename)
                    if try activeReleaseID() == release.releaseID {
                        try verify(resource, at: staged)
                        candidate.stagedResources[resource.id] = staged
                    } else {
                        // No host reads an inactive release, so a verified copy goes straight in.
                        guard dictionaryItemExists(staged) else { throw error }
                        // Checked first: a linked parent would receive the file or new directories.
                        try validateImportDirectory(installed.deletingLastPathComponent())
                        try FileManager.default.createDirectory(at: installed.deletingLastPathComponent(),
                                                                withIntermediateDirectories: true)
                        // Replaces a damaged file or a link itself, never what a link points to.
                        guard rename(staged.path, installed.path) == 0 else {
                            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                        }
                    }
                }
            }
            if !candidate.hasStagedRepairs { try FileManager.default.removeItem(at: stage) }
            // Left by an earlier preparation. A failure keeps the file, which nothing reads.
            let unselected = Set(release.optionalResources.map(\.id)).subtracting(resourceIDs)
            do { try removeUnused(unselected, from: candidate) }
            catch { NSLog("Could not remove unused dictionary files of %@: %@", release.releaseID, error.localizedDescription) }
            return candidate
        }
        // A resource removed while it was downloading is not published with the release.
        for resource in release.resources where !resourceIDs.contains(resource.id) {
            let file = stage.appendingPathComponent(resource.filename)
            if dictionaryItemExists(file) { try FileManager.default.removeItem(at: file) }
        }
        // Category directories may be left by an interrupted prepare, but are never
        // active until the completed manifest and single active record are committed.
        for category in ["base", "extensions", "auxiliary", "wubi86"] {
            let files = selected.filter { $0.installedPath(releaseID: release.releaseID).hasPrefix(category + "/") }
            guard !files.isEmpty else { continue }
            let grouped = stage.appendingPathComponent(category)
            try FileManager.default.createDirectory(at: grouped, withIntermediateDirectories: true)
            for resource in files {
                try FileManager.default.moveItem(at: stage.appendingPathComponent(resource.filename), to: grouped.appendingPathComponent(resource.filename))
            }
            let target = root.appendingPathComponent("\(category)/official/\(release.releaseID)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: grouped, to: target)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manifestBytes.write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        try FileManager.default.moveItem(at: stage, to: destination)
        var installed = InstalledDictionaryRelease(directory: destination, release: release, manifestBytes: manifestBytes)
        installed.expectedIDs = resourceIDs
        // Receipt issuance is deferred until finalize(_:validate:) after native validation.
        return installed
    }

    /// Call only after the platform validates actual formats/engine initialization.
    /// Live engines retain old resources and adopt this record at their own safe boundary.
    public func activate(_ installation: InstalledDictionaryRelease) throws {
        // Paths, not URLs: a URL made before the directory existed lacks the trailing slash.
        guard installation.directory.standardizedFileURL.path
                == root.appendingPathComponent("releases/\(installation.release.releaseID)").standardizedFileURL.path,
              try load(installation.release.releaseID)?.release == installation.release else {
            throw DictionaryDistributionError.invalid("Unprepared dictionary installation")
        }
        try installation.release.validateLexiconCount(selectedExtensions: selection().enabledExtensionIDs.count)
        var value = try state()
        guard value.active != installation.release.releaseID else { return }
        try adoptInstalledResources(of: value.active)
        value.previous = value.active
        value.active = installation.release.releaseID
        try save(value)
    }

    @discardableResult
    public func rollback(capabilities: [String: Int] = DictionaryCatalog.supportedCapabilities,
                         validateResource: DictionaryResourceValidator,
                         validateRelease: @Sendable (InstalledDictionaryRelease) throws -> Void) throws -> InstalledDictionaryRelease {
        var value = try state()
        guard let previous = value.previous, var target = try load(previous) else {
            throw DictionaryDistributionError.noPreviousRelease
        }
        try target.release.validate(capabilities: capabilities)
        // A wanted resource the older release never downloaded does not block going back.
        let required = target.release.requiredResourceIDs
        var expected = required
        for id in (try? wantedResourceIDs()) ?? [] {
            let closure = target.release.closure(of: [id])
            if target.release.resources.allSatisfy({
                !closure.contains($0.id) || required.contains($0.id) || dictionaryItemExists(target.url(resource: $0))
            }) { expected.formUnion(closure) }
        }
        target.expectedIDs = expected
        try preflight(target, validateRelease: validateRelease)
        let replacedMalformedIndex = try publishReceipts(target, repairMalformedReceipts: true, validateResource: validateResource)
        if let active = value.active { value.blocked.insert(active) }
        value.previous = nil
        value.active = previous
        do {
            try adoptInstalledResources(of: try state().active)
            try save(value)
        }
        catch {
            if let replacedMalformedIndex {
                try replacedMalformedIndex.write(to: root.appendingPathComponent("receipts.json"), options: .atomic)
            }
            throw error
        }
        return target
    }

    private func saveReceiptUpdates(_ updates: [String: Any], index: ReceiptIndex?) throws {
        guard !updates.isEmpty else { return }
        let entries = (index?.entries ?? [:]).merging(updates) { _, new in new }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: entries).write(to: root.appendingPathComponent("receipts.json"), options: .atomic)
    }

    private func receipt(resourceID: String, releaseID: String?, file: URL) throws -> DictionaryVerificationReceipt {
        try requireTrustedRoot()
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw DictionaryDistributionError.invalid("Dictionary resource is not a regular file") }
        let length = UInt64(try fileLength(file))
        let identity = try dictionaryFileIdentity(file)
        return DictionaryVerificationReceipt(resourceID: resourceID, releaseID: releaseID,
            relativePath: try dictionaryRelativePath(root: root, file: file), byteLength: length,
            sha256: try dictionarySHA256(file: file), fileIdentity: identity)
    }

    public func importReceiptMatches(_ record: DictionaryImportedResource) -> Bool {
        let value = record.receipt
        guard (try? requireTrustedRoot()) != nil else { return false }
        let directory = root.resolvingSymlinksInPath()
        let file = directory.appendingPathComponent(record.path)
        return value.resourceID == record.id && value.releaseID == nil
            && value.relativePath == record.path && value.byteLength == record.byteLength
            && value.sha256.utf8.count == 64 && value.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && (try? dictionaryRelativePath(root: directory, file: file)) == record.path
            && (try? fileLength(file)).flatMap { UInt64(exactly: $0) } == value.byteLength
            && (try? dictionaryFileIdentity(file)) == value.fileIdentity
    }
    func receiptMatches(_ value: DictionaryVerificationReceipt, resource: DictionaryResource, installed: InstalledDictionaryRelease) -> Bool {
        (try? validateReceiptIdentity(value, resource: resource, releaseID: installed.release.releaseID,
                                      file: installed.url(resource: resource))) != nil
    }

    /// Filter official resources using the same bindings as the host projection, including descriptors.
    public func boundOfficialResources(in installed: InstalledDictionaryRelease, kinds: Set<String>) throws -> Set<String> {
        let candidates = installed.release.resources.filter { resource in
            kinds.contains(resource.kind)
                && (try? dictionaryRelativePath(root: root, file: installed.url(resource: resource))) != nil
        }
        guard let index = try receiptIndex() else { return Set(candidates.map(\.id)) }
        let receipts = index.receipts(forReleaseID: installed.release.releaseID)
        return Set(candidates.filter { resource in
            receipts[resource.id].map { receiptMatches($0, resource: resource, installed: installed) } == true
        }.map(\.id))
    }
    private func validateReceiptIdentity(_ value: DictionaryVerificationReceipt, resource: DictionaryResource, releaseID: String, file: URL) throws {
        try validateReceiptBinding(value, resource: resource, releaseID: releaseID, file: file)
        guard value.fileIdentity == (try dictionaryFileIdentity(file)) else {
            throw DictionaryDistributionError.invalid("Dictionary verification receipt mismatch")
        }
    }

    private func validateReceiptBinding(_ value: DictionaryVerificationReceipt, resource: DictionaryResource, releaseID: String, file: URL) throws {
        guard value.resourceID == resource.id, value.releaseID == releaseID,
              value.byteLength == UInt64(exactly: resource.byteLength), value.sha256 == resource.sha256,
              value.relativePath == (try dictionaryRelativePath(root: root, file: file)),
              value.byteLength == UInt64(try fileLength(file)) else {
            throw DictionaryDistributionError.invalid("Dictionary verification receipt mismatch")
        }
    }

    private func fileLength(_ file: URL) throws -> Int64 {
        let values = try file.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize else { throw DictionaryDistributionError.invalid("Missing dictionary resource") }
        return Int64(size)
    }

    func saveJSON<T: Encodable>(_ value: T, at file: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
    /// Update checks verify every expected resource, even ones a working keyboard can skip.
    package func isComplete(_ installed: InstalledDictionaryRelease, expecting ids: Set<String>) -> Bool {
        do {
            let receipts = try receiptIndex()?.receipts(forReleaseID: installed.release.releaseID)
            for resource in installed.release.resources where ids.contains(resource.id) {
                let file = installed.url(resource: resource)
                _ = try dictionaryRelativePath(root: root, file: file)
                if let receipts {
                    guard let receipt = receipts[resource.id],
                          receiptMatches(receipt, resource: resource, installed: installed) else { return false }
                }
                try verify(resource, at: file)
            }
            return true
        } catch { return false }
    }

    func verify(_ resource: DictionaryResource, at file: URL) throws {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              Int64(values.fileSize ?? -1) == resource.byteLength,
              try dictionarySHA256(file: file) == resource.sha256 else {
            throw DictionaryDistributionError.resourceMismatch(resource.filename)
        }
    }


    func load(_ id: String?) throws -> InstalledDictionaryRelease? {
        guard let id else { return nil }
        guard DictionaryRelease.validReleaseID(id) else { throw DictionaryDistributionError.invalid("Invalid installed dictionary ID") }
        let directory = root.appendingPathComponent("releases/\(id)")
        let manifestBytes = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        let release = try DictionaryRelease.decodeManifest(manifestBytes)
        guard release.releaseID == id else { throw DictionaryDistributionError.invalid("Installed dictionary identity mismatch") }
        return InstalledDictionaryRelease(directory: directory, release: release, manifestBytes: manifestBytes)
    }

    private func state() throws -> State {
        let file = root.appendingPathComponent("active.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return State() }
        return try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
    }

    private func save(_ value: State) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // One atomic record keeps active, previous and rollback suppression coherent after a crash.
        try JSONEncoder().encode(value).write(to: root.appendingPathComponent("active.json"), options: .atomic)
    }
}
