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

    public init(keyCode: UInt16, modifiers: KeyModifiers, charactersIgnoringModifiers: String?) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
    }
}
