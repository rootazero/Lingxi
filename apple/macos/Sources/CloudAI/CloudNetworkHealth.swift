import Foundation

/// 云端路径健康状态机（代理故障退避任务）。
///
/// 语义（契约）：
/// - 第 1 次路径故障 → **degraded**：仍然放行（不冷却），因为单次失败可能是瞬时抖动；
/// - 第 2 次 → 冷却 5s；第 3 次 → 15s；第 4 次 → 45s；第 5 次起 → 120s 封顶；
/// - 冷却到期后，下一次**真实**请求半开放行（不做合成探针）；
/// - 半开请求成功 → 计数复位，回到 healthy；
/// - 冷却期间**零网络请求**被发出（由 ``CloudL2Transport`` 在出网前查询）。
///
/// 只有**路径故障**（`CloudTransportFailure.isPathFault`）参与计数；
/// 429 / 5xx / 4xx / 无效响应既不计数也不解除既有冷却。
///
/// 借鉴 qingjian 的「失败调用也计入最小间隔」经验：故障期连续按键不会每次都触发
/// 一次失败请求——失败本身已经把下一次请求推入冷却窗口。
public actor CloudNetworkHealth {

    /// 冷却阶梯（秒）：索引 0 = 第 2 次故障，索引 1 = 第 3 次，索引 2 = 第 4 次，
    /// 索引 3 = 第 5 次及以后（封顶）。
    public static let cooldownLadder: [TimeInterval] = [5, 15, 45, 120]

    /// 状态快照（只读观测用）。
    public struct Snapshot: Equatable, Sendable {
        public var consecutivePathFailures: Int
        public var coolingDownUntil: TimeInterval?
        public var isCoolingDown: Bool
    }

    private var consecutivePathFailures = 0
    private var cooldownUntil: TimeInterval?
    private let now: @Sendable () -> TimeInterval

    /// - Parameter now: 单调时间源（秒）。测试注入可控时钟以获得确定性结果。
    public init(now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }) {
        self.now = now
    }

    /// 连续路径故障计数。
    public var failureCount: Int { consecutivePathFailures }

    /// 当前是否处于冷却期。
    public func isCoolingDown() -> Bool { cooldownRemaining() != nil }

    /// 冷却剩余秒数；`nil` 表示不在冷却期（可放行）。
    ///
    /// 冷却到期后返回 `nil`——下一次**真实**请求即半开，不发合成探针。
    public func cooldownRemaining() -> TimeInterval? {
        guard let until = cooldownUntil else { return nil }
        let remaining = until - now()
        return remaining > 0 ? remaining : nil
    }

    /// 状态快照。
    public func snapshot() -> Snapshot {
        Snapshot(consecutivePathFailures: consecutivePathFailures,
                 coolingDownUntil: cooldownUntil,
                 isCoolingDown: cooldownRemaining() != nil)
    }

    /// 记录一次成功请求：计数复位、冷却解除。
    public func recordSuccess() {
        consecutivePathFailures = 0
        cooldownUntil = nil
    }

    /// 记录一次**非路径**失败（429 / 5xx / 4xx / 无效响应）。
    ///
    /// 既不增加路径故障计数，也不解除既有冷却（服务器错误不是网络恢复的证据）。
    public func recordNonPathFailure() {
        // no-op by design
    }

    /// 记录一次路径故障，返回本次施加的冷却时长（秒）。
    ///
    /// 第 1 次故障返回 0（degraded，仍放行）；第 2 次起按阶梯施加冷却。
    @discardableResult
    public func recordPathFailure() -> TimeInterval {
        consecutivePathFailures += 1
        guard consecutivePathFailures >= 2 else { return 0 }
        let index = min(consecutivePathFailures - 2, Self.cooldownLadder.count - 1)
        let cooldown = Self.cooldownLadder[index]
        cooldownUntil = now() + cooldown
        return cooldown
    }
}
