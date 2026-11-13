import CryptoKit
import Foundation

public enum DictionaryDistributionError: Error, LocalizedError, Sendable {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let message): message }
    }
}

public struct DictionaryResource: Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var version: String
    public var formatVersion: Int
    public var url: URL
    public var filename: String
    public var byteLength: Int64
    public var sha256: String
    public var dependencies: [String]
    public var license: String
    enum CodingKeys: String, CodingKey {
        case id, kind, version, url, filename, sha256, dependencies, license
        case formatVersion = "format_version", byteLength = "byte_length"
    }
}

public struct DictionaryRelease: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var releaseID: String
    public var toolRevision: String
    public var sourceRevision: String
    public var capabilities: [String: Int]
    public var defaultResourceIDs: [String]
    public var resources: [DictionaryResource]
    enum CodingKeys: String, CodingKey {
        case capabilities, resources
        case schemaVersion = "schema_version", releaseID = "release_id"
        case toolRevision = "tool_revision", sourceRevision = "source_revision"
        case defaultResourceIDs = "default_resource_ids"
    }

    public func validate(capabilities supported: [String: Int]) throws {
        guard schemaVersion == 1, Self.validReleaseID(releaseID),
              toolRevision.wholeMatch(of: /[0-9a-f]{40}/) != nil,
              sourceRevision.wholeMatch(of: /[0-9a-f]{40}/) != nil,
              !capabilities.isEmpty, capabilities.allSatisfy({ $0.value > 0 && supported[$0.key, default: 0] >= $0.value }) else {
            throw DictionaryDistributionError.invalid("Unsupported dictionary schema, revision or capabilities")
        }
        let ids = Set(resources.map(\.id))
        guard !resources.isEmpty, ids.count == resources.count,
              Set(resources.map(\.filename)).count == resources.count,
              resources.filter({ $0.kind == "base" }).count == 1,
              !defaultResourceIDs.isEmpty, Set(defaultResourceIDs).isSubset(of: ids) else {
            throw DictionaryDistributionError.invalid("Invalid dictionary resource set")
        }
        let licenses = Set(resources.filter({ $0.kind == "license" }).map(\.id))
        for resource in resources {
            guard Self.validName(resource.id), Self.validName(resource.filename), resource.filename != "manifest.json",
                  resource.version == releaseID, resource.formatVersion == 1,
                  ["base", "extension", "english", "emoji", "emoji_search", "levels", "auxiliary", "metadata", "license"].contains(resource.kind),
                  resource.byteLength > 0, resource.sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
                  !resource.license.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  Set(resource.dependencies).isSubset(of: ids),
                  resource.kind == "license" || !Set(resource.dependencies).isDisjoint(with: licenses) else {
                throw DictionaryDistributionError.invalid("Invalid resource metadata or dependency: \(resource.id)")
            }
            try Self.validateURL(resource.url)
        }
        func visit(_ id: String, path: Set<String>) throws {
            guard !path.contains(id) else { throw DictionaryDistributionError.invalid("Cyclic resource dependency") }
            for dependency in resources.first(where: { $0.id == id })!.dependencies {
                try visit(dependency, path: path.union([id]))
            }
        }
        for id in ids { try visit(id, path: []) }
    }

    public static func validName(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil && value != "." && value != ".."
    }

    public static func validReleaseID(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+/) != nil
    }

    public static func validateURL(_ url: URL) throws {
        guard url.user == nil, url.password == nil, url.fragment == nil, url.host != nil,
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(url.host!)) else {
            throw DictionaryDistributionError.invalid("Dictionary downloads require HTTPS")
        }
    }
}

public struct DictionaryCatalog: Codable, Sendable {
    public static let supportedCapabilities = ["lx": 1, "english": 1, "emoji": 1, "auxiliary": 1, "lexical_tables": 1]
    public struct Entry: Codable, Equatable, Sendable {
        public var series: String
        public var releaseID: String
        public var manifestURL: URL
        public var manifestSHA256: String
        public var capabilities: [String: Int]
        enum CodingKeys: String, CodingKey {
            case series, capabilities
            case releaseID = "release_id", manifestURL = "manifest_url", manifestSHA256 = "manifest_sha256"
        }
    }
    public var schemaVersion: Int
    public var releases: [Entry]
    public var withdrawnReleaseIDs: [String]
    enum CodingKeys: String, CodingKey {
        case releases
        case schemaVersion = "schema_version", withdrawnReleaseIDs = "withdrawn_release_ids"
    }

    public func compatibleRelease(capabilities: [String: Int]) throws -> Entry? {
        guard schemaVersion == 1, Set(releases.map(\.series)).count == releases.count,
              withdrawnReleaseIDs.allSatisfy(DictionaryRelease.validReleaseID) else {
            throw DictionaryDistributionError.invalid("Unsupported or invalid dictionary channel")
        }
        for entry in releases {
            guard DictionaryRelease.validName(entry.series), DictionaryRelease.validReleaseID(entry.releaseID),
                  entry.manifestSHA256.wholeMatch(of: /[0-9a-f]{64}/) != nil, !entry.capabilities.isEmpty,
                  entry.capabilities.values.allSatisfy({ $0 > 0 }) else {
                throw DictionaryDistributionError.invalid("Invalid dictionary channel entry")
            }
            try DictionaryRelease.validateURL(entry.manifestURL)
        }
        return releases.filter { entry in
            !withdrawnReleaseIDs.contains(entry.releaseID) && entry.capabilities.allSatisfy { capabilities[$0.key, default: 0] >= $0.value }
        }.max { $0.releaseID.compare($1.releaseID, options: .numeric) == .orderedAscending }
    }
}

public func dictionarySHA256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

public func dictionarySHA256(file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hash = SHA256()
    while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty { hash.update(data: block) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
