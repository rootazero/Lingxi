import AppKit
import HostSupport

extension KeyModifiers {
    /// 把 `NSEvent.ModifierFlags` 映射到平台无关的 ``KeyModifiers``。
    ///
    /// 这是**唯一**读取 AppKit 修饰键位的地方（§6.1）。
    public init(_ flags: NSEvent.ModifierFlags) {
        var modifiers = KeyModifiers()
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.function) { modifiers.insert(.function) }
        if flags.contains(.numericPad) { modifiers.insert(.numericPad) }
        self = modifiers
    }
}

/// 把平台按键事件归一化为宿主语义事件（spec §6.2）。
///
/// 纯函数：决策核心只依赖 ``KeyStroke`` / ``KeyModifiers`` 等值类型，
/// 不依赖 AppKit，因此完整矩阵可以在任意平台单测。修饰键的处理只发生在这里。
public enum KeyEventNormalizer {

    /// 硬性交还焦点应用的修饰键：Cmd / Ctrl / Option / Fn（含任意组合）。
    private static let handedBackModifiers: KeyModifiers = [.command, .control, .option, .function]

    /// 参与可打印字符判定的修饰键：Shift / CapsLock 存在即交还。
    private static let textModifiers: KeyModifiers = [.shift, .capsLock]

    /// 导航键放行的修饰键集合：`.function` 与 `.numericPad`。
    ///
    /// 这两个不是用户意图修饰键，而是 AppKit 对「功能键组」的分类标志：真实键盘上
    /// `↑`/`↓`/`PageUp`/`PageDown` 常常置位 `.function`（Fn 组），方向键/翻页键还常带
    /// `.numericPad`。因此导航键只在修饰键是本集合的**子集**时才映射为移动事件；
    /// 出现 `Cmd`/`Ctrl`/`Option`/`Shift`/`CapsLock` 等真实修饰则交还目标应用
    /// （spec §6.2「有修饰的上述导航键」）。
    private static let navigationModifierAllowlist: KeyModifiers = [.function, .numericPad]

    /// AppKit 适配：从 `NSEvent` 抽取 ``KeyStroke`` 后走纯决策核心。
    public static func normalize(
        _ event: NSEvent,
        hasComposition: Bool,
        hasCandidates: Bool,
        nowMs: UInt64,
        tabBoundToCandidatePage: Bool = true
    ) -> SemanticEvent {
        let stroke = KeyStroke(
            keyCode: event.keyCode,
            modifiers: KeyModifiers(event.modifierFlags),
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            // 真实字符：保留 Shift+a→A、Shift+1→!、非 US 布局与死键组合的结果。
            characters: event.characters
        )
        return normalize(stroke, hasComposition: hasComposition, hasCandidates: hasCandidates,
                          nowMs: nowMs, tabBoundToCandidatePage: tabBoundToCandidatePage)
    }

