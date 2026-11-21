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
        server.startDictionaryUpdates()
        // NotificationCenter 的 @Sendable 闭包在主队列调用；server 与 App 同生命周期。
        nonisolated(unsafe) let voiceServer = server
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApplication.shared,
            queue: .main
        ) { _ in
            voiceServer.cancelVoice()
        }
        withExtendedLifetime(observer) {
            withExtendedLifetime(server) {
                NSApplication.shared.run()
            }
        }
        NotificationCenter.default.removeObserver(observer)
    }
}
