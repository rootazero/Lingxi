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

    init(configurationDirectory: URL?, channelURL: URL? = nil, appBundle: Bundle = .main) {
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
            service = try DictionaryUpdateService(root: root,
                channelURL: channelURL ?? (Bundle.main.object(forInfoDictionaryKey: "LingxiDictionaryChannelURL") as? String).flatMap(URL.init(string:)),
                validateResource: IOSDictionaryReleaseValidation.validate,
                validate: IOSDictionaryReleaseValidation.validate)
        } catch {
            service = nil
            errorMessage = error.localizedDescription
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
