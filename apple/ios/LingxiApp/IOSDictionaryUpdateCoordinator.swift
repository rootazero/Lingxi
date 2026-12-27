import Foundation
import LingxiDictionaryDistribution
import LingxiDictionaryStorage
import LingxiIOSRustBridge
import LingxiIOSShared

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
    private var checking = false
    private var rollbackRequested = false

    init(configurationDirectory: URL?, channelURL: URL? = nil, appBundle: Bundle = .main,
         service provided: DictionaryUpdateService? = nil) {
        guard let configurationDirectory else {
            service = nil
            errorMessage = "共享配置目录不可用，暂时无法初始化词库。"
            return
        }
        let root = configurationDirectory.appendingPathComponent("dict")
        // Keep genuinely pre-receipt downloads usable if migration fails. Resource
        // resolution independently refuses stale or missing bases in partial installs.
        try? IOSDictionaryReleaseValidation.backfillReceipts(in: root)
        Self.migrateLegacyDictionaries(in: root, appBundle: appBundle)
        do {
            service = try provided ?? DictionaryUpdateService(root: root,
                channelURL: channelURL ?? (Bundle.main.object(forInfoDictionaryKey: "LingxiDictionaryChannelURL") as? String).flatMap(URL.init(string:)),
                validateResource: IOSDictionaryReleaseValidation.validate,
                validate: IOSDictionaryReleaseValidation.validate)
        } catch {
            service = nil
            errorMessage = DictionaryUserMessage.text(for: error)
        }
    }

    private static func migrateLegacyDictionaries(in root: URL, appBundle: Bundle) {
        let installation = DictionaryInstallation(root: root)
        let files = FileManager.default
        let bundles = [("keyboard", IOSResourcePaths.embeddedKeyboardBundle(in: appBundle)), ("app", appBundle)]
        let locations = [("base", "base", "Dictionaries"), ("domain", "extension", "Dictionaries"),
                         ("lingxi_dictionary", "base", "Dictionaries"), ("lingxi_dictionary", "base", nil)]
        for (name, kind, subdirectory) in locations {
            for (scope, bundle) in bundles {
                guard let url = bundle?.url(forResource: name, withExtension: "lx", subdirectory: subdirectory) else { continue }
                // A failed base must not cause an already-migrated domain to be enabled again.
                let marker = root.appendingPathComponent("legacy-ios-\(scope)-\(subdirectory ?? "root")-\(name)-migrated")
                guard !files.fileExists(atPath: marker.path) else { continue }
                let pending = marker.appendingPathExtension("pending")
                do {
                    let result = try installation.importLegacyWithDiagnostics(sources: [(url, kind)],
                        willRegister: { record in
                            guard record.kind == "extension" else { return }
                            // Leave evidence of first registration before imports.json makes it visible.
                            try Data(record.receipt.sha256.utf8).write(to: pending, options: .atomic)
                        }, validate: IOSDictionaryReleaseValidation.validateLegacyDictionary)
                    for diagnostic in result.diagnostics {
                        NSLog("Skipping legacy dictionary %@: %@", diagnostic.source, diagnostic.message)
                    }
                    guard result.diagnostics.isEmpty else { continue }
                    if kind == "extension" {
                        let digest = try dictionarySHA256(file: url)
                        guard let domain = result.records.first(where: {
                            $0.kind == "extension" && $0.provenance == .migratedLegacy && $0.receipt.sha256 == digest
                        }) else { continue }
                        if files.fileExists(atPath: pending.path), try Data(contentsOf: pending) == Data(digest.utf8) {
                            try installation.enableLegacyExtensionOnce(domain.id, sourceKey: "\(marker.lastPathComponent):\(digest)")
                        }
                    }
                    try Data().write(to: marker, options: .atomic)
                    if kind == "extension" { try? files.removeItem(at: pending) }
                } catch {
                    NSLog("Could not migrate legacy dictionary %@: %@", url.path, error.localizedDescription)
                }
            }
        }
    }

    func foreground() {
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.refresh()
                    await self?.checkWhenDue()
                }
            }
        }
        check(manual: false)
    }

    func background() { timer?.invalidate(); timer = nil }
    func check(manual: Bool = true) { perform { await $0.check(manual: manual) } }
    func install(dropping confirmed: Set<String>) { perform { await $0.installAvailable(dropping: confirmed) } }
    func rollback() {
        guard service != nil else { return }
        errorMessage = nil
        rollbackRequested = true
        Task { await refresh() }
    }
    func downloadOptional(_ id: String) {
        perform { [weak self] service in
            if await service.downloadOptional(id) { self?.didActivate() }
        }
    }
    func removeOptional(_ id: String, activeIDs: Set<String>) {
        perform { [weak self] service in
            if try await service.removeOptional(id, activeIDs: activeIDs) { self?.didActivate() }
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
            // Shows the queued state and the progress while the action runs.
            var running = true
            let progress = Task {
                while running {
                    await refresh()
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            do { try await action(service) }
            catch { errorMessage = DictionaryUserMessage.text(for: error) }
            running = false
            await progress.value
            await refresh()
        }
    }

    /// A failed download is retried while the App stays open. The service decides when a check is due.
    private func checkWhenDue() async {
        guard let service, !checking else { return }
        checking = true
        defer { checking = false }
        await service.check()
    }

    private func refresh() async {
        guard let service, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let state = await service.snapshot()
        // The service refuses both during an optional download, so they wait for it.
        if !state.optionalResources.contains(where: { $0.phase == .downloading }) {
            do {
                if rollbackRequested {
                    rollbackRequested = false
                    do { try await service.rollback() }
                    catch let refusal as DictionaryOptionalDownloadInProgress {
                        rollbackRequested = true
                        throw refusal
                    }
                    didActivate()
                } else if state.phase == .readyToActivate {
                    try await service.activatePrepared()
                    didActivate()
                }
            } catch is DictionaryOptionalDownloadInProgress {
                // A download started after the snapshot and nothing changed; a later refresh acts again.
            } catch { errorMessage = DictionaryUserMessage.text(for: error) }
        }
        snapshot = await service.snapshot()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
