import Foundation

/// 宿主可语义化的按键事件。
///
/// 该枚举是 `lingxi_track_a.h` 冻结事件标签（§14.1）在 Swift 侧的唯一表达。
/// **只有引擎事件**与 Rust ABI 的 `LX_EV_*` 常量一一对应；``passthrough``、
/// ``candidateCollapse``、``candidateExpand`` 是宿主私有值，**没有**对应的
/// `LX_EV_*` 标签，永远不会出现在 FFI 边界另一侧。用 ``SemanticEvent/isFFIEncodable``
/// 判定某事件能否编码为有效 `LxEvent`，用 ``SemanticEvent/route`` 做 bridge 前的
/// 路由分派（spec §5）。
///
/// 时间戳 `nowMs` 由宿主注入（Rust 层不取时钟，CLAUDE.md）。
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
    /// 横排候选行动作（宿主私有值；**不得**跨 FFI 编码）。
    ///
    /// `delta == +1` 推进到下一行首，`-1` 回退到上一行首。`delta == 0` 是
    /// 协调器内部用作「仅触发 reconcile」的私有信号，不来自键盘；本类型仍暴露
    /// 以便测试覆盖，但 `KeyEventNormalizer` **不会**产生 `delta == 0`。
    case candidateRow(delta: Int16, nowMs: UInt64)
    /// 横排候选选择键（数字 1…9 → slot 0…8，宿主私有值；**不得**跨 FFI 编码）。
    ///
    /// 选择路径走 ``VisibleCandidateSnapshot/payload(forSlot:)``，slot 越界按
    /// `staleSnapshot` 丢弃，绝不裸下标直送 Rust。
    case candidateSlot(slot: UInt8, nowMs: UInt64)
}

/// 候选面板私有指令（spec §5）：只在 Swift 宿主本地面板路径消费。
public enum CandidatePanelDirective: Equatable, Sendable {
    /// 收起候选面板（横排专用）。
    case collapse
    /// 展开候选面板（横排专用）。
    case expand
}

/// ``SemanticEvent`` 的宿主路由分类（spec §5）。
///
/// 这是 `InputController` 在调用 Rust bridge **之前**的唯二分派依据：
/// 只有 ``engine`` 会进入 `RustHostBridge.process`；``panel`` 在 main-actor
/// 面板路径本地消费；``passthrough`` 交还目标应用。
public enum SemanticEventRoute: Equatable, Sendable {
    /// 交还目标应用：不消费、不发 bridge。
    case passthrough
    /// 宿主私有候选面板指令：只在面板路径消费，绝不跨 FFI。
    case panel(CandidatePanelDirective)
    /// 引擎事件：经 `RustHostBridge.process`。
    case engine
}

public extension SemanticEvent {
    /// 宿主路由分类（spec §5）。
    var route: SemanticEventRoute {
        switch self {
        case .passthrough:
            return .passthrough
        case .candidateCollapse:
            return .panel(.collapse)
        case .candidateExpand:
            return .panel(.expand)
        case .candidateRow, .candidateSlot:
            // 横排候选行/选择键是宿主私有动作，必须在 bridge 前截获，绝不跨 FFI。
            // InputController 在 .engine 分支外专设 .candidateAction 路径消费。
            return .passthrough
        case .char, .backspace, .space, .enter, .escape, .select, .moveSelection, .movePage, .reset:
            return .engine
        }
    }

    /// 宿主在调用 Rust bridge **之前**的分派决策（spec §5）。
    ///
    /// 与 ``route`` 同义，但显式携带引擎事件，供 `InputController` 唯一调用
    /// `RustHostBridge.process` 的分支使用。`.candidateRow` / `.candidateSlot`
    /// 走 ``HostDispatch/candidateAction`` 私有分支，绝不进入 engine。
    var dispatch: HostDispatch {
        switch self {
        case .passthrough:
            return .passToClient
        case .candidateCollapse:
            return .panelDirective(.collapse)
        case .candidateExpand:
            return .panelDirective(.expand)
        case .candidateRow, .candidateSlot:
            return .candidateAction(self)
        case .char, .backspace, .space, .enter, .escape, .select, .moveSelection, .movePage, .reset:
            return .engine(self)
        }
    }

    /// 该事件是否存在调用 `RustHostBridge.process` 的可能（spec §5：只有引擎事件）。
    ///
    /// 负覆盖锚点：`passthrough` / `candidateCollapse` / `candidateExpand` /
    /// `candidateRow` / `candidateSlot` 恒为 `false`。
    var mayInvokeRustBridge: Bool { dispatch.invokesRustBridge }

    /// 该事件是否存在对应的 `LX_EV_*` 标签、可编码为有效 `LxEvent`。
    ///
    /// `passthrough` / `candidateCollapse` / `candidateExpand` / `candidateRow` /
    /// `candidateSlot` 为宿主私有值，返回 `false`：它们**不可能**成为有效 FFI 事件
    /// （编码器只会写出 `LX_EV_NONE`，Rust 侧以 `INVALID_EVENT` 拒绝）。
    var isFFIEncodable: Bool { route == .engine }
}

/// `InputController` 在 bridge 之前的宿主分派决策（spec §5，reviewer I1）。
///
/// 该类型位于**不依赖** `RustHostBridge` 的 `HostSupport` target：`passToClient`
/// 与 `panelDirective` / `candidateAction` 分支在编译期就**不可能**触达
/// `RustHostBridge.process`，只有 `.engine` 允许跨 FFI。控制器只切换此枚举，
/// 不自行判断路由。
public enum HostDispatch: Equatable, Sendable {
    /// 交还目标应用：不消费、不调用 bridge。
    case passToClient
    /// 宿主私有候选面板指令：仅在本地面板路径消费，绝不调用 bridge。
    case panelDirective(CandidatePanelDirective)
    /// 宿主私有候选行/选择键动作：仅由 ``CandidateNavigationCoordinator`` 消费，
    /// 绝不调用 bridge，也不写文档；边界 stale 由协调器自行拒绝。
    case candidateAction(SemanticEvent)
    /// 引擎事件：唯一允许调用 `RustHostBridge.process` 的分支。
    case engine(SemanticEvent)

    /// 该分派是否允许调用 `RustHostBridge.process`。
    public var invokesRustBridge: Bool {
        if case .engine = self { return true }
        return false
    }
}
