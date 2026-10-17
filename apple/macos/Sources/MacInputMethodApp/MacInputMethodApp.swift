import AppKit
import InputMethodServer
import HostSupport

/// 输入法可执行文件入口。
///
/// Track A 不使用 SwiftUI：只创建 `IMKServer` 并交给 AppKit 运行循环，
/// 窗口/面板由 ``CandidatePanelController`` 在需要时创建。
@main
enum MacInputMethodApp {
    @MainActor
    static func main() {
        // 执行配置迁移（如果需要）
        ConfigurationMigration.migrateIfNeeded()
        
        let server = InputMethodServer()
        withExtendedLifetime(server) {
            NSApplication.shared.run()
        }
    }
}
