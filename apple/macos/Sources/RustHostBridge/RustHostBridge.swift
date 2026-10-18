import Dispatch
import Foundation
import HostSupport

/// Rust 宿主的后端抽象。
///
/// 这是**唯一**允许接触 `lx_host_*` 的能力边界。真实实现
/// （``RustHostBridgeFFI/RustFFIBackend``）只在 macOS 上存在并引用 C 符号；
/// 纯测试可以注入一个 fake，从而在没有 Rust 静态库时也能验证桥接逻辑。
///
/// 语义约定（与 C ABI 一致）：
/// - `process` / `maintain` 抛 ``BridgeError`` 表示入口返回了非 `OK` 状态
///   （此时 Rust 侧未改写 `out_frame`，调用方保留的上一有效帧不变）；
///   帧内 `error != nil` 表示「入口成功但帧级错误」，不抛异常。
/// - 返回的 ``FrameSnapshot`` 必须已经**深拷贝**全部借用字节，调用后可安全跨界。
public protocol HostBackend: AnyObject {
    /// 推进一次事件。
    func process(_ event: SemanticEvent) throws -> FrameSnapshot
    /// 落盘学习层。
    func persist() throws
    /// 空闲维护。
    func maintain(nowMs: UInt64) throws -> FrameSnapshot
    /// 查询候选切片；返回值已经复制全部 Rust borrowed memory。
    func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot
    /// 设置候选视图；返回值已经复制全部 Rust borrowed memory。
    func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot
    /// 切换输入方案（settings UI Task 6）。成功时返回刚发布的帧（已深拷贝）。
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot
    /// 切换简拼（settings UI Task 6）。成功时返回刚发布的帧（已深拷贝）。
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot
    /// 安全输入下关闭学习（ABI v1 无对应入口，由后端在 `persist` 层抑制写盘）。
    func setLearningEnabled(_ enabled: Bool)
    /// 释放句柄。
    func destroy()
    /// Track B/C（契约 §11.2）：处理一条 AI 事件；`nowMs` 写入 native event.now_ms。
    /// 返回值已复制全部 Rust borrowed batch/effects/payload。
    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch
    /// 投递一条物理 Provider 返回；`nowMs` 是宿主物理回调时刻。
    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch
    /// 取当前 batch 快照（不推进时间）。
    func aiSnapshot() throws -> AITransportBatch
    /// Track B/C（契约 §11.2）：宿主选择 L1/Correction 候选（Task 5 唯一 C 选择入口）。
    /// 真实 backend 调 `lx_host_select_candidate_v2` 一次并立即 owned-copy 帧。
    /// 失败零写入零学习，由调用方按 stale 处理。
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot
}

/// 旧 fake backend 无需实现 AI 方法：默认一律抛 `internalError` + `abi`。
public extension HostBackend {
    func aiProcess(_ event: AITransportEvent, nowMs: UInt64) throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func aiDeliver(_ result: AITransportResult, nowMs: UInt64) throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    func aiSnapshot() throws -> AITransportBatch {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 5：旧 fake 默认 fail-closed（不实现 V2 select 路径）。Task 4 的真实 backend
    /// 在 `RustFFIBackend` 内直接调用静态导入的 C 符号 `lx_host_select_candidate_v2`
    ///（cbindgen 在 `lingxi_track_b_ai.h` 中声明），无运行时 dlsym fallback。
    func aiSelectDisplayCandidate(_ event: AITransportEvent, nowMs: UInt64) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 6：旧 fake 与任何未接入 v2 配置的后端均 fail-closed。
    ///
    /// 设置变更是写操作，不允许伪造成功——没有真实 `lx_host_set_scheme` 实现时
    /// 默认抛 `internalError` + `abi`，调用方保留旧帧与旧 UI 状态。
    func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }

    /// Task 6：与 ``setScheme(_:)`` 相同的 fail-closed 默认实现（见其文档）。
    func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        throw BridgeError.from(status: BridgeStatus.internalError, stage: BridgeStage.abi)
    }
}

/// Rust 引擎的 Swift 门面（Task 4：真桥接）。
///
/// ## 边界约定
/// - 只有本类型（及其后端）接触 `lx_host_*`；其余 Swift 代码只看到
///   ``FrameSnapshot`` / ``SemanticEvent`` 等值类型。
/// - 传给 Rust 的只有字节、整数与枚举，绝不传 Apple 类型（spec §4）。
/// - 所有对后端句柄的调用都串行化在 ``queue`` 上（决策 D1）。
///
/// ## 所有权 / 生命周期
/// - 帧字节在后端调用返回前完成深拷贝；``FrameSnapshot`` 不持有任何 FFI 内存。
/// - `deinit` 在 ``queue`` 上调用 `destroy`，保证句柄释放与在途调用不重叠。
public final class RustHostBridge {
    /// 宿主配置（创建时使用的值；供诊断/测试观察）。
    public let config: HostConfig

