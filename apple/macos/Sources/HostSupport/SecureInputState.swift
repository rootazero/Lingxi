import Foundation

#if canImport(Carbon)
import Carbon
#endif

/// 系统安全输入状态的平台查询。
///
/// 与 ``SecureInputPolicy`` 分离：策略是纯值，这里只负责把平台开关读出来。
/// 在非 Carbon 平台（例如 Linux 单测）上退化为「非安全输入」。
public enum SecureInputState {
    /// 查询系统「安全输入」开关；密码框等敏感上下文会置位。
    public static func isSecure() -> Bool {
        #if canImport(Carbon)
        return IsSecureEventInputEnabled()
        #else
        return false
        #endif
    }
}
