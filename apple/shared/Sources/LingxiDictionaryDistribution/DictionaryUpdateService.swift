import Foundation
import LingxiDictionaryStorage

public struct DictionaryUpdateSnapshot: Sendable {
    public enum Phase: String, Sendable { case idle, checking, available, downloading, readyToActivate, current, incompatible, failed }
    public var phase: Phase = .idle
    public var activeReleaseID: String?
    public var availableReleaseID: String?
    public var downloadBytes: Int64 = 0
    public var totalBytes: Int64 = 0
    public var message: String?
    public var activeWithdrawn = false
    public var lastHTTPStatus: Int?
    public var completedChecks = 0
    public var policy = DictionaryUpdatePolicy()
}

/// Network and large-file validation stay off the input path. Hosts explicitly
/// activate preflighted releases and let live engines adopt them when idle.
public actor DictionaryUpdateService {
    public static let capabilities = DictionaryCatalog.supportedCapabilities
    private struct Persistent: Codable {
        var policy = DictionaryUpdatePolicy()
        var etag: String?
        var lastModified: String?
        var catalog: Data?
    }
    private struct HTTPFailure: Error {
        let code: Int
        let retryAfter: TimeInterval?
    }
    private enum InstallIntent { case firstInstall, automaticUpdate, userRequested }
    private let installation: DictionaryInstallation
    private let channelURL: URL?
    private let supported: [String: Int]
    private let session: URLSession
    private let jitter: TimeInterval
    private let validateResource: DictionaryResourceValidator
    private let validate: @Sendable (InstalledDictionaryRelease) throws -> Void
    private var persistent: Persistent
    private var view = DictionaryUpdateSnapshot()
    private var available: DictionaryRelease?
    private var prepared: (candidate: InstalledDictionaryRelease, intent: InstallIntent)?
    private var repairStage: URL?

    private func discardPrepared() {
        if let repairStage { try? FileManager.default.removeItem(at: repairStage) }
        repairStage = nil
        prepared = nil
    }
    private var operation: Task<Void, Never>?

    public init(root: URL, channelURL: URL?, capabilities: [String: Int] = DictionaryUpdateService.capabilities,
                session: URLSession? = nil, jitter: TimeInterval = 0,
                validateResource: @escaping DictionaryResourceValidator,
                validate: @escaping @Sendable (InstalledDictionaryRelease) throws -> Void) throws {
        installation = DictionaryInstallation(root: root)
        self.channelURL = channelURL
        supported = capabilities
        self.jitter = jitter
        self.validateResource = validateResource
        self.validate = validate
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 1800
        self.session = session ?? URLSession(configuration: configuration)
        let file = root.appendingPathComponent("update-state.json")
        persistent = FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode(Persistent.self, from: Data(contentsOf: file)) : Persistent()
        view.policy = persistent.policy
        view.activeReleaseID = try installation.activeReleaseID()
    }

    public func snapshot() -> DictionaryUpdateSnapshot { view }

    public func check(manual: Bool = false) async {
        if let operation { await operation.value; return }
        guard persistent.policy.shouldCheck(at: Date(), manual: manual) else { return }
        let task = Task { await performCheck() }
        operation = task
        await task.value
        operation = nil
    }

    public func installAvailable() async {
        if let operation { await operation.value; return }
        let task = Task { await performInstall(intent: .userRequested) }
        operation = task
        await task.value
        operation = nil
    }

    public func activatePrepared() throws {
        guard let (candidate, intent) = prepared else { throw DictionaryDistributionError.invalid("No preflighted dictionary release") }
        if let data = persistent.catalog {
            let catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: data)
            guard !catalog.withdrawnReleaseIDs.contains(candidate.release.releaseID) else {
                throw DictionaryDistributionError.invalid("Dictionary release was withdrawn")
            }
        }
        do {
            try finalize(candidate, intent: intent)
        } catch let error as DictionaryReceiptRepairRequired {
            offerReinstall(error)
            throw error
        }
        if !candidate.hasStagedRepairs { try installation.activate(candidate) }
        discardPrepared()
        view.activeReleaseID = candidate.release.releaseID
        view.phase = .current
        view.message = nil
    }

    public func rollback() throws {
        let target = try installation.rollback(capabilities: supported, validateResource: validateResource, validateRelease: validate)
        discardPrepared()
        available = nil
        view.activeReleaseID = target.release.releaseID
        view.availableReleaseID = nil
        view.phase = .current
    }

    public func setPolicy(_ policy: DictionaryUpdatePolicy) throws {
        if !policy.automaticInstall && persistent.policy.automaticInstall && view.phase == .downloading { operation?.cancel() }
        persistent.policy = policy
        view.policy = policy
        if view.phase == .available, !view.activeWithdrawn,
           let releaseID = view.availableReleaseID, releaseID != view.activeReleaseID, policy.ignoredReleaseID == releaseID {
            available = nil
            view.availableReleaseID = nil
            view.phase = .current
        }
        try save()
    }

    public func cancel() { operation?.cancel() }

    private func performCheck() async {
        view.phase = .checking
        view.message = nil
        persistent.policy.lastAttempt = Date()
        do {
            guard let channelURL else { throw DictionaryDistributionError.invalid("Dictionary channel is not configured") }
            try DictionaryRelease.validateURL(channelURL)
            var request = URLRequest(url: channelURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let etag = persistent.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = persistent.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            let (body, response) = try await session.data(for: request)
            try Task.checkCancellation()
            let http = try requireHTTP(response)
            view.lastHTTPStatus = http.statusCode
            let data: Data
            if http.statusCode == 304 {
                guard let cached = persistent.catalog else { throw DictionaryDistributionError.invalid("Dictionary channel has no cached response") }
                data = cached
            } else {
                try requireSuccess(http)
                data = body
            }
            let catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: data)
            let entry = try catalog.compatibleRelease(capabilities: supported)
            let activeID = try installation.activeReleaseID()
            view.activeWithdrawn = activeID.map { catalog.withdrawnReleaseIDs.contains($0) } ?? false
            view.activeReleaseID = activeID
            // Withdrawal takes precedence over ignored-version and current-version UI.
            view.message = view.activeWithdrawn ? "Installed dictionary release was withdrawn; roll back or install a replacement" : nil
            discardPrepared()
            available = nil
            view.availableReleaseID = nil
            if let entry {
                var needsDownload = true
                if entry.releaseID == activeID {
                    guard let installed = try? installation.active(), installed.release.releaseID == entry.releaseID else {
                        throw DictionaryDistributionError.invalid("Cannot load the installed dictionary manifest; roll back or install a replacement")
                    }
                    try installed.release.validate(capabilities: supported)
                    needsDownload = try installation.hostResources(verifyBaseManifest: true)?.activeReleaseID != entry.releaseID
                }
                if needsDownload {
                    let (manifestBytes, manifestResponse) = try await session.data(from: entry.manifestURL)
                    try requireSuccess(requireHTTP(manifestResponse))
                    guard dictionarySHA256(manifestBytes) == entry.manifestSHA256 else { throw DictionaryDistributionError.invalid("Dictionary manifest mismatch") }
                    let release = try DictionaryRelease.decodeManifest(manifestBytes)
                    try release.validate(capabilities: supported)
                    guard release.releaseID == entry.releaseID, release.capabilities == entry.capabilities else {
                        throw DictionaryDistributionError.invalid("Dictionary manifest identity mismatch")
                    }
                    let blocked = try installation.blockedReleaseIDs()
                    if entry.releaseID == activeID || persistent.policy.shouldOffer(release.releaseID, withdrawn: false, blocked: blocked) {
                        available = release
                        view.availableReleaseID = release.releaseID
                        view.totalBytes = release.resources.reduce(0) { $0 + $1.byteLength }
                        view.phase = .available
                    } else { view.phase = .current }
                } else { view.phase = .current }
            } else {
                view.phase = .incompatible
                view.message = "No compatible dictionary release is available; check for an App update"
            }
            persistent.catalog = data
            persistent.etag = http.value(forHTTPHeaderField: "ETag") ?? persistent.etag
            persistent.lastModified = http.value(forHTTPHeaderField: "Last-Modified") ?? persistent.lastModified
            persistent.policy.succeeded(at: Date(), jitter: jitter)
            view.policy = persistent.policy
            view.completedChecks += 1
            try save()
            if available != nil && (activeID == nil || persistent.policy.automaticInstall) {
                await performInstall(intent: activeID == nil ? .firstInstall : .automaticUpdate)
            }
        } catch is CancellationError {
            view.phase = .idle
            view.message = "Dictionary check cancelled"
        } catch {
            failed(error)
        }
    }

    private func offerReinstall(_ error: DictionaryReceiptRepairRequired) {
        discardPrepared()
        view.phase = .available
        view.message = error.localizedDescription
    }

    private func finalize(_ candidate: InstalledDictionaryRelease, intent: InstallIntent) throws {
        try installation.finalize(candidate, repairMalformedReceipts: intent == .userRequested,
                                  validateResource: validateResource, validateRelease: validate)
    }

    private func performInstall(intent: InstallIntent) async {
        guard let available else { return }
        let stage = installation.root.appendingPathComponent("staging/\(UUID().uuidString)")
        view.phase = .downloading
        view.downloadBytes = 0
        discardPrepared()
        defer { if repairStage != stage { try? FileManager.default.removeItem(at: stage) } }
        do {
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            for resource in available.resources {
                try Task.checkCancellation()
                var request = URLRequest(url: resource.url)
                request.allowsConstrainedNetworkAccess = intent != .automaticUpdate
                request.allowsExpensiveNetworkAccess = intent != .automaticUpdate
                let (temporary, response) = try await session.download(for: request)
                defer { try? FileManager.default.removeItem(at: temporary) }
                try requireSuccess(requireHTTP(response))
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: temporary, to: stage.appendingPathComponent(resource.filename))
                view.downloadBytes += resource.byteLength
            }
            let candidate = try installation.prepare(stage: stage, release: available, capabilities: supported)
            if candidate.release.releaseID == (try installation.activeReleaseID()) {
                try installation.preflight(candidate, validateRelease: validate)
            } else {
                try finalize(candidate, intent: intent)
            }
            try Task.checkCancellation()
            if candidate.hasStagedRepairs { repairStage = stage }
            prepared = (candidate, intent)
            view.phase = .readyToActivate
        } catch let error as DictionaryReceiptRepairRequired {
            offerReinstall(error)
        } catch is CancellationError {
            view.phase = .available
            view.message = "Dictionary download cancelled"
        } catch { failed(error) }
    }

    private func requireHTTP(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse, let url = http.url else { throw DictionaryDistributionError.invalid("Invalid dictionary server response") }
        try DictionaryRelease.validateURL(url)
        return http
    }

    private func requireSuccess(_ response: HTTPURLResponse) throws {
        guard response.statusCode == 200 else {
            let value = response.value(forHTTPHeaderField: "Retry-After")
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let retry = value.flatMap { Double($0) ?? formatter.date(from: $0)?.timeIntervalSinceNow }
            throw HTTPFailure(code: response.statusCode, retryAfter: retry)
        }
    }

    private func failed(_ error: any Error) {
        view.phase = .failed
        view.message = (error as? HTTPFailure).map { "Dictionary server returned HTTP \($0.code)" } ?? error.localizedDescription
        persistent.policy.failed(at: Date(), retryAfter: (error as? HTTPFailure)?.retryAfter)
        view.policy = persistent.policy
        do { try save() } catch { view.message = error.localizedDescription }
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: installation.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(persistent).write(to: installation.root.appendingPathComponent("update-state.json"), options: .atomic)
    }
}
