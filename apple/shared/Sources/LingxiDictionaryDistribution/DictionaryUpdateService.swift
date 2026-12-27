import Foundation
import LingxiDictionaryStorage

public struct DictionaryOptionalResourceState: Equatable, Sendable, Identifiable {
    public enum Phase: Equatable, Sendable { case notDownloaded, queued, downloading, installed, failed(String) }
    public let id: String, kind: String, byteLength: Int64, phase: Phase
}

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
    /// Every optional resource of the installed release, in manifest order.
    public var optionalResources: [DictionaryOptionalResourceState] = []
    /// Wanted resources of the installed release that the offered release no longer publishes.
    public var droppedResourceIDs: [String] = []
}

/// State changes are refused while an optional dictionary downloads; a host can try again afterwards.
public struct DictionaryOptionalDownloadInProgress: LocalizedError {
    public var errorDescription: String? { "An optional dictionary is downloading; try again when it finishes" }
}

/// Network and large-file validation stay off the input path. Hosts explicitly
/// activate preflighted releases and let live engines adopt them when idle.
/// The file being downloaded. Its session reports from other threads.
private final class FileTransfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let size: Int64
    private let lock = NSLock()
    private var task: URLSessionTask?

    init(size: Int64) { self.size = size }

    var receivedBytes: Int64 { min(size, lock.withLock { task }?.countOfBytesReceived ?? 0) }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { self.task = task }
    }
}

