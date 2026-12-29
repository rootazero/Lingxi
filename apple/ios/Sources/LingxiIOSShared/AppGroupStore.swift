import LingxiDictionaryStorage
import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum IOSConfigurationStorage: Sendable { case shared, local, memory }

public struct IOSConfigurationLoadResult: Sendable {
    public let configuration: IOSConfiguration
    /// Use this effective store for subsequent keyboard scheme saves, not the failed shared store.
    public let store: AppGroupStore
    public let issue: IOSConfigurationStoreError?
    public let liveSignal: IOSConfigurationLiveSignal?
}

/// Proves only that the validated activation file is still authoritative; never reloads settings.
public struct IOSConfigurationLiveSignal: Sendable {
    fileprivate let url: URL
    fileprivate let version: ConfigurationFileVersion
    fileprivate let revision: UInt64

    public func currentCloudRevision() -> UInt64? {
        currentCloudRevision(betweenChecks: {})
    }

    func currentCloudRevision(betweenChecks: () throws -> Void) rethrows -> UInt64? {
        // The writer marks, replaces, then unmarks. Check the marker FIRST: reversing
        // these reads would accept an old revision across a complete replacement.
        guard !AppGroupStore.cloudChangePending(in: url.deletingLastPathComponent()) else { return nil }
        try betweenChecks()
        return currentRevision()
    }

    public func currentRevision() -> UInt64? {
        ConfigurationFileVersion.readableVersion(at: url) == version ? revision : nil
    }
}

private struct ConfigurationFileVersion: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modificationSeconds: Int
    let modificationNanoseconds: Int
    let changeSeconds: Int
    let changeNanoseconds: Int

    init?(_ metadata: stat) {
        guard metadata.st_mode & S_IFMT == S_IFREG else { return nil }
        device = metadata.st_dev; inode = metadata.st_ino; size = metadata.st_size
        modificationSeconds = metadata.st_mtimespec.tv_sec
        modificationNanoseconds = metadata.st_mtimespec.tv_nsec
        changeSeconds = metadata.st_ctimespec.tv_sec
        changeNanoseconds = metadata.st_ctimespec.tv_nsec
    }

    static func version(of descriptor: Int32) -> Self? {
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { return nil }
        return Self(metadata)
    }

    static func pathVersion(at url: URL) -> Self? {
        var metadata = stat()
        guard url.path.withCString({ stat($0, &metadata) }) == 0 else { return nil }
        return Self(metadata)
    }

    static func readableVersion(at url: URL) -> Self? {
        // Opening read-only proves sandbox/ACL readability; stat alone cannot do that.
        let descriptor = url.path.withCString { open($0, O_RDONLY | O_CLOEXEC | O_NONBLOCK) }
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard let version = version(of: descriptor),
              pathVersion(at: url) == version else { return nil }
        return version
    }
}

/// The App uses only the shared store. The extension may supply its own local fallback directory.
public struct AppGroupStore: IOSConfigurationStore, Sendable {
    public static let groupIdentifier = "group.com.lingxi.shared"
    public let storage: IOSConfigurationStorage
    private let directoryURL: URL?
    public var configurationDirectoryURL: URL? { directoryURL }
    private let localDirectoryURL: URL?
    private let readConfigurationData: @Sendable (FileHandle) throws -> Data

    public init(
        sharedDirectoryURL: URL?, localDirectoryURL: URL? = nil,
        readConfigurationData: @escaping @Sendable (FileHandle) throws -> Data = { try $0.readToEnd() ?? Data() }
    ) {
        directoryURL = sharedDirectoryURL ?? localDirectoryURL
        storage = sharedDirectoryURL != nil ? .shared : (localDirectoryURL != nil ? .local : .memory)
        self.localDirectoryURL = localDirectoryURL
        self.readConfigurationData = readConfigurationData
    }

    private static let cloudMarker = ".lingxi-cloud-changing"

    fileprivate static func cloudChangePending(in directory: URL) -> Bool {
        var info = stat()
        return directory.appendingPathComponent(cloudMarker).path.withCString {
            lstat($0, &info) == 0 || errno != ENOENT
        }
    }

    public var cloudChangePending: Bool {
        guard storage == .shared, let directoryURL else { return false }
        return Self.cloudChangePending(in: directoryURL)
    }

