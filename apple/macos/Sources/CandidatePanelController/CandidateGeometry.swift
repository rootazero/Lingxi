import Foundation
import HostSupport

/// 候选面板的**纯值**定位几何（不依赖 AppKit / NSScreen）。
///
/// 定位规则（spec §8）：
/// 1. 优先放在光标**下方**；下方空间不足时改放**上方**；
/// 2. 水平方向以光标左缘为锚，随后 clamp 到 `visibleFrame` 内；
/// 3. 垂直方向在上下都不足时也 clamp 回 `visibleFrame`，保证面板始终可见。
///
/// 坐标系：macOS 屏幕坐标（原点左下、y 向上）。该类型无副作用、可在任意线程使用，
/// 因此可以在不需要 AppKit 的纯测试里验证。
public struct CandidateGeometry: Equatable, Sendable {
    /// 一次定位的结果。
    public struct Placement: Equatable, Sendable {
        /// 面板应在的屏幕坐标矩形（已 clamp）。
        public let frame: CGRect
        /// 是否放置在光标上方（`false` 表示下方）。
        public let placedAbove: Bool

        public init(frame: CGRect, placedAbove: Bool) {
            self.frame = frame
            self.placedAbove = placedAbove
        }
    }

    /// 计算面板矩形。
    ///
    /// - Parameters:
    ///   - anchor: 光标锚点矩形（屏幕坐标，通常取自 client 的 `firstRect`）。
    ///   - panelSize: 面板期望尺寸。
    ///   - visibleFrame: 目标屏幕的可见区域。
    ///   - gap: 面板与光标之间的间距。
    public static func placement(
        anchor: CGRect,
        panelSize: CGSize,
        visibleFrame: CGRect,
        gap: CGFloat
    ) -> Placement {
        let width = max(panelSize.width, 0)
        let height = max(panelSize.height, 0)

        // 水平：以光标左缘对齐，clamp 进可见区域。
        let x = clamp(
            anchor.minX,
            lower: visibleFrame.minX,
            upper: max(visibleFrame.minX, visibleFrame.maxX - width)
        )

        // 垂直：先下方，再上方。
        let below = anchor.minY - gap - height
        let above = anchor.maxY + gap

        if below >= visibleFrame.minY {
            return Placement(
                frame: CGRect(x: x, y: below, width: width, height: height),
                placedAbove: false
            )
        }
        if above + height <= visibleFrame.maxY {
            return Placement(
                frame: CGRect(x: x, y: above, width: width, height: height),
                placedAbove: true
            )
        }
        // 上下都不足：贴上方并 clamp。
        let y = clamp(
            above,
            lower: visibleFrame.minY,
            upper: max(visibleFrame.minY, visibleFrame.maxY - height)
        )
        return Placement(
            frame: CGRect(x: x, y: y, width: width, height: height),
            placedAbove: true
        )
    }

    /// 把矩形 clamp 进边界（分别对 x / y 轴）。
    public static func clamped(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        let x = clamp(rect.minX, lower: bounds.minX, upper: max(bounds.minX, bounds.maxX - rect.width))
        let y = clamp(rect.minY, lower: bounds.minY, upper: max(bounds.minY, bounds.maxY - rect.height))
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}

/// 候选点击 → 选择事件的**纯值**映射（不依赖 AppKit，可纯测试）。
///
/// 面板内命中的是**窗口内相对行**，而 Rust 引擎消费的是**绝对**候选下标；
/// 该类型是这一转换的唯一来源，供面板命中测试与测试用例共用。
public enum CandidateClick {
    /// 窗口内相对行 + 窗口起点 → 绝对候选下标。
    ///
    /// 行号非正时返回窗口起点本身；全程使用 `&+`，即使极端输入也**不触发**
    /// 算术溢出陷阱（与渲染路径对无符号下溢的防护一致）。
    public static func absoluteIndex(row: Int, windowStart: UInt32) -> UInt32 {
        guard row > 0 else { return windowStart }
        return windowStart &+ UInt32(row)
    }

    /// 面板点击（相对行）→ 供宿主消费的绝对 `.select` 事件（`nowMs` 由宿主注入）。
    public static func selectionEvent(row: Int, windowStart: UInt32, nowMs: UInt64) -> SemanticEvent {
        .select(index: absoluteIndex(row: row, windowStart: windowStart), nowMs: nowMs)
    }
}
