import Foundation
import InputController
import InputMethodKit

/// IMKServer 生命周期包装（spec §4）。
///
/// 从 bundle `Info.plist` 读取 `InputMethodServerName` 作为连接名；
/// 未配置时退回 ``defaultServerName``。
public final class InputMethodServer {
    /// 与 `Info.plist` 的 `InputMethodServerName` 保持一致。
    public static let defaultServerName = "com.lingxi.inputmethod.TrackA"

    private let server: IMKServer
    private let connectionName: String

    public init() {
        let name = Bundle.main.object(forInfoDictionaryKey: "InputMethodServerName") as? String
            ?? Self.defaultServerName
        let identifier = Bundle.main.bundleIdentifier ?? Self.defaultServerName
        self.connectionName = name
        self.server = IMKServer(name: name, bundleIdentifier: identifier)
    }

    /// 已注册的连接名。
    public var name: String { connectionName }

    /// 底层 `IMKServer`（Task 4/5 需要时使用）。
    public var imkServer: IMKServer { server }
}
