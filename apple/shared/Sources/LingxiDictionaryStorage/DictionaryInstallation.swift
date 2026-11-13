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
        return InstalledDictionaryRelease(directory: destination, release: release)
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