    public static func sharedContainerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupIdentifier)
    }

    public static func shared() -> Self { Self(sharedDirectoryURL: sharedContainerURL()) }

    /// Installs the validated, immutable preview bytes under an app-owned name.
    public func storeAuxiliaryTable(_ data: Data) throws -> String {
        guard let directoryURL else { throw IOSConfigurationStoreError.sharedContainerUnavailable }
        guard !data.isEmpty, data.count <= 16 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let directory = directoryURL.appendingPathComponent("auxiliary", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let name = UUID().uuidString + ".tsv"
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return name
    }

    public func discardAuxiliaryTable(named name: String) throws {
        guard let directoryURL, !name.isEmpty, URL(fileURLWithPath: name).lastPathComponent == name,
              name != ".", name != ".." else { throw CocoaError(.fileReadInvalidFileName) }
        try FileManager.default.removeItem(at: directoryURL.appendingPathComponent("auxiliary").appendingPathComponent(name))
    }

    /// Returns the exact persisted bytes for iOS share/export. It never opens a file URL UI.
    public func exportedConfigurationData() throws(IOSConfigurationStoreError) -> Data {
        guard let directoryURL else { throw .sharedContainerUnavailable }
        let url = directoryURL.appendingPathComponent("config.json")
        if let existing = try readExisting(url) { return existing }
        do { return try JSONEncoder().encode(load()) }
        catch let error as IOSConfigurationStoreError { throw error }
        catch { throw .writeFailed }
    }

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
        do throws(IOSConfigurationStoreError) {
            guard let directoryURL else { throw .sharedContainerUnavailable }
            let url = directoryURL.appendingPathComponent("config.json")
            let snapshot = try readSnapshot(url)
            let configuration: IOSConfiguration
            if let snapshot { configuration = try decode(snapshot.data) }
            else { configuration = IOSConfiguration() }
            return IOSConfigurationLoadResult(configuration: configuration, store: self,
                issue: storage == .shared ? nil : .sharedContainerUnavailable,
                liveSignal: snapshot.map { IOSConfigurationLiveSignal(
                    url: url, version: $0.version, revision: configuration.behaviorRevision) })
        } catch {
            if storage == .shared, let localDirectoryURL {
                let fallback = Self(sharedDirectoryURL: nil, localDirectoryURL: localDirectoryURL,
                    readConfigurationData: readConfigurationData).loadForActivation()
                return IOSConfigurationLoadResult(configuration: fallback.configuration, store: fallback.store,
                    issue: error, liveSignal: fallback.liveSignal)
            }
            return IOSConfigurationLoadResult(configuration: IOSConfiguration(),
                store: Self(sharedDirectoryURL: nil), issue: error, liveSignal: nil)
        }
    }

    public func save(_ configuration: IOSConfiguration) throws(IOSConfigurationStoreError) {
        guard let directoryURL else { throw .sharedContainerUnavailable }
        let url = directoryURL.appendingPathComponent("config.json")
        do {
            try withConfigurationLock(directory: directoryURL) {
                let current = try readRecord(at: url)
                _ = try commit(configuration, replacing: current, in: directoryURL)
            }
        } catch let error as IOSConfigurationStoreError { throw error }
        catch { throw .writeFailed }
    }

    /// Applies one user action to the latest validated configuration while holding the
    /// fixed inter-process lock through read, revision, and private atomic replacement.
    public func mutate(_ mutation: (IOSConfiguration) throws -> IOSConfiguration) throws -> IOSConfiguration {
        guard let directoryURL else { throw IOSConfigurationStoreError.sharedContainerUnavailable }
        let url = directoryURL.appendingPathComponent("config.json")
        return try withConfigurationLock(directory: directoryURL) {
            let current = try readRecord(at: url)
            let requested = try mutation(current.configuration)
            return try commit(requested, replacing: current, in: directoryURL)
        }
    }

    /// Only an explicit confirmation in the App can remove a pre-existing marker.
    public func resumeCloud(confirmed: IOSConfiguration) throws -> Bool {
        guard storage == .shared, let directoryURL else { throw IOSConfigurationStoreError.sharedContainerUnavailable }
        return try withConfigurationLock(directory: directoryURL) {
            let current = try load()
            guard current == confirmed else { return false }
            guard current.behaviorRevision < .max else { throw IOSConfigurationStoreError.revisionExhausted }
            let marker = directoryURL.appendingPathComponent(Self.cloudMarker)
            var info = stat()
            guard marker.path.withCString({ lstat($0, &info) }) == 0, info.st_mode & S_IFMT == S_IFREG,
                  marker.path.withCString({ unlink($0) }) == 0 else { throw IOSConfigurationStoreError.writeFailed }
            return true
        }
    }

    // Called under the inter-process lock. A keyboard scheme save cannot clear an interrupted App change.
    private func commit(_ requested: IOSConfiguration,
                        replacing current: (configuration: IOSConfiguration, object: [String: Any]),
                        in directory: URL) throws -> IOSConfiguration {
        let old = current.configuration
        let changingCloud = storage == .shared && (
            old.cloudEndpoint != requested.cloudEndpoint || old.cloudModel != requested.cloudModel
            || old.cloudApiKey != requested.cloudApiKey || old.provider != requested.provider
            || old.aiMasterEnabled != requested.aiMasterEnabled || old.l2Enabled != requested.l2Enabled
            || old.privacyMode != requested.privacyMode || old.l2Consent != requested.l2Consent
            || old.l3AutoConsent != requested.l3AutoConsent || old.voiceCloudConsent != requested.voiceCloudConsent
            || old.l3AutoSentenceCorrection != requested.l3AutoSentenceCorrection
            || old.voiceEnabled != requested.voiceEnabled || old.voiceSettings.refinementEnabled != requested.voiceSettings.refinementEnabled
        )
        let hadMarker = cloudChangePending
        let marker = directory.appendingPathComponent(Self.cloudMarker)
        if changingCloud {
            let fd = marker.path.withCString { open($0, O_CREAT | O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600) }
            guard fd >= 0 else { throw IOSConfigurationStoreError.writeFailed }
            defer { close(fd) }
            guard ConfigurationFileVersion.version(of: fd) != nil else { throw IOSConfigurationStoreError.writeFailed }
        }
        let versioned = requested.withBehaviorRevision(try nextRevision(after: old))
        try writeConfiguration(versioned, preserving: current.object,
                               to: directory.appendingPathComponent("config.json"), directory: directory)
        if changingCloud, !hadMarker, marker.path.withCString({ unlink($0) }) != 0 { throw IOSConfigurationStoreError.writeFailed }
        return versioned
    }

    private func readRecord(at url: URL) throws(IOSConfigurationStoreError) ->
        (configuration: IOSConfiguration, object: [String: Any]) {
        guard let existing = try readExisting(url) else {
            return (IOSConfiguration(), [:])
        }
        let configuration = try decode(existing)
        do {
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw IOSConfigurationStoreError.invalidJSON
            }
            return (configuration, object)
        } catch let error as IOSConfigurationStoreError { throw error }
        catch { throw .invalidJSON }
    }

    private func nextRevision(after configuration: IOSConfiguration) throws(IOSConfigurationStoreError) -> UInt64 {
        guard configuration.behaviorRevision < UInt64.max else { throw .revisionExhausted }
        return configuration.behaviorRevision + 1
    }

    private func withConfigurationLock<T>(directory: URL, operation: () throws -> T) throws -> T {
        let files = FileManager.default
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
        } catch { throw IOSConfigurationStoreError.writeFailed }
        let lockURL = directory.appendingPathComponent(".lingxi-config.lock")
        let descriptor = lockURL.path.withCString {
            open($0, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        }
        guard descriptor >= 0 else { throw IOSConfigurationStoreError.writeFailed }
        defer { close(descriptor) }
        guard fchmod(descriptor, S_IRUSR | S_IWUSR) == 0 else {
            throw IOSConfigurationStoreError.writeFailed
        }
        guard flock(descriptor, LOCK_EX) == 0 else { throw IOSConfigurationStoreError.writeFailed }
        return try operation()
    }

    private func writeConfiguration(
        _ configuration: IOSConfiguration, preserving existing: [String: Any], to url: URL, directory: URL
    ) throws(IOSConfigurationStoreError) {
        do {
            let encoded = try JSONEncoder().encode(configuration)
            guard let owned = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                throw IOSConfigurationStoreError.writeFailed
            }
            var object = existing
            for (key, value) in owned { object[key] = value }
            object["cloudApiKey"] = configuration.cloudApiKey
            object["cloudKeyTarget"] = owned["cloudKeyTarget"]
            object["l2Consent"] = owned["l2Consent"]
            object["l3_auto_consent"] = owned["l3_auto_consent"]
            object["voiceCloudConsent"] = owned["voiceCloudConsent"]
            object.removeValue(forKey: "inputScheme") // Legacy runtime projection is no longer persisted.
            object.removeValue(forKey: "scheme") // schema-1 alias is decode-only.
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
            try writePrivately(data, to: url, directory: directory)
        } catch let error as IOSConfigurationStoreError { throw error }
        catch { throw .writeFailed }
    }

    private func readExisting(_ url: URL) throws(IOSConfigurationStoreError) -> Data? {
        try readSnapshot(url)?.data
    }

    private func readSnapshot(_ url: URL) throws(IOSConfigurationStoreError) ->
        (data: Data, version: ConfigurationFileVersion)? {
        let descriptor = url.path.withCString { open($0, O_RDONLY | O_CLOEXEC | O_NONBLOCK) }
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw .readFailed
        }
        defer { close(descriptor) }
        guard let before = ConfigurationFileVersion.version(of: descriptor) else {
            throw .readFailed
        }
        do {
            let data = try readConfigurationData(FileHandle(fileDescriptor: descriptor, closeOnDealloc: false))
            guard ConfigurationFileVersion.version(of: descriptor) == before,
                  ConfigurationFileVersion.readableVersion(at: url) == before else {
                throw IOSConfigurationStoreError.readFailed
            }
            return (data, before)
        } catch { throw .readFailed }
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

