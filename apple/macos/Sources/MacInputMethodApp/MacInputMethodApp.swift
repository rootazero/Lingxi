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
        let server = InputMethodServer()
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApplication.shared,
            queue: .main
        ) { [weak server] _ in
            server?.cancelVoice()
        }
        withExtendedLifetime(observer) {
            withExtendedLifetime(server) {
                NSApplication.shared.run()
            }
        }
        NotificationCenter.default.removeObserver(observer)
    }
}
