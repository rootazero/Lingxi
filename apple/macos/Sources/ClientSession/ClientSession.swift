import Foundation
import InputMethodKit

/// 一个 client 上的输入会话状态（spec §5）。
///
/// 所有权：全部可变状态只允许在 ``HostSupport/HostExecutionContext`` 的专用串行队列上访问。
/// 类型本身刻意保持非 `Sendable`——编译器会拒绝把它交给逃逸闭包，
/// 从而防止绕过队列直接并发访问（不使用 `@unchecked Sendable`）。
public final class ClientSession {
    /// 会话标识，注入 Rust 帧的 `session_id`。
    public let sessionId: UInt64

    /// 当前 client。标注 `weak`：client 由 AppKit 持有，宿主只观察。
    public private(set) weak var client: (any IMKTextInput)?

    /// 帧世代号；宿主用它丢弃过期帧（Task 4 接入）。
    public private(set) var generation: UInt64 = 0

    /// 激活令牌；每次 `activate` 调用单调递增（不依赖 `sessionId`）。
    /// 是 ``CandidateSelectionPayload`` / `VisibleCandidateSnapshot` 的 `activation` 唯一来源
    /// （由 `InputController.currentActivation` 读取），重复 activate 后旧 payload 一律 stale。
    public private(set) var activationToken: UInt64 = 0

    /// 会话是否处于 active 状态。
    public private(set) var isActive: Bool = false

    /// 宿主侧的 marked text 镜像范围（相对 client 文档）。
    public private(set) var markedTextRange = NSRange(location: 0, length: 0)

    public init(client: any IMKTextInput, sessionId: UInt64) {
        self.client = client
        self.sessionId = sessionId
    }

    /// 是否存在组成中的 marked text。
    public var hasComposition: Bool {
        markedTextRange.length > 0
    }

    /// 进入 active：绑定 client、递增世代与激活令牌、清空残留组成状态。
    public func activate(client: any IMKTextInput) {
        self.client = client
        generation &+= 1
        activationToken &+= 1
        isActive = true
        markedTextRange = NSRange(location: 0, length: 0)
    }

    /// 进入 inactive：仅更新宿主镜像状态。
    ///
    /// 注意：`deactivate` **不做任何隐式提交**；发 Reset、清 marked text、
    /// 隐藏面板、持久化由 ``InputController`` 按固定顺序驱动（§5）。
    public func deactivate() {
        isActive = false
        markedTextRange = NSRange(location: 0, length: 0)
    }

    /// 同步宿主侧的 marked text 镜像（由 InputController 在写入 client 后调用）。
    public func updateMarkedRange(_ range: NSRange) {
        markedTextRange = range
    }
}
