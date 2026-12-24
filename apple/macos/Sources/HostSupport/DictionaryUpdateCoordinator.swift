import Foundation
import LingxiDictionaryDistribution
import LingxiDictionaryStorage

/// One updater per desktop process. Its timer never runs in the input event path.
@MainActor
public final class DictionaryUpdateCoordinator {
    public static let shared = DictionaryUpdateCoordinator()
    public static let changed = Notification.Name("LingxiDictionaryDistributionChanged")
    public static let activated = Notification.Name("LingxiDictionaryDistributionActivated")
    public private(set) var snapshot: DictionaryUpdateSnapshot?
    public private(set) var errorMessage: String?
    public private(set) var generation: UInt64 = 0
    public var canActivate: () -> Bool = { true }
    public var didActivate: () throws -> Void = {}
    private var checking = false
    private var service: DictionaryUpdateService?
    private var timer: Timer?
    private(set) var polling = false
    /// Runs between reading the service state and acting on it, where a download can still start.
    /// Only tests replace it.
    var willChangeState: () async -> Void = {}
    private var rollbackRequested = false
    private var adoptionPending = false

    public init() {}

    public func start(configurationDirectory: URL, channelURL: URL?,
                      validateResource: @escaping DictionaryResourceValidator,
                      validate: @escaping @Sendable (InstalledDictionaryRelease) throws -> Void) {
        guard service == nil else { return }
        do {
            service = try DictionaryUpdateService(
                root: configurationDirectory.appendingPathComponent("dict"), channelURL: channelURL,
                capabilities: MacDictionaryCapabilities.supported, jitter: Double.random(in: 0...7200), validateResource: validateResource, validate: validate)
        } catch {
            errorMessage = DictionaryUserMessage.text(for: error)
            notify()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.poll() }
        }
        Task { await poll() }
    }

    public func check() {
        guard let service else { return }
        errorMessage = nil
        Task {
            async let checking: Void = service.check(manual: true)
            await refresh()
            await checking
            await poll()
        }
    }

    public func install(dropping confirmed: Set<String>) {
        guard let service else { return }
        errorMessage = nil
        Task {
            async let installing: Void = service.installAvailable(dropping: confirmed)
            await refresh()
            await installing
            await poll()
        }
    }

    public func downloadOptional(_ id: String) {
        guard let service else { return }
        errorMessage = nil
        Task {
            async let downloading = service.downloadOptional(id)
            await refresh()
            if await downloading {
                do { try activated() }
                catch { errorMessage = DictionaryUserMessage.text(for: error) }
            }
            await poll()
        }
    }

    public func removeOptional(_ id: String, activeIDs: Set<String>) {
        guard let service else { return }
        errorMessage = nil
        Task {
            do { if try await service.removeOptional(id, activeIDs: activeIDs) { try activated() } }
            catch { errorMessage = DictionaryUserMessage.text(for: error) }
            await refresh()
        }
    }

    public func setAutomatic(checks: Bool, install: Bool) {
        guard let service else { return }
        Task {
            var policy = await service.snapshot().policy
            policy.automaticChecks = checks
            policy.automaticInstall = install
            do { try await service.setPolicy(policy) }
            catch { errorMessage = DictionaryUserMessage.text(for: error) }
            await refresh()
        }
    }

    public func ignoreAvailable() {
        guard let service else { return }
        Task {
            var policy = await service.snapshot().policy
            policy.ignoredReleaseID = await service.snapshot().availableReleaseID
            do { try await service.setPolicy(policy) }
            catch { errorMessage = DictionaryUserMessage.text(for: error) }
            await refresh()
        }
    }

    public func rollback() {
        rollbackRequested = true
        Task { await poll() }
    }

    func poll() async {
        guard let service, !polling else { return }
        polling = true
        defer { polling = false }
        if canActivate() {
            do {
                if adoptionPending {
                    try didActivate()
                    adoptionPending = false
                }
                let state = await service.snapshot()
                // The service refuses both during an optional download, so they wait for it.
                if !state.optionalResources.contains(where: { $0.phase == .downloading }) {
                    await willChangeState()
                    if rollbackRequested {
                        rollbackRequested = false
                        do { try await service.rollback() }
                        catch let refusal as DictionaryOptionalDownloadInProgress {
                            rollbackRequested = true
                            throw refusal
                        }
                        try activated()
                    } else if state.phase == .readyToActivate {
                        try await service.activatePrepared()
                        try activated()
                    }
                }
            } catch is DictionaryOptionalDownloadInProgress {
                // A download started after the snapshot and nothing changed; a later poll acts again.
            } catch { errorMessage = DictionaryUserMessage.text(for: error) }
        }
        await refresh()
        // The actor enforces due times, user policy and persisted retry delays.
        guard !checking else { return }
        checking = true
        Task {
            await service.check()
            checking = false
            await refresh()
        }
    }

    private func activated() throws {
        generation &+= 1
        adoptionPending = true
        errorMessage = nil
        if canActivate() {
            try didActivate()
            adoptionPending = false
        }
        NotificationCenter.default.post(name: Self.activated, object: self)
    }

    private func refresh() async {
        snapshot = await service?.snapshot()
        notify()
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
