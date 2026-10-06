import Foundation
import HostSupport

/// Rust 引擎的 Swift 门面（Task 3 **存根**）。
///
/// ## 边界约定
/// - 这是唯一允许接触 `lx_host_*` C ABI 的类型；其余 Swift 代码只看到
///   ``FrameSnapshot`` / ``SemanticEvent`` 等值类型。
/// - 传给 Rust 的只有字节、整数与枚举，绝不传 Apple 类型（spec §4）。
/// - 调用只发生在 ``HostSupport/HostExecutionContext`` 的串行队列上。
///
/// ## Task 3 范围
/// 真正的事件编码、帧解码与 `lingxi_track_a.h` 静态库链接在 **Task 4** 接入。
/// 存根固定返回 `nil`（无有效帧 ⇒ 宿主不消费任何按键），因此不会引用任何
/// C 符号，`swift build` / `swift test` 无需预构建 Rust 静态库。
public final class RustHostBridge {
    public let config: HostConfig

    public init(config: HostConfig) throws {
        self.config = config
    }

    /// 推进一次按键，返回该次调用的帧快照。
    ///
    /// Task 3 存根：始终返回 `nil`。Task 4 会在这里完成
    /// `encode(SemanticEvent) -> LxEvent` 与 `decode(LxFrame) -> FrameSnapshot`。
    public func process(_ event: SemanticEvent) -> FrameSnapshot? {
        _ = event
        return nil
    }

    /// 持久化学习状态。Task 3 存根为空操作（真正的写盘由 Rust 侧执行）。
    public func persist() throws {}

    /// 周期性维护（过期/回收）。Task 3 存根：始终返回 `nil`。
    public func maintain(nowMs: UInt64) -> FrameSnapshot? {
        _ = nowMs
        return nil
    }
}
