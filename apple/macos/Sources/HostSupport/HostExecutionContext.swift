import Dispatch

/// 宿主共享串行执行上下文。
///
/// ## 决策 D1（2026-10-06，Task 3 落地）
///
/// `InputController` / `ClientSession` / `RustHostBridge` 的全部可变状态都只允许在
/// **同一个专用串行 `DispatchQueue`** 上访问；候选面板等 UI 仍留在主线程。
///
/// 为什么不选主线程：`handle(_:client:)` 必须同步返回 `Bool`，而 Rust 侧
/// `lx_host_process` 是同步调用。让这条调用发生在宿主队列上，可以把主线程的
/// 直接阻塞窗口限制为「队列排队 + engine 处理」，同时给宿主状态一个明确的
/// happens-before 关系（spec §4「同一个串行执行上下文」）。
///
/// 为什么不用 `@unchecked Sendable`：`DispatchQueue.sync(execute:)` 的闭包是
/// 非逃逸、非 `Sendable` 的，因此非 `Sendable` 的状态所有者可以在闭包内被安全捕获，
/// 编译器会拒绝任何跨线程/逃逸传递。这个结构不允许用 `@unchecked Sendable`
/// 掩盖竞态。
public struct HostExecutionContext: Sendable {
    /// 专用串行队列（`DispatchQueue(label:)` 默认串行）。
    public let queue: DispatchQueue

    /// 全进程唯一的宿主执行上下文。
    public static let shared = HostExecutionContext()

    private init() {
        queue = DispatchQueue(
            label: "com.lingxi.inputmethod.track-a.host",
            qos: .userInteractive
        )
    }

    /// 在宿主队列上同步执行 `body`（可在其中自由访问宿主状态）。
    public func sync<T>(_ body: () throws -> T) rethrows -> T {
        try queue.sync(execute: body)
    }

    /// 断言当前代码确实运行在宿主队列上。
    ///
    /// 供宿主状态所有者的入口方法做「队列前置条件」检查；在 Debug 下是硬断言，
    /// 在 Release 下是空操作。只应在已经确定使用该上下文的调用点使用。
    public func assertCurrent(file: StaticString = #fileID, line: UInt = #line) {
        dispatchPrecondition(condition: .onQueue(queue))
    }
}
