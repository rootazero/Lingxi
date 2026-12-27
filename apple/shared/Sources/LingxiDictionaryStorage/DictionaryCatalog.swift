import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum DictionaryDistributionError: Error, LocalizedError, Sendable {
    case invalid(String)
    /// Failures the user is told about specifically; the texts here are for logs.
    case tooManyLexicons, noPreviousRelease
    case newerWantedList(schema: Int), resourceMismatch(String)
    public var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .tooManyLexicons: "Dictionary selection exceeds the 256 lexicon limit"
        case .noPreviousRelease: "No previous dictionary installation"
        case .newerWantedList(let schema): "Unsupported optional dictionary list schema: \(schema)"
        case .resourceMismatch(let filename): "Dictionary resource mismatch: \(filename)"
        }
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
    // The distribution adapter's limit; flat lexicon manifests have a separate contract.
    static func validateManifestSize(_ bytes: Data) throws {
        guard bytes.count <= 256 * 1024 else { throw DictionaryDistributionError.invalid("Dictionary release manifest too large") }
    }

    public static func decodeManifest(_ bytes: Data) throws -> Self {
        try validateManifestSize(bytes)
        return try JSONDecoder().decode(Self.self, from: bytes)
    }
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

    // Must match the native distribution adapter's MAX_LEXICONS.
    static let maxLexicons = 256
    var lexiconCount: Int { resources.filter { $0.kind == "base" || $0.kind == "extension" }.count }

    func validateLexiconCount(selectedExtensions: Int) throws {
        guard lexiconCount + selectedExtensions <= Self.maxLexicons else {
            throw DictionaryDistributionError.tooManyLexicons
        }
    }

    public func validate(capabilities supported: [String: Int]) throws {
        let wubi = resources.filter { $0.kind == "wubi86" }
        guard wubi.isEmpty ? capabilities["wubi86"] == nil
                : wubi.count == 1 && capabilities["wubi86"] == 1 && wubi[0].filename.hasSuffix(".lx") else {
            throw DictionaryDistributionError.invalid("Invalid Wubi 86 resource or capability")
        }
        try validateLexiconCount(selectedExtensions: 0)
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
                  ["base", "extension", "english", "emoji", "emoji_search", "levels", "auxiliary", "metadata", "license", "wubi86"].contains(resource.kind),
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

    /// `YY.M.D` without leading zeros.
    /// IDs published up to 2026-12-27 look like `2026.12.27.1` and stay valid.
    public static func validReleaseID(_ value: String) -> Bool {
        value.wholeMatch(of: /[0-9]{2}\.[1-9][0-9]?\.[1-9][0-9]?/) != nil
            || value.wholeMatch(of: /[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]+/) != nil
    }

    /// Both forms as year, month, day and number, so that `26.12.28` is newer than `2026.12.27.1`.
    static func releaseOrder(_ id: String) -> [Int] {
        var order = id.split(separator: ".").map { Int($0) ?? 0 }
        order[0] %= 100
        return order.count == 3 ? order + [1] : order
    }

    public static func validateURL(_ url: URL) throws {
        guard url.user == nil, url.password == nil, url.fragment == nil, url.host != nil,
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(url.host!)) else {
            throw DictionaryDistributionError.invalid("Dictionary downloads require HTTPS")
        }
    }
}

public struct DictionaryFileIdentity: Codable, Equatable, Sendable {
    public let modifiedSeconds: UInt64
    public let modifiedNanoseconds: UInt32
    public init(modifiedSeconds: UInt64, modifiedNanoseconds: UInt32) {
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
    }
    enum CodingKeys: String, CodingKey {
        case modifiedSeconds = "modified_seconds"
        case modifiedNanoseconds = "modified_nanoseconds"
    }
}

public struct DictionaryVerificationReceipt: Codable, Equatable, Sendable {
    public let resourceID: String
    public let releaseID: String?
    public let relativePath: String
    public let byteLength: UInt64
    public let sha256: String
    public let fileIdentity: DictionaryFileIdentity
    public init(resourceID: String, releaseID: String?, relativePath: String, byteLength: UInt64, sha256: String, fileIdentity: DictionaryFileIdentity) {
        self.resourceID = resourceID
        self.releaseID = releaseID
        self.relativePath = relativePath
        self.byteLength = byteLength
        self.sha256 = sha256
        self.fileIdentity = fileIdentity
    }
    enum CodingKeys: String, CodingKey {
        case resourceID = "resource_id", releaseID = "release_id", relativePath = "relative_path"
        case byteLength = "byte_length", sha256, fileIdentity = "file_identity"
    }
}

public enum DictionaryImportProvenance: String, Codable, Sendable {
    case migratedLegacy = "migrated_legacy"
    case user
}

