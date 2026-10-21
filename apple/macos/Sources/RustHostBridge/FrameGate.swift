import Foundation

/// 纯值「消费闸门」（§6.3）。
///
/// 规则：
/// - 帧级错误 ⇒ 不消费，并复位内部世代（下一有效帧重新开始计数）；
/// - `generation` 与上一已处理帧相同 ⇒ 引擎状态未变（边界 no-op / 无组合）⇒ 不消费；
/// - 否则记录新世代并允许消费。
///
/// 该类型不依赖 AppKit / FFI，可在纯测试中完整验证消费判定。
///
/// **Reset 语义（I1）**：Reset / 激活 / 反激活后**不得**把基线清成 `nil`，
/// 否则紧随其后、引擎状态其实未变的同世代帧会被误判为「变化」而消费。
/// 正确做法是用 Reset 返回帧的 `generation` 作为基线（``reset(to:)``）。
public struct FrameGate: Sendable, Equatable {
    private var lastGeneration: UInt64?

    public init() {}
    
    /// 当前记录的世代（用于调试日志）
    public var trackedGeneration: UInt64? { lastGeneration }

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

    /// 以已知世代建立基线。
    ///
    /// 传入 Reset 返回的帧后，与该帧同世代的下一帧会被判定为未变化（不消费），
    /// 只有世代真正推进才消费。传入 `nil` 或帧级错误帧 ⇒ 清空基线（无基线），
    /// 此时后续**错误帧**仍由 ``shouldConsume`` 明确拒绝，不会静默吞掉。
    public mutating func reset(to frame: FrameSnapshot?) {
        guard let frame, frame.error == nil else {
            lastGeneration = nil
            return
        }
        lastGeneration = frame.generation
    }

    /// 复位：清除已记录的世代（下一个非错误帧视为新帧）。
    public mutating func reset() {
        lastGeneration = nil
    }

    /// 当前记录的世代（仅用于测试观察）。
    public var trackedGeneration: UInt64? { lastGeneration }

    // MARK: - 显示专用闸门（T9）

    /// 独立的显示世代基线；只供导航 / 刷新帧使用，**不影响**提交闸门。
    private var lastDisplayGeneration: UInt64?

    /// 判定导航 / 刷新帧是否应被显示；会更新显示世代基线。
    ///
    /// - 帧级错误 ⇒ 不接受（不更新基线）；
    /// - 帧世代 **严格小于** 上一已显示世代 ⇒ 不接受（过期帧）；
    /// - 否则（相同世代的新视口、或世代推进）记录世代并接受。
    ///
    /// 同世代的导航刷新**不被拒绝**：候选导航只改变视口，不推进引擎世代，
    /// 因此必须允许同世代多次调用，否则第二个及之后的导航步骤会被静默丢弃。
    ///
    /// **不触碰** ``shouldConsume`` 的基线；两个闸门严格独立。
    /// 调用方负责只在导航 / 刷新路径上调用本方法；选择提交帧仍只经 ``shouldConsume``。
    public mutating func acceptDisplay(_ frame: FrameSnapshot) -> Bool {
        guard frame.error == nil else { return false }
        if let last = lastDisplayGeneration, frame.generation < last { return false }
        lastDisplayGeneration = frame.generation
        return true
    }

    /// 重置显示基线（激活 / 失活 / 引擎复位时调用）。
    public mutating func resetDisplay() {
        lastDisplayGeneration = nil
    }

    /// 当前记录的显示世代（仅用于测试观察）。
    public var trackedDisplayGeneration: UInt64? { lastDisplayGeneration }
}
