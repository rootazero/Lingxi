import Foundation

/// 平台无关的修饰键集合，用于把归一化决策与 AppKit 解耦。
///
/// 只有 ``KeyEventNormalizer``（唯一做修饰键处理的模块，§6.1）会把
/// `NSEvent.ModifierFlags` 映射到这里；纯决策核心不 import AppKit，
/// 因此可以在任何平台上测试完整矩阵。
public struct KeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }

    public static let capsLock = KeyModifiers(rawValue: 1 << 0)
    public static let shift = KeyModifiers(rawValue: 1 << 1)
    public static let control = KeyModifiers(rawValue: 1 << 2)
    public static let option = KeyModifiers(rawValue: 1 << 3)
    public static let command = KeyModifiers(rawValue: 1 << 4)
    /// Fn（`NSEvent.ModifierFlags.function`）。
    public static let function = KeyModifiers(rawValue: 1 << 5)
    /// 数字键盘/方向键区域标志。方向键会带上它，但它不算「修饰键」。
    public static let numericPad = KeyModifiers(rawValue: 1 << 6)
}
