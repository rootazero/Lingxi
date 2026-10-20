import Foundation

/// 归一化输入：从平台事件中抽出的最小信息。
///
/// `charactersIgnoringModifiers` 对应 `NSEvent.charactersIgnoringModifiers`；
/// 纯决策核心只依赖这个值类型，不依赖 AppKit。
public struct KeyStroke: Equatable, Sendable {
    /// 虚拟键码（`NSEvent.keyCode`）。
    public var keyCode: UInt16
    /// 已归一的修饰键集合。
    public var modifiers: KeyModifiers
    /// 忽略（除 Shift 外的）修饰键后产生的字符；非字符键为 `nil`。
    public var charactersIgnoringModifiers: String?

    /// 真实字符（`NSEvent.characters`）：已叠加 Shift / CapsLock / 当前键盘布局。
    ///
    /// 可打印字符优先用它，才能保留 `Shift+a → A`、`Shift+1 → !`、`Shift+- → _`
    /// 以及非 US 布局下的真实键位；为 `nil`（旧调用点 / 纯单测）时回退到
    /// ``charactersIgnoringModifiers``。
    public var characters: String?

    public init(
        keyCode: UInt16,
        modifiers: KeyModifiers,
        charactersIgnoringModifiers: String?,
        characters: String? = nil
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.characters = characters
    }
}
