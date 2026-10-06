import Foundation

/// 宿主可语义化的按键事件。
///
/// 该枚举是 `lingxi_track_a.h` 冻结事件标签（§14.1）在 Swift 侧的唯一表达，
/// 与 Rust ABI 的 `LX_EV_*` 常量一一对应。额外保留 ``passthrough`` 表示
/// 「宿主不消费、把原始按键交还焦点应用」——它永远不会跨 FFI 边界。
///
/// 时间戳 `nowMs` 由宿主注入（Rust 层不取时钟，CLAUDE.md）。
///
/// ``candidateCollapse`` / ``candidateExpand`` 是宿主私有布局事件，只在 Swift
/// 侧（`InputController` → `CandidatePanelController`）消费；它们**没有**对应的
/// `LX_EV_*` 标签，FFI 编码器不得接受（spec §5）。
public enum SemanticEvent: Equatable, Sendable {
    /// 无修饰可打印 ASCII 字符（`LX_EV_CHAR`，0x21...0x7E）。
    case char(UInt8, nowMs: UInt64)
    /// 退格（`LX_EV_BACKSPACE`）。
    case backspace(nowMs: UInt64)
    /// 空格（`LX_EV_SPACE`）。
    case space(nowMs: UInt64)
    /// 回车/换行（`LX_EV_ENTER`）。
    case enter(nowMs: UInt64)
    /// 取消当前组成（`LX_EV_ESCAPE`）。
    case escape(nowMs: UInt64)
    /// 选择候选（`LX_EV_SELECT`）。`index` 由 KeyEventNormalizer 产生。
    case select(index: UInt32, nowMs: UInt64)
    /// 上下移动高亮（`LX_EV_MOVE_SELECTION`）。
    case moveSelection(delta: Int16, nowMs: UInt64)
    /// 前后翻页（`LX_EV_MOVE_PAGE`）。
    case movePage(delta: Int16, nowMs: UInt64)
    /// 复位宿主会话状态（`LX_EV_RESET`）。
    case reset(nowMs: UInt64)
    /// 交还焦点应用：不发 Rust、不消费（宿主私有值）。
    case passthrough
    /// 收起候选面板（横排专用，宿主私有值；**不得**跨 FFI 编码）。
    case candidateCollapse
    /// 展开候选面板（横排专用，宿主私有值；**不得**跨 FFI 编码）。
    case candidateExpand
}