public actor DictionaryUpdateService {
    public static let capabilities = DictionaryCatalog.supportedCapabilities
    private struct Persistent: Codable {
        var policy = DictionaryUpdatePolicy()
        var etag: String?
        var lastModified: String?
        var catalog: Data?
    }
    private enum InstallIntent { case firstInstall, automaticUpdate, userRequested }
    private enum Operation: Equatable { case check, install, downloadOptional(String) }
    private let installation: DictionaryInstallation
    private let channelURL: URL?
    private let supported: [String: Int]
    private let session: URLSession
    private var transfer: FileTransfer?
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
    private var operation: (kind: Operation, task: Task<Bool, Never>)?
    private var optionalFailures: [String: String] = [:]
    /// Callers waiting for the running operation, so a test can prove that two calls overlap.
    package var waitingCallers: Int { waiting.count }
    private var waiting: [Operation] = []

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
        view.activeReleaseID = try installation.activeReleaseID()
        // A check is recorded before its download. If the process ended in between, there is still no
        // dictionary, so only the wait after a failure holds back the next check.
        if view.activeReleaseID == nil, persistent.policy.failureCount == 0 { persistent.policy.nextCheck = nil }
        view.policy = persistent.policy
        Self.removeInterruptedDownloads(in: root)
        view.optionalResources = Self.optionalStates(installation, failures: [:])
    }

    /// Downloads use a folder named by a UUID; other work in `staging` has a prefix and cleans up itself.
    private static func removeInterruptedDownloads(in root: URL) {
        let staging = root.appendingPathComponent("staging")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? [] where UUID(uuidString: name) != nil {
            try? FileManager.default.removeItem(at: staging.appendingPathComponent(name))
        }
    }

    /// Memory only: hosts poll this, so it never reads or hashes dictionary files.
    public func snapshot() -> DictionaryUpdateSnapshot {
        var value = view
        // `downloadBytes` holds the finished files.
        if value.phase == .downloading, let transfer { value.downloadBytes += transfer.receivedBytes }
        value.optionalResources = value.optionalResources.map { item in
            let download = Operation.downloadOptional(item.id)
            let phase: DictionaryOptionalResourceState.Phase
            if operation?.kind == download { phase = .downloading }
            else if waiting.contains(download) { phase = .queued }
            else { return item }
            return .init(id: item.id, kind: item.kind, byteLength: item.byteLength, phase: phase)
        }
        return value
    }

    public func check(manual: Bool = false) async {
        guard persistent.policy.shouldCheck(at: Date(), manual: manual) else { return }
        await serialized(.check)
    }

    /// `confirmed` are the dropped resources the user was shown. Design 6.3: nothing else may be dropped,
    /// even if this call waits or the list grew while the question was open.
    public func installAvailable(dropping confirmed: Set<String>) async {
        await serialized(.install, listedDrops: confirmed)
    }

    /// Adds one optional resource to the installed release. An update check is not needed first, and a
    /// failure is reported on that resource only. True when this call changed what is installed.
    @discardableResult
    public func downloadOptional(_ id: String) async -> Bool {
        await serialized(.downloadOptional(id))
    }

    /// `activeIDs` are the resources in use; they and their dependencies stay. True when something was removed.
    @discardableResult
    public func removeOptional(_ id: String, activeIDs: Set<String>) throws -> Bool {
        try refuseDuringOptionalDownload()
        guard let active = try installation.active(), active.release.optionalResources.contains(where: { $0.id == id }) else {
            throw DictionaryServiceError.notOptional(id)
        }
        guard !active.release.closure(of: activeIDs).contains(id) else {
            throw DictionaryServiceError.inUse(id)
        }
        let wanted = try installation.wantedResourceIDs()
        let remaining = wanted.subtracting([id])
        func unused(in release: DictionaryRelease) -> Set<String> {
            release.closure(of: [id]).subtracting(release.expectedResourceIDs(wanted: remaining))
        }
        let removable = unused(in: active.release)
        let changed = wanted.contains(id) || active.release.resources.contains {
            removable.contains($0.id) && FileManager.default.fileExists(atPath: active.url(resource: $0).path)
        }
        optionalFailures[id] = nil
        defer { resourcesChanged() }
        guard changed else { return false }
        try installation.removeOptionalResource(id)
        if var (candidate, intent) = prepared {
            let dropped = unused(in: candidate.release)
            candidate.expect(Set(candidate.expectedResources.map(\.id)).subtracting(dropped))
            prepared = (candidate, intent)
            // The removal is done; a copy that cannot be deleted is reported, not rolled back.
            do { try installation.removeUnused(dropped, from: candidate) }
            catch { view.message = describe(error) }
        }
        return true
    }

    public func activatePrepared() throws {
        try refuseDuringOptionalDownload()
        guard let (candidate, intent) = prepared else { throw DictionaryDistributionError.invalid("No preflighted dictionary release") }
        if let data = persistent.catalog {
            let catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: data)
            guard !catalog.withdrawnReleaseIDs.contains(candidate.release.releaseID) else {
                throw DictionaryServiceError.withdrawn
            }
        }
        let wanted = wantedIDs()
        guard candidate.release.expectedResourceIDs(wanted: wanted.ids)
            .isSubset(of: Set(candidate.expectedResources.map(\.id))) else {
            let error = DictionaryServiceError.preparedOutdated
            discardPrepared()
            view.phase = .available
            view.message = describe(error)
            resourcesChanged()
            throw error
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
        view.message = wanted.problem.map(describe)
        optionalFailures = [:]
        resourcesChanged()
    }

    public func rollback() throws {
        try refuseDuringOptionalDownload()
        let target = try installation.rollback(capabilities: supported, validateResource: validateResource, validateRelease: validate)
        discardPrepared()
        available = nil
        view.activeReleaseID = target.release.releaseID
        view.availableReleaseID = nil
        view.phase = .current
        optionalFailures = [:]
        resourcesChanged()
    }

    public func setPolicy(_ policy: DictionaryUpdatePolicy) throws {
        if !policy.automaticInstall && persistent.policy.automaticInstall && view.phase == .downloading { operation?.task.cancel() }
        persistent.policy = policy
        view.policy = policy
        if view.phase == .available, !view.activeWithdrawn,
           let releaseID = view.availableReleaseID, releaseID != view.activeReleaseID, policy.ignoredReleaseID == releaseID {
            available = nil
            view.availableReleaseID = nil
            view.phase = .current
            resourcesChanged()
        }
        try save()
    }

    public func cancel() { operation?.task.cancel() }

    /// One operation at a time. A call of the same kind shares the running one; any other call waits for it.
    @discardableResult
    private func serialized(_ kind: Operation, listedDrops: Set<String> = []) async -> Bool {
        while let running = operation {
            waiting.append(kind)
            _ = await running.task.value
            if let index = waiting.firstIndex(of: kind) { waiting.remove(at: index) }
            if operation?.task == running.task { operation = nil }
            if running.kind == kind { return false }
        }
        let task = Task { await perform(kind, listedDrops: listedDrops) }
        operation = (kind, task)
        let changed = await task.value
        if operation?.task == task { operation = nil }
        return changed
    }

    private func perform(_ kind: Operation, listedDrops: Set<String>) async -> Bool {
        switch kind {
        case .check: await performCheck()
        case .install: await installListed(listedDrops)
        case .downloadOptional(let id): return await performOptionalDownload(id)
        }
        return true
    }

    /// Hosts list the names next to it.
    private static let moreDropped = "这次更新会去掉的词库有变化，请核对后再次安装。"

    /// A user's install, unless what it would drop has grown since they asked for it.
    private func installListed(_ listed: Set<String>) async {
        guard listed.isSuperset(of: droppedIDs()) else {
            discardPrepared()
            view.phase = .available
            view.message = Self.moreDropped
            resourcesChanged()
            return
        }
        await performInstall(intent: .userRequested)
    }

    private func refuseDuringOptionalDownload() throws {
        if case .downloadOptional = operation?.kind {
            throw DictionaryOptionalDownloadInProgress()
        }
    }

    /// The wanted list, or what the installed release holds when there is no list. A list this version
    /// cannot read also carries what is installed, and says why.
    private func wantedIDs() -> (ids: Set<String>, problem: (any Error)?) {
        func installed() -> Set<String> {
            (try? installation.active()).map(installation.installedOptionalResourceIDs(in:)) ?? []
        }
        do { return (try installation.recordedWantedResourceIDs() ?? installed(), nil) }
        catch { return (installed(), error) }
    }

    private func droppedIDs() -> [String] {
        guard let available, let active = try? installation.active() else { return [] }
        let offered = Set(available.resources.map(\.id))
        let installed = Set(active.release.resources.map(\.id))
        return wantedIDs().ids.intersection(installed).subtracting(offered).sorted()
    }

    private func bytesToDownload(_ release: DictionaryRelease) -> Int64 {
        installation.resourcesToDownload(for: release, ids: release.expectedResourceIDs(wanted: wantedIDs().ids))
            .reduce(0) { $0 + $1.byteLength }
    }

    /// Rebuilds what the snapshot takes from disk, after the wanted list or a release changed.
    private func resourcesChanged() {
        view.optionalResources = Self.optionalStates(installation, failures: optionalFailures)
        view.droppedResourceIDs = droppedIDs()
        if view.phase == .available, let available { view.totalBytes = bytesToDownload(available) }
    }

    private static func optionalStates(_ installation: DictionaryInstallation,
                                       failures: [String: String]) -> [DictionaryOptionalResourceState] {
        guard let active = try? installation.active() else { return [] }
        return installation.optionalResourceConditions(in: active).map { item in
            let phase: DictionaryOptionalResourceState.Phase
            if let failure = failures[item.resource.id] { phase = .failed(failure) }
            else {
                switch item.condition {
                case .notDownloaded: phase = .notDownloaded
                case .installed: phase = .installed
                case .damaged: phase = .failed(DictionaryUserMessage.damaged)
                }
            }
            return .init(id: item.resource.id, kind: item.resource.kind, byteLength: item.byteLength, phase: phase)
        }
    }

    private func performOptionalDownload(_ id: String) async -> Bool {
        optionalFailures[id] = nil
        let stage = installation.root.appendingPathComponent("staging/\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: stage)
            resourcesChanged()
        }
        do {
            guard let active = try installation.active() else {
                throw DictionaryServiceError.notInstalled
            }
            let release = active.release
            guard release.optionalResources.contains(where: { $0.id == id }) else {
                throw DictionaryServiceError.notOptional(id)
            }
            // Throws before any request when this version cannot read the list.
            let recorded = try installation.recordedWantedResourceIDs()
            let wanted = try installation.wantedResourceIDs()
            let closure = release.closure(of: [id])
            if wanted.contains(id), installation.isComplete(active, expecting: closure) {
                if recorded?.contains(id) == true { return false }
                // Without a usable list, installed files count as wanted only until something is recorded.
                try installation.recordWantedResourceIDs([id])
            } else {
                guard installation.resourcesToDownload(for: release, ids: release.requiredResourceIDs).isEmpty else {
                    throw DictionaryServiceError.requiredFileDamaged
                }
                // Another damaged table must not block this one; it keeps its own state.
                let intact = wanted.subtracting([id]).filter {
                    installation.isComplete(active, expecting: release.closure(of: [$0]).subtracting(release.requiredResourceIDs))
                }
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
                for resource in installation.resourcesToDownload(for: release, ids: closure) {
                    try await fetch(resource, into: stage, automatic: false)
                }
                try Task.checkCancellation()
                let candidate = try installation.prepare(stage: stage, release: release,
                    resourceIDs: release.expectedResourceIDs(wanted: intact.union([id])), capabilities: supported)
                try finalize(candidate, intent: .userRequested)
                // Files, then receipts, then the list.
                try installation.recordWantedResourceIDs([id])
            }
        } catch {
            if !Task.isCancelled {
                if view.optionalResources.contains(where: { $0.id == id }) { optionalFailures[id] = describe(error) }
                else { view.message = describe(error) }
            }
            return false
        }
        await extendPrepared(with: id)
        return true
    }

    /// A prepared update must also hold what was downloaded after it was prepared.
    private func extendPrepared(with id: String) async {
        guard var (candidate, intent) = prepared else { return }
        let release = candidate.release
        // Whoever asked for this update never saw the new table listed as dropped.
        let dropsDownload = !release.resources.contains { $0.id == id }
        if dropsDownload || (intent == .automaticUpdate && !droppedIDs().isEmpty) {
            discardPrepared()
            view.phase = .available
            if dropsDownload { view.message = Self.moreDropped }
            return
        }
        let stage = installation.root.appendingPathComponent("staging/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: stage) }
        do {
            if release.releaseID == (try installation.activeReleaseID()) {
                // A prepared repair shares the installed files, which now include the download.
                candidate.expect(Set(candidate.expectedResources.map(\.id)).union(release.closure(of: [id])))
                prepared = (candidate, intent)
                return
            }
            let ids = release.expectedResourceIDs(wanted: wantedIDs().ids)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            for resource in installation.resourcesToDownload(for: release, ids: ids) {
                try await fetch(resource, into: stage, automatic: false)
            }
            let updated = try installation.prepare(stage: stage, release: release, resourceIDs: ids, capabilities: supported)
            try finalize(updated, intent: intent)
            prepared = (updated, intent)
        } catch {
            discardPrepared()
            view.phase = .available
            view.message = describe(error)
        }
    }

    private func fetch(_ resource: DictionaryResource, into stage: URL, automatic: Bool) async throws {
        try Task.checkCancellation()
        var request = URLRequest(url: resource.url)
        request.allowsConstrainedNetworkAccess = !automatic
        request.allowsExpensiveNetworkAccess = !automatic
        let transfer = FileTransfer(size: resource.byteLength)
        self.transfer = transfer
        defer { self.transfer = nil }
        let temporary = try await retrying {
            let (file, response) = try await session.download(for: request, delegate: transfer)
            do { try requireSuccess(requireHTTP(response)) } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
            return file
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: stage.appendingPathComponent(resource.filename))
    }

    private func performCheck() async {
        defer { resourcesChanged() }
        view.phase = .checking
        view.message = nil
        persistent.policy.lastAttempt = Date()
        do {
            guard let channelURL else { throw DictionaryServiceError.notConfigured }
            try DictionaryRelease.validateURL(channelURL)
            var request = URLRequest(url: channelURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let etag = persistent.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
            if let modified = persistent.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
            let (body, http) = try await retrying {
                let (body, response) = try await session.data(for: request)
                let http = try requireHTTP(response)
                view.lastHTTPStatus = http.statusCode
                if http.statusCode != 304 { try requireSuccess(http) }
                return (body, http)
            }
            try Task.checkCancellation()
            let data: Data
            if http.statusCode == 304 {
                guard let cached = persistent.catalog else { throw DictionaryDistributionError.invalid("Dictionary channel has no cached response") }
                data = cached
            } else {
                data = body
            }
            let (catalog, entry) = try readResponse {
                let catalog = try JSONDecoder().decode(DictionaryCatalog.self, from: data)
                return (catalog, try catalog.compatibleRelease(capabilities: supported))
            }
            let activeID = try installation.activeReleaseID()
            view.activeWithdrawn = activeID.map { catalog.withdrawnReleaseIDs.contains($0) } ?? false
            view.activeReleaseID = activeID
            // Withdrawal takes precedence over ignored-version and current-version UI.
            view.message = view.activeWithdrawn ? "已安装的词库版本已被撤回，请回退或安装其他版本。"
                : wantedIDs().problem.map(describe)
            discardPrepared()
            available = nil
            view.availableReleaseID = nil
            if let entry {
                var needsDownload = true
                if entry.releaseID == activeID {
                    guard let installed = try? installation.active(), installed.release.releaseID == entry.releaseID else {
                        throw DictionaryServiceError.installedUnreadable
                    }
                    try installed.release.validate(capabilities: supported)
                    needsDownload = !installation.isComplete(installed,
                        expecting: installed.release.expectedResourceIDs(wanted: wantedIDs().ids))
                }
                if needsDownload {
                    let manifestBytes = try await retrying {
                        let (bytes, response) = try await session.data(from: entry.manifestURL)
                        try requireSuccess(requireHTTP(response))
                        return bytes
                    }
                    let release = try readResponse {
                        guard dictionarySHA256(manifestBytes) == entry.manifestSHA256 else { throw DictionaryDistributionError.invalid("Dictionary manifest mismatch") }
                        let release = try DictionaryRelease.decodeManifest(manifestBytes)
                        try release.validate(capabilities: supported)
                        guard release.releaseID == entry.releaseID, release.capabilities == entry.capabilities else {
                            throw DictionaryDistributionError.invalid("Dictionary manifest identity mismatch")
                        }
                        return release
                    }
                    let blocked = try installation.blockedReleaseIDs()
                    if entry.releaseID == activeID || persistent.policy.shouldOffer(release.releaseID, withdrawn: false, blocked: blocked) {
                        available = release
                        view.availableReleaseID = release.releaseID
                        view.totalBytes = bytesToDownload(release)
                        view.phase = .available
                    } else { view.phase = .current }
                } else { view.phase = .current }
            } else {
                view.phase = .incompatible
                // Only a release that is still offered can need a newer App.
                let offered = catalog.releases.contains { !catalog.withdrawnReleaseIDs.contains($0.releaseID) }
                view.message = switch (view.activeWithdrawn, offered) {
                case (true, true): "已安装的词库版本已被撤回，请先更新 App 再获取新版本。"
                case (true, false): "已安装的词库版本已被撤回，暂时没有可替换的版本。"
                case (false, true): "没有适用于当前 App 的词库版本，请先更新 App。"
                case (false, false): "暂时没有可用的词库版本，请稍后重试。"
                }
            }
            persistent.catalog = data
            persistent.etag = http.value(forHTTPHeaderField: "ETag") ?? persistent.etag
            persistent.lastModified = http.value(forHTTPHeaderField: "Last-Modified") ?? persistent.lastModified
            persistent.policy.succeeded(at: Date(), jitter: jitter)
            view.policy = persistent.policy
            view.completedChecks += 1
            try save()
            view.droppedResourceIDs = droppedIDs()
            // Losing a wanted table needs the user's confirmation.
            if available != nil && (activeID == nil || (persistent.policy.automaticInstall && view.droppedResourceIDs.isEmpty)) {
                await performInstall(intent: activeID == nil ? .firstInstall : .automaticUpdate)
            }
        } catch is CancellationError {
            view.phase = .idle
            view.message = "已取消检查。"
        } catch {
            failed(error)
        }
    }

    private func offerReinstall(_ error: DictionaryReceiptRepairRequired) {
        discardPrepared()
        view.phase = .available
        view.message = describe(error)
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
        defer {
            if repairStage != stage { try? FileManager.default.removeItem(at: stage) }
            resourcesChanged()
        }
        do {
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            let missing = installation.resourcesToDownload(for: available,
                ids: available.expectedResourceIDs(wanted: wantedIDs().ids))
            view.totalBytes = missing.reduce(0) { $0 + $1.byteLength }
            for resource in missing {
                try await fetch(resource, into: stage, automatic: intent == .automaticUpdate)
                view.downloadBytes += resource.byteLength
            }
            // Read again: a table removed during the download is no longer expected.
            let candidate = try installation.prepare(stage: stage, release: available,
                resourceIDs: available.expectedResourceIDs(wanted: wantedIDs().ids), capabilities: supported)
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
            view.message = "已取消下载。"
        } catch { failed(error) }
    }

    /// Asks again after 1, 2 and 4 seconds while the server is briefly unavailable. No try starts later than
    /// 10 seconds after the first, so a slow timeout is not repeated.
    private func retrying<Value>(_ request: () async throws -> Value) async throws -> Value {
        let start = ContinuousClock.now
        for delay in [1.0, 2, 4] {
            do { return try await request() } catch {
                let wait: Double
                switch error {
                case DictionaryServiceError.http(502...504, let retryAfter): wait = max(delay, retryAfter ?? 0)
                case let error as URLError where [.cannotConnectToHost, .secureConnectionFailed, .timedOut].contains(error.code):
                    wait = delay
                default: throw error
                }
                guard wait <= 10, start.duration(to: .now) + .seconds(wait) <= .seconds(10) else { throw error }
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await request()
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
            throw DictionaryServiceError.http(response.statusCode, retryAfter: retry)
        }
    }

    private func failed(_ error: any Error) {
        view.phase = .failed
        view.message = describe(error)
        var retryAfter: TimeInterval?
        if case .http(_, let delay) = error as? DictionaryServiceError { retryAfter = delay }
        persistent.policy.failed(at: Date(), retryAfter: retryAfter)
        view.policy = persistent.policy
        do { try save() } catch { view.message = describe(error) }
    }

    private func describe(_ error: any Error) -> String { DictionaryUserMessage.text(for: error) }

    /// What the server sent is unusable, whichever check rejects it; the log keeps the exact reason.
    private func readResponse<T>(_ read: () throws -> T) throws -> T {
        do { return try read() }
        catch {
            NSLog("Unusable dictionary server response: %@", error.localizedDescription)
            throw DictionaryServiceError.unreadableResponse
        }
    }

    private func save() throws {
        try FileManager.default.createDirectory(at: installation.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(persistent).write(to: installation.root.appendingPathComponent("update-state.json"), options: .atomic)
    }
}
