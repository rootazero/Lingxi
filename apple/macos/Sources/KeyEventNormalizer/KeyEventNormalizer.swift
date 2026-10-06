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

    /// AppKit 适配：从 `NSEvent` 抽取 ``KeyStroke`` 后走纯决策核心。
    public static func normalize(
        _ event: NSEvent,
        hasComposition: Bool,
        nowMs: UInt64
    ) -> SemanticEvent {
        let stroke = KeyStroke(
            keyCode: event.keyCode,
            modifiers: KeyModifiers(event.modifierFlags),
            charactersIgnoringModifiers: event.charactersIgnoringModifiers
        )
        return normalize(stroke, hasComposition: hasComposition, nowMs: nowMs)
    }

    /// 纯决策核心。
    ///
    /// - Parameter hasComposition: 当前会话是否存在 marked text / 候选。
    ///   数字与 `-`/`=` 只在有组成时才映射为 `Select`/`MovePage`；
    ///   越界与否由 Rust 判定，宿主的「未消费则交还」规则见 §6.3。
    public static func normalize(
        _ stroke: KeyStroke,
        hasComposition: Bool,
        nowMs: UInt64
    ) -> SemanticEvent {
        // 1) Cmd / Ctrl / Option / Fn（含组合）一律交还应用。
        if !stroke.modifiers.isDisjoint(with: handedBackModifiers) {
            return .passthrough
        }

        // 2) 无修饰功能键。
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
        case KeyCode.up:
            return .moveSelection(delta: -1, nowMs: nowMs)
        case KeyCode.down:
            return .moveSelection(delta: 1, nowMs: nowMs)
        case KeyCode.pageUp:
            return .movePage(delta: -1, nowMs: nowMs)
        case KeyCode.pageDown:
            return .movePage(delta: 1, nowMs: nowMs)
        default:
            break
        }

        // 3) 数字只作为候选选择；无组成时交还（数字不参与拼音输入）。
        if let index = KeyCode.candidateIndex(for: stroke.keyCode) {
            return hasComposition ? .select(index: UInt32(index), nowMs: nowMs) : .passthrough
        }

        // 4) `-` / `=` 只在有候选时翻页；无组成时交还。
        if stroke.keyCode == KeyCode.minus || stroke.keyCode == KeyCode.equal {
            guard hasComposition else { return .passthrough }
            return .movePage(delta: stroke.keyCode == KeyCode.minus ? -1 : 1, nowMs: nowMs)
        }

        // 5) 无 Shift/CapsLock 的可打印 ASCII 字符 → Char。
        if stroke.modifiers.isDisjoint(with: textModifiers),
           let characters = stroke.charactersIgnoringModifiers,
           characters.count == 1,
           let scalar = characters.unicodeScalars.first,
           scalar.isASCII,
           (0x21...0x7E).contains(scalar.value) {
            return .char(UInt8(scalar.value), nowMs: nowMs)
        }

        // 6) 其余（含 Shift/CapsLock 字符、非 ASCII、未知键）交还应用。
        return .passthrough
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

    /// 数字键 `1`...`9`，索引即候选序号 0...8。
    private static let candidateKeys: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    static func candidateIndex(for keyCode: UInt16) -> Int? {
        candidateKeys.firstIndex(of: keyCode)
    }
}