    /// 纯决策核心。
    ///
    /// - Parameter hasComposition: 当前会话是否存在 marked text / 候选。
    ///   数字与 `-`/`=` 只在有组成时才映射为 `Select`/`MovePage`；
    ///   越界与否由 Rust 判定，宿主的「未消费则交还」规则见 §6.3。
    /// - Parameter hasCandidates: 当前会话是否存在非空候选列表。
    ///   `[`/`]` 只在有候选时才映射为 `candidateExpand`/`candidateCollapse`；
    ///   ↑/↓ 在有候选时映射为 `candidateCollapse`/`candidateExpand`；
    ///   无候选时必须交还（或回退为高亮移动），不得进入 Rust 组成路径。
    /// - Parameter tabBoundToCandidatePage: 宿主/设置是否把 Tab 绑定到候选移动。
    ///   缺省 `true`（Tab 下一个候选、Shift+Tab 上一个候选）；为 `false` 时 Tab
    ///   直接 passthrough，**绝不**吞键。旧 association/联想 Tab 接受路径已删除
    ///   （2026-10-20 L2 契约改造：Rust 侧 L2 只做追加，联想不再有 UI 上屏路径），
    ///   Tab 恒为候选移动或透传。
    public static func normalize(
        _ stroke: KeyStroke,
        hasComposition: Bool,
        hasCandidates: Bool,
        nowMs: UInt64,
        tabBoundToCandidatePage: Bool = true
    ) -> SemanticEvent {
        // 1) 导航键优先于 handedBack 门处理。
        //    真实 AppKit 的 ↑/↓/←/→/PageUp/PageDown 常携带 `.function`（Fn 组）标志；
        //    若先走含 `.function` 的 handedBack 门，导航会被整体吞成 passthrough，
        //    候选高亮/翻页在真实键盘上直接失效（review C1）。因此这里先判导航键：
        //    仅当修饰键 ⊆ {`.function`, `.numericPad`} 时映射，其余真实修饰一律交还。
        //
        //    keyboard v2（覆盖旧 spec）：
        //    - ←/→ 承接原先 ↑/↓ 的「上一下一个候选」语义（`.moveSelection(∓1)`）；
        //    - ↑/↓ 在有候选时表达面板「收起/展开」（`.candidateCollapse` /
        //      `.candidateExpand`），横/竖排的具体状态由 `InputController` 处理，
        //      归一化器只给固定事件；无候选时回退为旧的 `moveSelection`；
        //    - PageUp/PageDown 维持 `movePage`。
        if let navigation = Self.navigationAction(for: stroke.keyCode) {
            guard navigationModifierAllowlist.isSuperset(of: stroke.modifiers) else {
                return .passthrough
            }
            switch navigation {
            case .selectPrevious:
                return .moveSelection(delta: -1, nowMs: nowMs)
            case .selectNext:
                return .moveSelection(delta: 1, nowMs: nowMs)
            case .vertical(let delta):
                if hasCandidates {
                    return delta < 0 ? .candidateCollapse : .candidateExpand
                }
                return .moveSelection(delta: delta, nowMs: nowMs)
            case .page(let delta):
                return .movePage(delta: delta, nowMs: nowMs)
            }
        }

        // 2) Cmd / Ctrl / Option / Fn（含组合）一律交还应用；Fn+Backspace、Fn+可打印字符
        //    也在此交还（导航键已在第 1 步放行）。
        if !stroke.modifiers.isDisjoint(with: handedBackModifiers) {
            return .passthrough
        }

        // 3) 无修饰功能键。
        //
        // 空组合口径（与 Delete 同理）：引擎对空组合的 Enter / Space / Escape 都是
        // no-op（不提交任何文本），但 FFI 的 `handle_key` 无条件推进 generation
        // （core/crates/ffi/src/host.rs），宿主会因此把按键误判为「已消费」而吞掉。
        // 空组合时这几个键必须交还客户端：有组合才归引擎。
        //
        // 口径与 qingjian 一致：`apps/macos/src/imk/controller/command.rs` 在
        // `!composing` 时对 insertNewline / insertSpace / cancelOperation 一律
        // `return false`（按键交还应用）。AI 浮层（L2 补充候选 / L2.B 置换投影）
        // 生产上必然骑在活的组合上，因此不构成例外。
        switch stroke.keyCode {
        case KeyCode.escape:
            // 空组合时 Esc 属于客户端（取消应用内对话框 / 撤销等）。
            return hasComposition ? .escape(nowMs: nowMs) : .passthrough
        case KeyCode.returnKey, KeyCode.keypadEnter:
            // 空组合时回车属于客户端：宿主必须插入换行。
            return hasComposition ? .enter(nowMs: nowMs) : .passthrough
        case KeyCode.delete:
            // 空组合必须交给客户端执行删除，不能用 FFI 的 generation 判断消费。
            return hasComposition ? .backspace(nowMs: nowMs) : .passthrough
        case KeyCode.space:
            // Shift+Space 交还应用；其余空格进 Rust。
            // 空组合时空格属于客户端输入（引擎无候选时 `current_selection()` 返回 None，
            // 但 FFI 仍推进 generation → 会吞键）。
            if stroke.modifiers.contains(.shift) { return .passthrough }
            return hasComposition ? .space(nowMs: nowMs) : .passthrough
        default:
            break
        }

        // 3.5) 候选窗私有快捷键（spec §5 / keyboard v2）。
        //      Tab = 下一个候选、Shift+Tab = 上一个候选（复用既有 `moveSelection` 路径，
        //      不选择、不提交）；`[` = 展开面板，`]` = 收起面板，只在有**候选**时生效
        //      （keyCode 优先于 chars）。
        //
        //      修饰策略：Cmd/Ctrl/Option/Fn 已在第 2 步交还；Tab **仅允许 Shift**
        //      （Shift+Tab 是「上一个候选」），CapsLock 等其它修饰一律交还。
        //
        //      `[` / `]` 按 keyCode 优先，但**仅限无 Shift**：无修饰时是面板
        //      快捷键（expand/collapse）；Shift 产生 `{`/`}` 是真实上符号，按用户
        //      规范属于标点输入（中文模式 → 全角 ｛/｝），必须交给第 6 步字符路径。
        //      Cmd/Ctrl/Option/Fn 仍早期交还（第 2 步），无候选必须 passthrough。
        //
        //      `[` / `]` 必须在此先于第 6 步 Char 处理：它们是可打印 ASCII，若无候选
        //      时落到 Char 会被误送入 Rust 组成路径；按 Task 2 「无候选交还」返回
        //      passthrough，故 `[` / `]` 永不作为普通字符进入 Rust。
        //      方向无关：本函数不接收布局方向，横/竖排取舍交给面板。
        switch stroke.keyCode {
        case KeyCode.tab:
            // Tab 二路分流（keyboard v2）：
            //   1) 有 composition + Tab 绑定候选 → .moveSelection(±1)：
            //      Tab 下一个候选、Shift+Tab 上一个候选（不选择、不提交、不上屏）。
            //   2) 无 composition / 未绑定 → .passthrough（「否则透传 Tab，不能吞键」）。
            // 旧的 association 接受分支已删除：L2 只追加候选，联想没有独立的
            // Tab 上屏通道，Tab 永不吃键去提交文本。
            // 修饰策略：**只有 Shift 允许**（Shift+Tab = 上一个候选）；Cmd/Ctrl/Option/Fn
            // 已在第 2 步交还，CapsLock / numericPad 等在此一律透传。
            guard stroke.modifiers.subtracting([.shift]).isEmpty else { return .passthrough }
            guard hasComposition, tabBoundToCandidatePage else { return .passthrough }
            return .moveSelection(
                delta: stroke.modifiers.contains(.shift) ? -1 : 1,
                nowMs: nowMs
            )
        case KeyCode.leftBracket, KeyCode.rightBracket:
            // 有候选时 keyCode 优先，`[` = 展开候选面板，`]` = 收起（与旧 spec 相反）。
            // 但**只有无 Shift** 才是面板快捷键：Shift+[ / Shift+] 产生 `{` / `}`，
            // 那是用户要输入的标点（中文模式下方全角 ｛/｝），必须继续走到第 6 步
            // 字符路径，不得抢占面板展开/收起。
            guard hasCandidates else { return .passthrough }
            guard !stroke.modifiers.contains(.shift) else { break }
            return stroke.keyCode == KeyCode.leftBracket
                ? .candidateExpand
                : .candidateCollapse
        default:
            break
        }

        // 4) 数字键（无修饰）→ 宿主私有 `candidateSlot(slot:)`，由横排协调器消费。
        //    有组成时映射为候选选择；无组成时继续到第 6 步作为普通字符输入。
        //    但 Shift / CapsLock 参与时数字是可打印字符（`!`/`@`…、CapsLock 的数字），
        //    按 §6.2「Shift/CapsLock 可打印字符一律交还」必须 passthrough，不得映射为 slot。
        //    `.function` / `.numericPad` 已在第 2 步/第 3 步之外保留：它们不是用户意图修饰，
        //    不参与 textModifiers 判定，故仅带这两者的无修饰数字仍映射为 slot。
        //    横竖排都由实际可见快照派生选择 payload；归一化器不接收布局方向。
        //    keyboard v2：当事件带来**真实上符号**（`characters` 与
        //    `charactersIgnoringModifiers` 不同，如 Shift+1 → `!`）时，用户意图是输入
        //    符号而不是选槽位，因此跳过 slot 映射，交给第 6 步 `.char`（宽度转换由
        //    controller 后续处理）。
        if hasComposition, !Self.hasShiftedTextSymbol(stroke),
           let index = KeyCode.candidateIndex(for: stroke.keyCode) {
            guard stroke.modifiers.isDisjoint(with: textModifiers) else { return .passthrough }
            return .candidateSlot(slot: UInt8(index), nowMs: nowMs)
        }

        // 5) `-` / `=` 在有候选时映射为 `candidateRow(delta:)` 私有行动作，由协调器
        //    在横排下推到下一/上一行首；竖排由控制器转回旧 movePage。归一化器不
        //    接收布局方向。
        //    仅在**有组成**时生效：无组成时继续到第 6 步作为普通字符输入
        //    （与 HEAD 一致：用户可直接输入 `-` / `=`）。
        //    Shift / CapsLock 参与的 `_`/`+` 是可打印字符，一律交还。
        if hasComposition, !Self.hasShiftedTextSymbol(stroke),
           stroke.keyCode == KeyCode.minus || stroke.keyCode == KeyCode.equal {
            guard stroke.modifiers.isDisjoint(with: textModifiers) else { return .passthrough }
            return .candidateRow(
                delta: stroke.keyCode == KeyCode.minus ? -1 : 1,
                nowMs: nowMs
            )
        }

        // 6) 可打印 ASCII 字符 → Char。
        //    接受所有可打印 ASCII（0x21-0x7E），**包括 Shift / CapsLock 参与的字符**：
        //    Shift/CapsLock 是用户临时输入英文 / 符号的意图（`A`、`<`、`:`、`?` …），
        //    必须原样送入 Track A，而不是交还目标应用（交还即丢失临时符号输入）。
        //    Cmd/Ctrl/Option/Fn 已在第 2 步交还；`.function` / `.numericPad` 不是
        //    用户意图修饰键。
        //    无论是否有组成，普通可打印字符都进入 Track A（初始输入时 hasComposition = false）。
        //    keyboard v2：优先用真实 `characters`（Shift+a→`A`、Shift+1→`!`、非 US
        //    布局），无真实字符时回退 `charactersIgnoringModifiers`。
        if let characters = stroke.characters ?? stroke.charactersIgnoringModifiers,
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           scalar.isASCII,
           (0x21...0x7E).contains(scalar.value) {
            return .char(UInt8(scalar.value), nowMs: nowMs)
        }

        // 7) 其余（含 Shift/CapsLock 字符、非 ASCII、未知键）交还应用。
        return .passthrough
    }

