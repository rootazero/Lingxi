import Foundation
import InputController
import InputMethodKit

/// IMKServer 生命周期包装（spec §4）。
///
/// 连接名解析顺序（前者优先）：
///  1. `Info.plist` 的 `InputMethodConnectionName`（IMK 标准键，macOS 10.7+ 约定值
///     为 `<bundle id>_Connection`）；
///  2. `Info.plist` 的 `InputMethodServerName`（本项目早期自定义键，向后兼容）；
///  3. ``defaultServerName``。
///
/// 注意：`InputMethodConnectionName` 必须与 bundle `Info.plist` 中的同名键完全一致，
/// 否则 TIS 无法通过 NSConnection 建立连接（Sandbox 下尤其严格）。
public final class InputMethodServer {
    /// 未在 `Info.plist` 配置任何连接名时的回退值（与打包脚本写入的键一致）。
    public static let defaultServerName = "com.lingxi.inputmethod.TrackA_Connection"

    private let server: IMKServer
    private let connectionName: String

    public init() {
        let info = Bundle.main
        let name = (info.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String)
            ?? (info.object(forInfoDictionaryKey: "InputMethodServerName") as? String)
            ?? Self.defaultServerName
        let identifier = info.bundleIdentifier ?? "com.lingxi.inputmethod.TrackA"
        self.connectionName = name
        self.server = IMKServer(name: name, bundleIdentifier: identifier)
    }

    /// 已注册的连接名。
    public var name: String { connectionName }

    @MainActor
    public func startDictionaryUpdates() {
        InputController.startDictionaryUpdates()
    }

    /// Cancels an active voice take when the app loses focus or shuts down.
    public func cancelVoice() {
        InputController.active?.cancelVoice()
    }

    /// 底层 `IMKServer`（Task 4/5 需要时使用）。
    public var imkServer: IMKServer { server }
}