    private let queue: DispatchQueue
    private let backend: HostBackend

    /// 用于识别「当前线程已在宿主队列上」，避免重入 `queue.sync` 死锁。
    private static let queueMarker = DispatchSpecificKey<UInt8>()

    /// 注入式设计：纯测试用 fake backend，生产用 `RustHostBridgeFFI` 的便利初始化器。
    public init(config: HostConfig, queue: DispatchQueue, backend: HostBackend) {
        self.config = config
        self.queue = queue
        self.backend = backend
        queue.setSpecific(key: Self.queueMarker, value: 1)
    }

    deinit {
        // 不能在 deinit 的转义闭包里捕获 self，先取出后端引用。
        let backend = self.backend
        performOnQueue { backend.destroy() }
    }

    /// 推进一次按键，返回该次调用的帧快照。
    ///
    /// 返回 `nil` 表示入口返回了非 `OK` 状态（调用方**不得消费**该按键，§6.3）。
    /// 帧级错误通过 ``FrameSnapshot/error`` 表达，仍在返回值内。
    ///
    /// 宿主私有事件（``SemanticEvent/passthrough`` / ``candidateCollapse`` /
    /// ``candidateExpand``）没有 `LX_EV_*` 标签，**绝不允许**进入 backend；正常
    /// 由 `InputController` 在路由层拦截，此处是防御性第二道闸门，返回 `nil`。
    public func process(_ event: SemanticEvent) -> FrameSnapshot? {
        guard event.isFFIEncodable else { return nil }
        return performOnQueue { try? backend.process(event) }
    }

    /// 持久化学习状态；失败抛 ``BridgeError``。
    public func persist() throws {
        try performOnQueue { try backend.persist() }
    }

    /// 周期性维护（过期/回收）。返回 `nil` 表示入口非 `OK`。
    public func maintain(nowMs: UInt64) -> FrameSnapshot? {
        performOnQueue { try? backend.maintain(nowMs: nowMs) }
    }

    /// 设置候选视图。
    public func setView(expectedGeneration: UInt64, start: UInt32, highlight: UInt32) throws -> FrameSnapshot {
        try performOnQueue { try backend.setView(expectedGeneration: expectedGeneration, start: start, highlight: highlight) }
    }

    /// 切换输入方案（settings UI Task 6）；失败抛 ``BridgeError``，调用方保留旧帧。
    ///
    /// 整个 setter → `lx_host_current_frame` 序列在本 bridge 的串行 queue 上完成，
    /// 因此满足 ABI 的「同一 handle 连续调用」契约；不要绕过本类型直接持有后端并发调用。
    public func setScheme(_ scheme: UInt32) throws -> FrameSnapshot {
        try performOnQueue { try backend.setScheme(scheme) }
    }

    /// 切换简拼（settings UI Task 6）；失败抛 ``BridgeError``，调用方保留旧帧。
    ///
    /// 与 ``setScheme(_:)`` 一样在串行 queue 上完成 setter + 取帧的连续两步。
    public func setJianpin(_ enabled: Bool) throws -> FrameSnapshot {
        try performOnQueue { try backend.setJianpin(enabled) }
    }

    /// 查询候选切片。
    public func querySlice(expectedGeneration: UInt64, start: UInt32, limit: UInt32) throws -> CandidateSliceSnapshot {
        try performOnQueue { try backend.querySlice(expectedGeneration: expectedGeneration, start: start, limit: limit) }
    }

    /// 在同一宿主队列上连续执行一个后端事务。
    ///
    /// body 内部的后端调用不会被另一个 bridge 操作插入；已在队列上时复用
    /// re-entry marker，避免 shared sync 递归死锁。
    public func withBackendTransaction<T>(_ body: (any HostBackend) throws -> T) rethrows -> T {
        try performOnQueue { try body(backend) }
    }

    /// 安全输入下关闭学习（spec §7.3）。
    public func setLearningEnabled(_ enabled: Bool) {
        performOnQueue { backend.setLearningEnabled(enabled) }
    }

    /// 在宿主队列上同步执行；若已在队列上则直接执行（避免死锁）。
    private func performOnQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: Self.queueMarker) != nil {
            return try body()
        }
        return try queue.sync(execute: body)
    }
}
