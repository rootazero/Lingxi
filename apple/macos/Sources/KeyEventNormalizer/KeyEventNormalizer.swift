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
        hasValidAssociation: Bool = false,
        tabBoundToCandidatePage: Bool = true
    ) -> SemanticEvent {
        let stroke = KeyStroke(
            keyCode: event.keyCode,
            modifiers: KeyModifiers(event.modifierFlags),
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        )
        return normalize(stroke, hasComposition: hasComposition, hasCandidates: hasCandidates,
                          nowMs: nowMs, hasValidAssociation: hasValidAssociation,
                          tabBoundToCandidatePage: tabBoundToCandidatePage)
    }

    /// 纯决策核心。
    ///
    /// - Parameter hasComposition: 当前会话是否存在 marked text / 候选。
    ///   数字与 `-`/`=` 只在有组成时才映射为 `Select`/`MovePage`；
    ///   越界与否由 Rust 判定，宿主的「未消费则交还」规则见 §6.3。
    /// - Parameter hasCandidates: 当前会话是否存在非空候选列表。
    ///   `[`/`]` 只在有候选时才映射为 `candidateCollapse`/`candidateExpand`；
    ///   无候选时必须交还，不得进入 Rust 组成路径（Task 2）。
    /// - Parameter hasValidAssociation: 当前面板是否存在有效联想（spec §10.0 / plan Task 4 第 3 条）。
    ///   仅影响 Tab 分支：有有效联想时 Tab → `.associationAccept`；否则走原 fallback。
    ///   数字 / Space / Enter / 鼠标 / 翻页**绝不**走联想路径（plan Task 4 第 3 条硬约束）。
    /// - Parameter tabBoundToCandidatePage: 宿主/设置是否把 Tab 绑定到候选翻页。
    ///   缺省 `true`（保留旧行为：Tab 推进高亮）；为 `false` 时 Tab 直接 passthrough，
    ///   **绝不**吞键。`hasValidAssociation == true` 时本参数被屏蔽（联想优先）。
    public static func normalize(
        _ stroke: KeyStroke,
        hasComposition: Bool,
        hasCandidates: Bool,
        nowMs: UInt64,
        hasValidAssociation: Bool = false,
        tabBoundToCandidatePage: Bool = true
    ) -> SemanticEvent {
        // 1) 导航键优先于 handedBack 门处理。
        //    真实 AppKit 的 ↑/↓/PageUp/PageDown 常携带 `.function`（Fn 组）标志；
        //    若先走含 `.function` 的 handedBack 门，导航会被整体吞成 passthrough，
        //    候选高亮/翻页在真实键盘上直接失效（review C1）。因此这里先判导航键：
        //    仅当修饰键 ⊆ {`.function`, `.numericPad`} 时映射，其余真实修饰一律交还。
        if let navigation = Self.navigationDelta(for: stroke.keyCode) {
            guard navigationModifierAllowlist.isSuperset(of: stroke.modifiers) else {
                return .passthrough
            }
            return navigation.isSelection
                ? .moveSelection(delta: navigation.delta, nowMs: nowMs)
                : .movePage(delta: navigation.delta, nowMs: nowMs)
        }

        // 2) Cmd / Ctrl / Option / Fn（含组合）一律交还应用；Fn+Backspace、Fn+可打印字符
        //    也在此交还（导航键已在第 1 步放行）。
        if !stroke.modifiers.isDisjoint(with: handedBackModifiers) {
            return .passthrough
        }

        // 3) 无修饰功能键。
        switch stroke.keyCode {
        case KeyCode.escape:
            return .escape(nowMs: nowMs)
        case KeyCode.returnKey, KeyCode.keypadEnter:
            return .enter(nowMs: nowMs)
        case KeyCode.delete:
            return .backspace(nowMs: nowMs)
        case KeyCode.space:
            // Shift+Space 交还应用；其余空格进 Rust。
            return stroke.modifiers.contains(.shift) ? .passthrough : .space(nowMs: nowMs)
        default:
            break
        }

        // 3.5) 候选窗私有快捷键（spec §5 / Task 2）。
        //      Tab 只移动高亮（复用既有 `moveSelection` 路径，不选择、不提交）；
        //      `[` / `]` 只在有**候选**时收起/展开面板（Task 2：keyCode 优先于 chars）。
        //
        //      修饰策略：Cmd/Ctrl/Option/Fn 已在第 2 步交还；Tab 要求**严格无修饰**
        //      （Shift+Tab 即交还，不得移动高亮）。
        //
        //      `[` / `]` 按 keyCode 优先：中文输入/全角标点状态下，Shift+[ / Shift+]
        //      产生全角【/】，但用户意图仍是候选窗快捷键而非输入全角标点。因此当有
        //      候选时，keyCode 33/30 优先映射 collapse/expand，即使带 Shift 或 CapsLock。
        //      Cmd/Ctrl/Option/Fn 仍早期交还（第 2 步），无候选必须 passthrough。
        //
        //      `[` / `]` 必须在此先于第 6 步 Char 处理：它们是可打印 ASCII，若无候选
        //      时落到 Char 会被误送入 Rust 组成路径；按 Task 2 「无候选交还」返回
        //      passthrough，故 `[` / `]` 永不作为普通字符进入 Rust。
        //      方向无关：本函数不接收布局方向，横/竖排取舍交给面板。
        switch stroke.keyCode {
        case KeyCode.tab:
            // Tab 三路分流（spec §10.0 / plan Task 4 第 3 条）：
            //   1) 有有效联想（hasValidAssociation）→ 联想优先，固定产生 .associationAccept；
            //      不再受 hasComposition / tabBoundToCandidatePage 影响，数字 / Space / Enter
            //      / 鼠标 / 翻页 / 普通导航**绝不**触发联想接受（plan Task 4 第 3 条）。
            //   2) 无联想 + 宿主/设置把 Tab 绑定候选翻页 + 有组成 → .moveSelection(delta:1)
            //      （保留旧行为；plan Task 4 强制三路 fallback 的「绑翻页」分支）。
            //   3) 无联想 + 未绑翻页 → .passthrough（plan Task 4「否则透传 Tab，不能吞键」）。
            // 严格无修饰：Shift+Tab / Cmd+Tab / Ctrl+Tab 一律 passthrough，不进联想。
            guard stroke.modifiers.isEmpty else { return .passthrough }
            if hasValidAssociation { return .associationAccept(nowMs: nowMs) }
            if hasComposition, tabBoundToCandidatePage {
                return .moveSelection(delta: 1, nowMs: nowMs)
            }
            return .passthrough
        case KeyCode.leftBracket, KeyCode.rightBracket:
            // 有候选时 keyCode 优先，支持全角【/】快捷键（Shift+[/]）。
            guard hasCandidates else { return .passthrough }
            return stroke.keyCode == KeyCode.leftBracket
                ? .candidateCollapse
                : .candidateExpand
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
        if hasComposition, let index = KeyCode.candidateIndex(for: stroke.keyCode) {
            guard stroke.modifiers.isDisjoint(with: textModifiers) else { return .passthrough }
            return .candidateSlot(slot: UInt8(index), nowMs: nowMs)
        }

        // 5) `-` / `=` 在有候选时映射为 `candidateRow(delta:)` 私有行动作，由协调器
        //    在横排下推到下一/上一行首；竖排由控制器转回旧 movePage。归一化器不
        //    接收布局方向，无组成时继续到第 6 步作为普通字符，Shift / CapsLock 参与的可打印
        //    `_`/`+` 一律交还（按 §6.2）。
        if hasComposition, (stroke.keyCode == KeyCode.minus || stroke.keyCode == KeyCode.equal) {
            guard stroke.modifiers.isDisjoint(with: textModifiers) else { return .passthrough }
            return .candidateRow(
                delta: stroke.keyCode == KeyCode.minus ? -1 : 1,
                nowMs: nowMs
            )
        }

        // 6) 可打印 ASCII 字符 → Char。
        //    接受所有可打印 ASCII（0x21-0x7E），包括带 Shift 产生的标点（!@#$% 等）。
        //    只排除 Cmd/Ctrl/Option/Fn（已在第 2 步交还）。
        //    无论是否有组成，普通可打印字符都进入 Track A（初始输入时 hasComposition = false）。
        if let characters = stroke.charactersIgnoringModifiers,
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           scalar.isASCII,
           (0x21...0x7E).contains(scalar.value) {
            return .char(UInt8(scalar.value), nowMs: nowMs)
        }

        // 7) 其余（含 Shift/CapsLock 字符、非 ASCII、未知键）交还应用。
        return .passthrough
    }

    /// 导航键 → (是否为候选高亮移动, 有符号增量)；非导航键返回 `nil`。
    private static func navigationDelta(
        for keyCode: UInt16
    ) -> (isSelection: Bool, delta: Int16)? {
        switch keyCode {
        case KeyCode.up: return (true, -1)
        case KeyCode.down: return (true, 1)
        case KeyCode.pageUp: return (false, -1)
        case KeyCode.pageDown: return (false, 1)
        default: return nil
        }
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