public enum IOSResourceError: Error, Equatable, Sendable, LocalizedError {
    case dictionaryUnavailable
    case domainDictionaryUnavailable

    public var errorDescription: String? {
        switch self {
        case .dictionaryUnavailable: "基础词库尚未就绪，请打开灵犀 App 完成词库初始化。"
        case .domainDictionaryUnavailable: "扩展词库不可用，请在灵犀 App 中检查词库。"
        }
    }
}

public enum IOSDictionarySource: Equatable, Sendable {
    case bundled
    case downloaded
}

public struct IOSResourceDiagnostics: Equatable, Sendable {
    public let dictionaryPath: String
    public let domainPath: String?
    public let learningDirectoryPath: String?
    public let learningStorageAvailable: Bool
    public let dictionarySource: IOSDictionarySource
    public let englishPath: String?
    public let emojiPath: String?
    public let levelsPath: String?

    public init(
        dictionaryPath: String, domainPath: String?, learningDirectoryPath: String?,
        learningStorageAvailable: Bool, dictionarySource: IOSDictionarySource,
        englishPath: String? = nil, emojiPath: String? = nil, levelsPath: String? = nil
    ) {
        self.dictionaryPath = dictionaryPath
        self.domainPath = domainPath
        self.learningDirectoryPath = learningDirectoryPath
        self.learningStorageAvailable = learningStorageAvailable
        self.dictionarySource = dictionarySource
        self.englishPath = englishPath
        self.emojiPath = emojiPath
        self.levelsPath = levelsPath
    }
}

