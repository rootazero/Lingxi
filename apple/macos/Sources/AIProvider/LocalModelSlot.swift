import AIHostBridge
import Foundation

/// 进程唯一的本地 FM 物理 slot（契约 §1、§5.6、§8）。
///
/// 与 Rust 逻辑 registry 分离：逻辑 deadline / stale 不释放 slot；只有物理调用
/// 正常返回、或已取消请求的物理返回，才以持有的 ticket 释放。跨 host 共享同一 slot。
public actor LocalModelSlot {
    /// 生产唯一实例；测试可注入独立实例。
    public static let shared = LocalModelSlot()

    /// 占用结果：拿到 ticket、slot 被占（LocalBusy）、或该请求在占用前已被取消。
    enum Acquisition: Equatable {
        case acquired(UInt64)
        case busy
        case cancelled
    }

    /// 占用前到达的取消墓碑上限；只保留最近的若干个，防止从未占用的取消无限累积。
    private static let tombstoneLimit = 64

    private var holder: (ticket: UInt64, stamp: AIRequestStamp, cancelled: Bool)?
    private var nextTicket: UInt64 = 1
    private var tombstones: [AIRequestStamp] = []

    public init() {}

    /// 当前是否有物理调用占用 slot。
    public var isOccupied: Bool { holder != nil }

    /// 尝试占用。占用前已被取消的请求消费墓碑并返回 `.cancelled`（不启动物理调用）；
    /// 已被占用返回 `.busy`（调用方报 LocalBusy，不启动物理调用）。
    func acquire(for stamp: AIRequestStamp) -> Acquisition {
        if let index = tombstones.firstIndex(of: stamp) {
            tombstones.remove(at: index)
            return .cancelled
        }
        guard holder == nil else { return .busy }
        let ticket = nextTicket
        nextTicket &+= 1
        holder = (ticket, stamp, false)
        return .acquired(ticket)
    }

    /// 标记持有者已取消（不释放 slot）；尚未占用的请求记墓碑，使其随后的占用直接取消。
    func cancel(_ stamp: AIRequestStamp) {
        if let current = holder, current.stamp == stamp {
            holder = (current.ticket, current.stamp, true)
            return
        }
        guard !tombstones.contains(stamp) else { return }
        tombstones.append(stamp)
        if tombstones.count > Self.tombstoneLimit { tombstones.removeFirst() }
    }

    /// 物理返回时释放；返回该请求是否已被取消。ticket 不匹配时不动 slot。
    func release(_ ticket: UInt64) -> Bool {
        guard let current = holder, current.ticket == ticket else { return false }
        holder = nil
        return current.cancelled
    }
}
