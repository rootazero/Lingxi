import Foundation

public struct InstalledDictionaryRelease: Sendable {
    public let directory: URL
    public let release: DictionaryRelease
    public func url(for id: String) -> URL? {
        release.resources.first(where: { $0.id == id }).map { url(resource: $0) }
    }
    public func url(kind: String) -> URL? {
        release.resources.first(where: { $0.kind == kind }).map { url(resource: $0) }
    }

    public func url(resource: DictionaryResource) -> URL {
        let root = directory.deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent(resource.installedPath(releaseID: release.releaseID))
    }
}

extension DictionaryResource {
    func installedPath(releaseID: String) -> String {
        let category: String? = switch kind {
        case "base", "english", "emoji", "emoji_search", "levels": "base"
        case "extension": "extensions"
        case "auxiliary": "auxiliary"
        default: nil
        }
        if let category { return "\(category)/official/\(releaseID)/\(filename)" }
        return "releases/\(releaseID)/\(filename)"
    }
}

public struct DictionaryInstallation: Sendable {
    public let root: URL
    private struct State: Codable {
        var active: String?
        var previous: String?
        var blocked: Set<String> = []
    }

    public init(root: URL) { self.root = root }

    public func active() throws -> InstalledDictionaryRelease? {
        try load(state().active)
    }
    public func receipts() throws -> [String: DictionaryVerificationReceipt] {
        let file = root.appendingPathComponent("receipts.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: DictionaryVerificationReceipt].self, from: Data(contentsOf: file))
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
        let imported = try importedResources()
        let ids = Set(imported.map(\.id))
        guard value.selectedBaseID == nil || ids.contains(value.selectedBaseID!),
              value.enabledExtensionIDs.isSubset(of: ids) else {
            throw DictionaryDistributionError.invalid("Unknown imported dictionary selection")
        }
        try saveJSON(value, at: root.appendingPathComponent("selection.json"))
    }

    /// Backfills only missing receipts after the host has validated the existing payload.
    /// The validator owns LX format and entry-count checks; this boundary owns identity and SHA.
    public func backfillReceipts(validate: @Sendable (URL, DictionaryResource) throws -> Void = { _, _ in }) throws {
        guard let installed = try active() else { return }
        var values = try receipts()
        for resource in installed.release.resources {
            let file = installed.url(resource: resource)
            let key = resource.id
            if values[key] == nil {
                try validate(file, resource)
                values[key] = try receipt(resourceID: resource.id, releaseID: installed.release.releaseID, file: file)
            } else {
                try validateReceipt(values[key]!, resourceID: resource.id, releaseID: installed.release.releaseID, file: file)
            }
        }
        try saveJSON(values, at: root.appendingPathComponent("receipts.json"))
    }

    /// Imports each legacy source independently. The record is the visibility marker: an orphaned
    /// staged/payload file is deliberately ignored on the next scan and never deletes its source.
    @discardableResult
    public func importLegacy(sources: [(url: URL, kind: String)], validate: @Sendable (URL, String) throws -> DictionaryImportValidation) throws -> [DictionaryImportedResource] {
        var records = try importedResources()
        for source in sources {
            guard ["base", "extension"].contains(source.kind), source.url.pathExtension == "lx",
                  FileManager.default.fileExists(atPath: source.url.path) else { continue }
            let validation = try validate(source.url, source.kind)
            guard validation.formatVersion == 1, validation.entryCount > 0 else {
                throw DictionaryDistributionError.invalid("Legacy dictionary format or entry count is invalid")
            }
            let digest = try dictionarySHA256(file: source.url)
            let id = "legacy-\(source.kind)-\(digest.prefix(16))"
            let relative = "\(source.kind == "base" ? "base" : "extensions")/imported/\(id).lx"
            let target = root.appendingPathComponent(relative)
            if records.contains(where: { $0.id == id }) { continue }
            let staging = root.appendingPathComponent("staging/import-\(id)-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                try FileManager.default.copyItem(at: source.url, to: staging)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !FileManager.default.fileExists(atPath: target.path) { try FileManager.default.moveItem(at: staging, to: target) }
                let record = DictionaryImportedResource(id: id, kind: source.kind, path: relative,
                    byteLength: UInt64(try fileLength(target)), entryCount: validation.entryCount,
                    receipt: try receipt(resourceID: id, releaseID: nil, file: target))
                records.append(record)
                try saveJSON(records, at: root.appendingPathComponent("imports.json"))
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }
        return records
    }

    public func selectedResources() throws -> DictionarySelectedResources {
        let official = try active()
        let records = try importedResources()
        let state = try selection()
        let importedExtensions = records.filter { $0.kind == "extension" && state.enabledExtensionIDs.contains($0.id) }
            .sorted { $0.id < $1.id }.compactMap { root.appendingPathComponent($0.path) }
        if let official, let base = official.url(kind: "base") { return DictionarySelectedResources(base: base, extensions: importedExtensions) }
        let selected = records.first { $0.kind == "base" && $0.id == state.selectedBaseID }.map { root.appendingPathComponent($0.path) }
        return DictionarySelectedResources(base: selected, extensions: importedExtensions)
    }


    public func previous() throws -> InstalledDictionaryRelease? {
        try load(state().previous)
    }

    public func blockedReleaseIDs() throws -> Set<String> { try state().blocked }

    public func prepare(stage: URL, release: DictionaryRelease, capabilities: [String: Int]) throws -> InstalledDictionaryRelease {
        try release.validate(capabilities: capabilities)
        let stagingRoot = root.appendingPathComponent("staging").standardizedFileURL
        guard stage.standardizedFileURL.path.hasPrefix(stagingRoot.path + "/"),
              stage.resolvingSymlinksInPath() == stage.standardizedFileURL else {
            throw DictionaryDistributionError.invalid("Invalid dictionary staging directory")
        }
        try verify(release) { stage.appendingPathComponent($0.filename) }
        let destination = root.appendingPathComponent("releases/\(release.releaseID)")
        if FileManager.default.fileExists(atPath: destination.path) {
            guard let existing = try load(release.releaseID), existing.release == release else {
                throw DictionaryDistributionError.invalid("Published dictionary release changed: \(release.releaseID)")
            }
            try verify(release) { existing.url(resource: $0) }
            try FileManager.default.removeItem(at: stage)
            return existing
        }
        // Category directories may be left by an interrupted prepare, but are never
        // active until the completed manifest and single active record are committed.
        for category in ["base", "extensions", "auxiliary"] {
            let files = release.resources.filter { $0.installedPath(releaseID: release.releaseID).hasPrefix(category + "/") }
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
        try JSONEncoder().encode(release).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        try FileManager.default.moveItem(at: stage, to: destination)
        let installed = InstalledDictionaryRelease(directory: destination, release: release)
        try writeReceipts(for: release, installation: installed)
        return installed
    }

    /// Call only after the platform validates actual formats/engine initialization.
    /// Live engines retain old resources and adopt this record at their own safe boundary.
    public func activate(_ installation: InstalledDictionaryRelease) throws {
        guard installation.directory.standardizedFileURL == root.appendingPathComponent("releases/\(installation.release.releaseID)").standardizedFileURL,
              try load(installation.release.releaseID)?.release == installation.release else {
            throw DictionaryDistributionError.invalid("Unprepared dictionary installation")
        }
        var value = try state()
        guard value.active != installation.release.releaseID else { return }
        value.previous = value.active
        value.active = installation.release.releaseID
        try save(value)
    }

    public func rollback() throws {
        var value = try state()
        guard let previous = value.previous, let target = try load(previous) else {
            throw DictionaryDistributionError.invalid("No previous dictionary installation")
        }
        try verify(target.release) { target.url(resource: $0) }
        if let active = value.active { value.blocked.insert(active) }
        value.previous = nil
        value.active = previous
        try save(value)
    }

    private func writeReceipts(for release: DictionaryRelease, installation: InstalledDictionaryRelease) throws {
        var values = try receipts()
        for resource in release.resources {
            let file = installation.url(resource: resource)
            values[resource.id] = try receipt(resourceID: resource.id, releaseID: release.releaseID, file: file)
        }
        try saveJSON(values, at: root.appendingPathComponent("receipts.json"))
    }

    private func receipt(resourceID: String, releaseID: String?, file: URL) throws -> DictionaryVerificationReceipt {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw DictionaryDistributionError.invalid("Dictionary resource is not a regular file") }
        let length = UInt64(try fileLength(file))
        return DictionaryVerificationReceipt(resourceID: resourceID, releaseID: releaseID,
            relativePath: try dictionaryRelativePath(root: root, file: file), byteLength: length,
            sha256: try dictionarySHA256(file: file), fileIdentity: try dictionaryFileIdentity(file))
    }

    private func validateReceipt(_ value: DictionaryVerificationReceipt, resourceID: String, releaseID: String, file: URL) throws {
        guard value.resourceID == resourceID, value.releaseID == releaseID,
              value.relativePath == (try dictionaryRelativePath(root: root, file: file)),
              value.byteLength == UInt64(try fileLength(file)), value.fileIdentity == (try dictionaryFileIdentity(file)),
              value.sha256 == (try dictionarySHA256(file: file)) else {
            throw DictionaryDistributionError.invalid("Dictionary verification receipt mismatch")
        }
    }

    private func fileLength(_ file: URL) throws -> Int64 {
        let values = try file.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize else { throw DictionaryDistributionError.invalid("Missing dictionary resource") }
        return Int64(size)
    }

    private func saveJSON<T: Encodable>(_ value: T, at file: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
    }
    private func verify(_ release: DictionaryRelease, url: (DictionaryResource) -> URL) throws {
        for resource in release.resources {
            let file = url(resource)
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  Int64(values.fileSize ?? -1) == resource.byteLength,
                  try dictionarySHA256(file: file) == resource.sha256 else {
                throw DictionaryDistributionError.invalid("Dictionary resource mismatch: \(resource.filename)")
            }
        }
    }


    private func load(_ id: String?) throws -> InstalledDictionaryRelease? {
        guard let id else { return nil }
        guard DictionaryRelease.validReleaseID(id) else { throw DictionaryDistributionError.invalid("Invalid installed dictionary ID") }
        let directory = root.appendingPathComponent("releases/\(id)")
        let release = try JSONDecoder().decode(DictionaryRelease.self, from: Data(contentsOf: directory.appendingPathComponent("manifest.json")))
        guard release.releaseID == id else { throw DictionaryDistributionError.invalid("Installed dictionary identity mismatch") }
        return InstalledDictionaryRelease(directory: directory, release: release)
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