public struct DictionaryImportedResource: Codable, Equatable, Sendable {
    public let id: String
    public let kind: String
    public let path: String
    public let byteLength: UInt64
    public let entryCount: UInt32
    public let provenance: DictionaryImportProvenance
    public let receipt: DictionaryVerificationReceipt
    public let sourceFilename: String?
    public let sourceRelativePath: String?
    public let license: String
    public let attribution: String
    public init(id: String, kind: String, path: String, byteLength: UInt64, entryCount: UInt32,
                provenance: DictionaryImportProvenance = .migratedLegacy, receipt: DictionaryVerificationReceipt,
                sourceFilename: String? = nil, sourceRelativePath: String? = nil,
                license: String = "unknown", attribution: String = "unknown") {
        self.id = id; self.kind = kind; self.path = path; self.byteLength = byteLength; self.entryCount = entryCount
        self.provenance = provenance; self.receipt = receipt
        self.sourceFilename = sourceFilename; self.sourceRelativePath = sourceRelativePath
        self.license = license; self.attribution = attribution
    }
    enum CodingKeys: String, CodingKey {
        case id, kind, path, byteLength = "byte_length", entryCount = "entry_count", provenance, receipt, license, attribution
        case sourceFilename = "source_filename", sourceRelativePath = "source_relative_path"
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id); kind = try values.decode(String.self, forKey: .kind)
        path = try values.decode(String.self, forKey: .path); byteLength = try values.decode(UInt64.self, forKey: .byteLength)
        entryCount = try values.decode(UInt32.self, forKey: .entryCount)
        provenance = try values.decodeIfPresent(DictionaryImportProvenance.self, forKey: .provenance) ?? .migratedLegacy
        receipt = try values.decode(DictionaryVerificationReceipt.self, forKey: .receipt)
        sourceFilename = try values.decodeIfPresent(String.self, forKey: .sourceFilename)
        sourceRelativePath = try values.decodeIfPresent(String.self, forKey: .sourceRelativePath)
        license = try values.decodeIfPresent(String.self, forKey: .license) ?? "unknown"
        attribution = try values.decodeIfPresent(String.self, forKey: .attribution) ?? "unknown"
    }
}

public struct DictionaryImportValidation: Sendable {
    public let formatVersion: Int
    public let entryCount: UInt32
    public init(formatVersion: Int, entryCount: UInt32) { self.formatVersion = formatVersion; self.entryCount = entryCount }
}

public struct DictionarySelectionState: Codable, Equatable, Sendable {
    public var selectedBaseID: String?
    public var enabledExtensionIDs: Set<String>
    // Kept in the same atomic write as enablement, so marker retries never undo a user choice.
    var appliedLegacyExtensionDefaults: Set<String>?
    public init(selectedBaseID: String? = nil, enabledExtensionIDs: Set<String> = []) {
        self.selectedBaseID = selectedBaseID; self.enabledExtensionIDs = enabledExtensionIDs
    }
    enum CodingKeys: String, CodingKey {
        case selectedBaseID = "selected_base_id", enabledExtensionIDs = "enabled_extension_ids"
        case appliedLegacyExtensionDefaults = "applied_legacy_extension_defaults"
    }
}

public struct DictionarySelectedResources: Sendable {
    public let base: URL?
    public let extensions: [URL]
    public init(base: URL?, extensions: [URL]) { self.base = base; self.extensions = extensions }
}

func dictionaryFileIdentity(_ file: URL) throws -> DictionaryFileIdentity {
    var value = stat()
    guard stat(file.path, &value) == 0 else { throw DictionaryDistributionError.invalid("Unable to stat dictionary resource") }
    #if canImport(Darwin)
    let modified = value.st_mtimespec
    #else
    let modified = value.st_mtim
    #endif
    guard let seconds = UInt64(exactly: modified.tv_sec), let nanos = UInt32(exactly: modified.tv_nsec) else {
        throw DictionaryDistributionError.invalid("Unrepresentable dictionary modification time")
    }
    return DictionaryFileIdentity(modifiedSeconds: seconds, modifiedNanoseconds: nanos)
}

func dictionaryRelativePath(root: URL, file: URL) throws -> String {
    let rootPath = root.standardizedFileURL.path
    let filePath = file.standardizedFileURL.path
    guard filePath.hasPrefix(rootPath + "/"), file.resolvingSymlinksInPath() == file.standardizedFileURL else {
        throw DictionaryDistributionError.invalid("Dictionary path escapes distribution root")
    }
    return String(filePath.dropFirst(rootPath.count + 1))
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
            let matchesSeries = entry.series == "wubi86-v1"
                ? entry.capabilities["wubi86"] == 1
                : entry.capabilities["wubi86"] == nil
            return matchesSeries && !withdrawnReleaseIDs.contains(entry.releaseID)
                && entry.capabilities.allSatisfy { capabilities[$0.key, default: 0] >= $0.value }
        }.max {
            DictionaryRelease.releaseOrder($0.releaseID).lexicographicallyPrecedes(DictionaryRelease.releaseOrder($1.releaseID))
        }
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
