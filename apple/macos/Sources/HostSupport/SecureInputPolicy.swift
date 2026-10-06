import Foundation

/// 安全输入（密码等敏感上下文）下的宿主策略（spec §7.3）。
///
/// 这是纯决策值类型：所有平台查询都发生在调用方，便于单元测试。
/// 三条不变量：
/// 1. Track A 本地输入**始终可用**（安全输入不改变这条）；
/// 2. 安全输入时**关闭学习**，且切换出该上下文前不恢复；
/// 3. 安全输入时**候选面板不显示组成/候选文本**，密码原文不进入面板或辅助功能树；
/// 4. Track A 在任何情况下都**不联网**（`networkAllowed` 恒为 `false`）。
public struct SecureInputPolicy: Equatable, Sendable {
    /// 当前是否处于系统「安全输入」状态。
    public let isSecureEventInput: Bool

    public init(isSecureEventInput: Bool) {
        self.isSecureEventInput = isSecureEventInput
    }

    /// 学习是否启用：安全输入下必须关闭。
    public var learningEnabled: Bool { !isSecureEventInput }

    /// 候选面板是否允许显示组成/候选文本：安全输入下必须抑制。
    public var panelShowsCompositionText: Bool { !isSecureEventInput }

    /// 是否允许网络访问：Track A 恒为 `false`。
    public var networkAllowed: Bool { false }

    /// Track A 本地输入是否可用：任何情况下都是 `true`（安全输入不阻断本地拼写）。
    public var localInputAvailable: Bool { true }
}