    /// 导航键的语义动作；非导航键返回 `nil`。
    private enum NavigationAction {
        /// ←：上一个候选。
        case selectPrevious
        /// →：下一个候选。
        case selectNext
        /// ↑/↓：有候选时为面板收起/展开，无候选时回退为高亮移动。
        case vertical(Int16)
        /// PageUp/PageDown。
        case page(Int16)
    }

    /// 导航键 → 语义动作（keyboard v2：←/→ 承担旧 ↑/↓ 的上一下语义）。
    private static func navigationAction(for keyCode: UInt16) -> NavigationAction? {
        switch keyCode {
        case KeyCode.left: return .selectPrevious
        case KeyCode.right: return .selectNext
        case KeyCode.up: return .vertical(-1)
        case KeyCode.down: return .vertical(1)
        case KeyCode.pageUp: return .page(-1)
        case KeyCode.pageDown: return .page(1)
        default: return nil
        }
    }

    /// 事件是否产生了「真实上符号」：`characters` 与忽略修饰后的字符不同。
    ///
    /// 只有这种情况下，Shift/CapsLock 的数字键与 `-`/`=` 才确定是符号输入
    /// （`!`、`_`、`+` …），不能当作候选槽位 / 翻行快捷键消费。
    private static func hasShiftedTextSymbol(_ stroke: KeyStroke) -> Bool {
        guard let typed = stroke.characters, !typed.isEmpty,
              let plain = stroke.charactersIgnoringModifiers else { return false }
        return typed != plain
    }
}

/// 归一化使用的虚拟键码（US 布局 / ANSI）。
private enum KeyCode {
    static let space: UInt16 = 49
    static let returnKey: UInt16 = 36
    static let keypadEnter: UInt16 = 76
    static let escape: UInt16 = 53
    static let delete: UInt16 = 51
    static let up: UInt16 = 126
    static let down: UInt16 = 125
    static let left: UInt16 = 123
    static let right: UInt16 = 124
    static let pageUp: UInt16 = 116
    static let pageDown: UInt16 = 121
    static let minus: UInt16 = 27
    static let equal: UInt16 = 24
    static let tab: UInt16 = 48
    static let leftBracket: UInt16 = 33
    static let rightBracket: UInt16 = 30

    /// 数字键 `1`...`9`，索引即候选序号 0...8。
    private static let candidateKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    static func candidateIndex(for keyCode: UInt16) -> Int? {
        candidateKeys.firstIndex(of: keyCode)
    }
}