/// Extension-owned resources only. Settings must never invoke the learning-directory factory.
public struct IOSResourcePaths: Sendable {
    public let dictionaryPath: String
    public let domainPaths: [String]
    public var domainPath: String? { domainPaths.isEmpty ? nil : domainPaths.joined(separator: "\n") }
    public let distribution: DictionaryHostResources?
    public let sharedDirectoryURL: URL?
    public let learningDirectoryPath: String?
    public let learningStorageUnavailable: Bool
    public let englishPath: String?
    public let emojiPath: String?
    public let levelsPath: String?
    public let dictionarySource: IOSDictionarySource
    public static let learningDirectoryName = "KeyboardLearning"
    public static let levelsFileName = "levels-en.tsv"

    public init(
        dictionaryPath: String, domainPath: String? = nil, learningDirectoryPath: String? = nil,
        dictionarySource: IOSDictionarySource = .bundled,
        englishPath: String? = nil, emojiPath: String? = nil, levelsPath: String? = nil,
        distribution: DictionaryHostResources? = nil,
        sharedDirectoryURL: URL? = nil
    ) throws(IOSResourceError) {
        let files = FileManager.default
        guard Self.isReadableRegularFile(dictionaryPath, files: files) else { throw .dictionaryUnavailable }
        let domains = distribution?.extensions.map(\.url.path) ?? domainPath.map { [$0] } ?? []
        guard domains.allSatisfy({ Self.isReadableRegularFile($0, files: files) }) else {
            throw .domainDictionaryUnavailable
        }
        self.dictionaryPath = dictionaryPath
        self.domainPaths = domains
        self.distribution = distribution
        self.sharedDirectoryURL = sharedDirectoryURL
        self.dictionarySource = dictionarySource
        self.englishPath = englishPath
        self.emojiPath = emojiPath
        self.levelsPath = levelsPath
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

    public var diagnostics: IOSResourceDiagnostics {
        IOSResourceDiagnostics(
            dictionaryPath: dictionaryPath, domainPath: domainPath,
            learningDirectoryPath: learningDirectoryPath,
            learningStorageAvailable: !learningStorageUnavailable, dictionarySource: dictionarySource,
            englishPath: englishPath, emojiPath: emojiPath, levelsPath: levelsPath
        )
    }

    /// Main-app diagnostics resolve the embedded keyboard extension, preserving one resource owner.
    public static func forSettingsApp(
        appBundle: Bundle = .main, sharedDirectoryURL: URL? = AppGroupStore.sharedContainerURL()
    ) throws(IOSResourceError) -> Self {
        let learning = sharedDirectoryURL?.appendingPathComponent(learningDirectoryName, isDirectory: true)
        return try resolved(bundle: embeddedKeyboardBundle(in: appBundle), sharedDirectoryURL: sharedDirectoryURL, learning: learning)
    }

    public static func forKeyboard(
        extensionBundle: Bundle = .main, sharedDirectoryURL: URL?
    ) throws(IOSResourceError) -> Self {
        let learning = sharedDirectoryURL?.appendingPathComponent(learningDirectoryName, isDirectory: true)
        if let learning {
            do {
                try FileManager.default.createDirectory(at: learning, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                return try resolved(bundle: extensionBundle, sharedDirectoryURL: sharedDirectoryURL, learning: nil)
            }
        }
        return try resolved(bundle: extensionBundle, sharedDirectoryURL: sharedDirectoryURL, learning: learning)
    }

    private static func resolved(bundle: Bundle?, sharedDirectoryURL: URL?, learning: URL?) throws(IOSResourceError) -> Self {
        if let sharedDirectoryURL {
            let installation = DictionaryInstallation(root: sharedDirectoryURL.appendingPathComponent("dict"))
            if let selection = try? installation.hostResources() {
                return try Self(dictionaryPath: selection.base.url.path,
                                learningDirectoryPath: learning?.path, dictionarySource: .downloaded,
                                englishPath: selection.english?.url.path, emojiPath: selection.emoji?.url.path,
                                levelsPath: selection.levels?.url.path,
                                distribution: selection, sharedDirectoryURL: sharedDirectoryURL)
            }
            let flatBase = installation.root.appendingPathComponent("base.lx")
            let flatDomain = installation.root.appendingPathComponent("domain.lx")
            if isReadableRegularFile(flatBase.path, files: .default) {
                return try Self(dictionaryPath: flatBase.path,
                                domainPath: isReadableRegularFile(flatDomain.path, files: .default) ? flatDomain.path : nil,
                                learningDirectoryPath: learning?.path, dictionarySource: .downloaded,
                                sharedDirectoryURL: sharedDirectoryURL)
            }
        }
        guard let bundle else { throw .dictionaryUnavailable }
        let (dictionary, domain) = try bundledDictionaries(in: bundle)
        func bundledTable(_ name: String) -> String? {
            let url = bundle.url(forResource: name, withExtension: "tsv", subdirectory: "Dictionaries")
                ?? bundle.url(forResource: name, withExtension: "tsv")
            return url.flatMap { isReadableRegularFile($0.path, files: .default) ? $0.path : nil }
        }
        return try Self(dictionaryPath: dictionary.path, domainPath: domain?.path, learningDirectoryPath: learning?.path,
                        englishPath: bundledTable("english-words"), emojiPath: bundledTable("emoji-annotations"),
                        levelsPath: bundledTable("levels-en"),
                        sharedDirectoryURL: sharedDirectoryURL)
    }

    public static func embeddedKeyboardBundle(in appBundle: Bundle = .main) -> Bundle? {
        guard let plugins = appBundle.builtInPlugInsURL else { return nil }
        return Bundle(url: plugins.appendingPathComponent("LingxiKeyboard.appex", isDirectory: true))
    }

    private static func bundledDictionaries(in bundle: Bundle) throws(IOSResourceError) -> (URL, URL?) {
        if let base = bundle.url(forResource: "base", withExtension: "lx", subdirectory: "Dictionaries") {
            guard let domain = bundle.url(forResource: "domain", withExtension: "lx", subdirectory: "Dictionaries")
            else { throw .domainDictionaryUnavailable }
            return (base, domain)
        }
        guard let legacy = bundle.url(forResource: "lingxi_dictionary", withExtension: "lx", subdirectory: "Dictionaries")
        else { throw .dictionaryUnavailable }
        return (legacy, nil)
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
