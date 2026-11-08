import LingxiIOSShared

@MainActor
final class SettingsModel {
    private let store: AppGroupStore
    private(set) var configuration = IOSConfiguration()
    private(set) var diagnostic = ""

    init(store: AppGroupStore = .shared()) {
        self.store = store
        reload()
    }

    func reload() {
        do {
            configuration = try store.load()
            diagnostic = "已读取本机共享设置。键盘在下次启用时读取；此处不检测键盘是否启用或完全访问状态。"
        } catch {
            configuration = IOSConfiguration()
            diagnostic = error.localizedDescription
        }
    }

    func selectScheme(_ scheme: IOSInputScheme) {
        guard let current = loadLatestConfiguration() else { return }
        save(current.withScheme(scheme))
    }

    func updateCloudAPIKey(_ apiKey: String?) {
        guard let apiKey else {
            guard let current = loadLatestConfiguration() else { return }
            save(current.withCloudApiKey(nil))
            return
        }
        guard !apiKey.isEmpty else { return }
        guard let current = loadLatestConfiguration() else { return }
        save(current.withCloudApiKey(apiKey))
    }

    func updateShowPinyinInCandidates(_ value: Bool) {
        guard let current = loadLatestConfiguration() else { return }
        save(current.withShowPinyinInCandidates(value))
    }

    private func loadLatestConfiguration() -> IOSConfiguration? {
        do {
            let latest = try store.load()
            configuration = latest
            return latest
        } catch {
            diagnostic = error.localizedDescription
            return nil
        }
    }

    private func save(_ next: IOSConfiguration) {
        do {
            try store.save(next)
            configuration = next
            diagnostic = "已保存到本机共享设置；键盘下次启用时读取。此处不检测键盘是否启用或完全访问状态。"
        } catch {
            diagnostic = error.localizedDescription
        }
    }
}
