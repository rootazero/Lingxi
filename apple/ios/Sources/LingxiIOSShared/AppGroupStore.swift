import Foundation

public enum IOSConfigurationStorage: Sendable { case shared, local, memory }

public struct IOSConfigurationLoadResult: Sendable {
    public let configuration: IOSConfiguration
    /// Use this effective store for subsequent keyboard scheme saves, not the failed shared store.
    public let store: AppGroupStore
    public let issue: IOSConfigurationStoreError?
}

/// The App uses only the shared store. The extension may supply its own local fallback directory.
public struct AppGroupStore: IOSConfigurationStore, Sendable {
    public static let groupIdentifier = "group.com.lingxi.shared"
    public let storage: IOSConfigurationStorage
    private let directoryURL: URL?
    private let localDirectoryURL: URL?

    public init(sharedDirectoryURL: URL?, localDirectoryURL: URL? = nil) {
        directoryURL = sharedDirectoryURL ?? localDirectoryURL
        storage = sharedDirectoryURL != nil ? .shared : (localDirectoryURL != nil ? .local : .memory)
        self.localDirectoryURL = localDirectoryURL
    }

    public static func sharedContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    public static func shared() -> Self { Self(sharedDirectoryURL: sharedContainerURL()) }

    public func load() throws(IOSConfigurationStoreError) -> IOSConfiguration {
        guard let directoryURL else { throw .sharedContainerUnavailable }
        guard let data = try readExisting(directoryURL.appendingPathComponent("config.json")) else {
            return IOSConfiguration()
        }
        return try decode(data)
    }

    /// Report the boundary failure once on activation, while retaining an entirely local L1.
    /// The keyboard owns its in-memory configuration even if saving through this store fails.
    public func loadForActivation() -> IOSConfigurationLoadResult {
        do {
            return IOSConfigurationLoadResult(configuration: try load(), store: self,
                issue: storage == .shared ? nil : .sharedContainerUnavailable)
        } catch {
            if storage == .shared, let localDirectoryURL {
                let fallback = Self(sharedDirectoryURL: nil, localDirectoryURL: localDirectoryURL).loadForActivation()
                return IOSConfigurationLoadResult(configuration: fallback.configuration, store: fallback.store, issue: error)
            }
            return IOSConfigurationLoadResult(configuration: IOSConfiguration(),
                store: Self(sharedDirectoryURL: nil), issue: error)
        }
    }

    public func save(_ configuration: IOSConfiguration) throws(IOSConfigurationStoreError) {
        guard let directoryURL else { throw .sharedContainerUnavailable }
        let url = directoryURL.appendingPathComponent("config.json")
        var object: [String: Any] = [:]
        if let existing = try readExisting(url) {
            _ = try decode(existing) // Do not silently destroy corrupt or newer schemas.
            do {
                guard let decoded = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                    throw IOSConfigurationStoreError.invalidJSON
                }
                object = decoded
            } catch { throw .invalidJSON }
        }
        // Merge known values into the latest JSON, preserving fields this phase does not own.
        object["schemaVersion"] = nil
        object["scheme"] = nil
        object["version"] = configuration.schemaVersion
        object["inputScheme"] = configuration.inputScheme
        object["cloudApiKey"] = configuration.cloudApiKey
        object["showPinyinInCandidates"] = configuration.showPinyinInCandidates
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try writePrivately(data, to: url, directory: directoryURL)
        } catch { throw .writeFailed }
    }

    private func readExisting(_ url: URL) throws(IOSConfigurationStoreError) -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw .readFailed }
    }

    private func decode(_ data: Data) throws(IOSConfigurationStoreError) -> IOSConfiguration {
        do { return try JSONDecoder().decode(IOSConfiguration.self, from: data) }
        catch let error as IOSConfigurationStoreError { throw error }
        catch { throw .invalidJSON }
    }

    private func writePrivately(_ data: Data, to url: URL, directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let staging = directory.appendingPathComponent(".config-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("config.json")
        try data.write(to: temporary, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if files.fileExists(atPath: url.path) {
            _ = try files.replaceItemAt(url, withItemAt: temporary, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: temporary, to: url)
        }
    }
}

public enum IOSResourceError: Error, Equatable, Sendable {
    case dictionaryUnavailable
    case domainDictionaryUnavailable
}

/// Extension-owned resources only. Settings must never invoke the learning-directory factory.
public struct IOSResourcePaths: Sendable {
    public let dictionaryPath: String
    public let domainPath: String?
    public let learningDirectoryPath: String?
    public let learningStorageUnavailable: Bool
    public static let learningDirectoryName = "KeyboardLearning"

    public init(
        dictionaryPath: String, domainPath: String? = nil, learningDirectoryPath: String? = nil
    ) throws(IOSResourceError) {
        let files = FileManager.default
        guard Self.isReadableRegularFile(dictionaryPath, files: files) else { throw .dictionaryUnavailable }
        if let domainPath, !Self.isReadableRegularFile(domainPath, files: files) {
            throw .domainDictionaryUnavailable
        }
        self.dictionaryPath = dictionaryPath
        self.domainPath = domainPath
        var isDirectory: ObjCBool = false
        let available: Bool
        if let learningDirectoryPath, Self.isAbsolutePath(learningDirectoryPath) {
            available = files.fileExists(atPath: learningDirectoryPath, isDirectory: &isDirectory)
                && isDirectory.boolValue && files.isReadableFile(atPath: learningDirectoryPath)
                && files.isWritableFile(atPath: learningDirectoryPath)
        } else { available = false }
        self.learningDirectoryPath = available ? learningDirectoryPath : nil
        learningStorageUnavailable = !available
    }

    public static func forKeyboard(
        extensionBundle: Bundle = .main, sharedDirectoryURL: URL?
    ) throws(IOSResourceError) -> Self {
        let base = extensionBundle.url(forResource: "base", withExtension: "lx", subdirectory: "Dictionaries")
        let legacy = extensionBundle.url(forResource: "lingxi_dictionary", withExtension: "lx",
                                         subdirectory: "Dictionaries")
        let dictionary = base ?? legacy
        guard let dictionary else { throw .dictionaryUnavailable }
        let domain: URL?
        if base != nil {
            guard let completeDomain = extensionBundle.url(forResource: "domain", withExtension: "lx",
                                                            subdirectory: "Dictionaries") else {
                throw .domainDictionaryUnavailable
            }
            domain = completeDomain
        } else {
            domain = nil
        }
        let learning = sharedDirectoryURL?.appendingPathComponent(learningDirectoryName, isDirectory: true)
        if let learning {
            do {
                try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                return try Self(dictionaryPath: dictionary.path, domainPath: domain?.path)
            }
        }
        return try Self(dictionaryPath: dictionary.path, domainPath: domain?.path,
                        learningDirectoryPath: learning?.path)
    }

    private static func isReadableRegularFile(_ path: String, files: FileManager) -> Bool {
        guard isAbsolutePath(path), files.isReadableFile(atPath: path) else { return false }
        var isDirectory: ObjCBool = false
        return files.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private static func isAbsolutePath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.utf8.contains(0)
    }
}
