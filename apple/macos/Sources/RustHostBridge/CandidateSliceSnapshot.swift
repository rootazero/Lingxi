import Foundation

/// 一次候选切片查询的拥有型结果。
///
/// Rust 返回的 `LxSliceResult`、候选数组和文本都是 borrowed memory；本类型只保存
/// Swift 值，在下一次同一 handle 调用后仍然有效。
public struct CandidateSliceSnapshot: Equatable, Sendable {
    public let generation: UInt64
    public let sessionId: UInt64
    public let total: UInt32
    public let actualStart: UInt32
    public let items: [CandidateItem]
    public let hasMore: Bool

    public init(
        generation: UInt64,
        sessionId: UInt64,
        total: UInt32,
        actualStart: UInt32,
        items: [CandidateItem],
        hasMore: Bool
    ) {
        self.generation = generation
        self.sessionId = sessionId
        self.total = total
        self.actualStart = actualStart
        self.items = items
        self.hasMore = hasMore
    }
}
