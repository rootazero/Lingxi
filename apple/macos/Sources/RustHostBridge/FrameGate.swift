import Foundation

/// 纯值「消费闸门」（§6.3）。
///
/// 规则：
/// - 帧级错误 ⇒ 不消费，并复位内部世代（下一有效帧重新开始计数）；
/// - `generation` 与上一已处理帧相同 ⇒ 引擎状态未变（边界 no-op / 无组合）⇒ 不消费；
/// - 否则记录新世代并允许消费。
///
/// 该类型不依赖 AppKit / FFI，可在纯测试中完整验证消费判定。
public struct FrameGate: Sendable, Equatable {
    private var lastGeneration: UInt64?

    public init() {}

    /// 判定该帧是否应被消费；会更新内部世代。
    public mutating func shouldConsume(_ frame: FrameSnapshot) -> Bool {
        if frame.error != nil {
            reset()
            return false
        }
        if frame.generation == lastGeneration {
            return false
        }
        lastGeneration = frame.generation
        return true
    }

    /// 复位（激活 / 反激活 / Reset 后调用）。
    public mutating func reset() {
        lastGeneration = nil
    }

    /// 当前记录的世代（仅用于测试观察）。
    public var trackedGeneration: UInt64? { lastGeneration }
}
