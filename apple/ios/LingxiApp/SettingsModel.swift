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
        let next = configuration.withScheme(scheme)
        do {
            try store.save(next)
            configuration = next
            diagnostic = "已保存到本机共享设置；键盘下次启用时读取。此处不检测键盘是否启用或完全访问状态。"
        } catch {
            diagnostic = error.localizedDescription
        }
    }
}
