import Foundation
import LingxiDictionaryDistribution
import LingxiIOSRustBridge

/// Owned by the foreground host App. The keyboard extension never constructs it.
@MainActor
final class IOSDictionaryUpdateCoordinator {
    static let changed = Notification.Name("LingxiIOSDictionaryUpdatesChanged")
    private(set) var snapshot: DictionaryUpdateSnapshot?
    private(set) var errorMessage: String?
    var didActivate: () -> Void = {}
    private let service: DictionaryUpdateService?
    private var timer: Timer?
    private var refreshing = false

    init(configurationDirectory: URL?, channelURL: URL? = nil) {
        guard let configurationDirectory else {
            service = nil
            errorMessage = "共享配置目录不可用，暂时无法初始化词库。"
            return
        }
        let root = configurationDirectory.appendingPathComponent("dict")
        // Keep genuinely pre-receipt downloads usable if migration fails. Resource
        // resolution independently refuses stale or missing bases in partial installs.
        try? IOSDictionaryReleaseValidation.backfillReceipts(in: root)
        do {
            service = try DictionaryUpdateService(root: root,
                channelURL: channelURL ?? (Bundle.main.object(forInfoDictionaryKey: "LingxiDictionaryChannelURL") as? String).flatMap(URL.init(string:)),
                validate: IOSDictionaryReleaseValidation.validate)
        } catch {
            service = nil
            errorMessage = error.localizedDescription
        }
    }

    func foreground() {
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.refresh() }
            }
        }
        check(manual: false)
    }

    func background() { timer?.invalidate(); timer = nil }
    func check(manual: Bool = true) { perform { await $0.check(manual: manual) } }
    func install() { perform { await $0.installAvailable() } }
    func rollback() {
        perform { [weak self] service in
            try await service.rollback()
            self?.didActivate()
        }
    }
    func setAutomatic(checks: Bool, install: Bool) {
        perform { service in
            var policy = await service.snapshot().policy
            policy.automaticChecks = checks
            policy.automaticInstall = install
            try await service.setPolicy(policy)
        }
    }
    func ignoreAvailable() {
        perform { service in
            let snapshot = await service.snapshot()
            var policy = snapshot.policy
            policy.ignoredReleaseID = snapshot.availableReleaseID
            try await service.setPolicy(policy)
        }
    }

    private func perform(_ action: @escaping @MainActor (DictionaryUpdateService) async throws -> Void) {
        guard let service else { return }
        errorMessage = nil
        Task {
            do { try await action(service) }
            catch { errorMessage = error.localizedDescription }
            await refresh()
        }
    }

    private func refresh() async {
        guard let service, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if await service.snapshot().phase == .readyToActivate {
            do {
                try await service.activatePrepared()
                didActivate()
            } catch { errorMessage = error.localizedDescription }
        }
        snapshot = await service.snapshot()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
