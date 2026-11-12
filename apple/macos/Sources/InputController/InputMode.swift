import Foundation

/// 普通中文、直接英文和独立翻译草稿模式。
public enum InputMode: Equatable, Sendable {
    case chinese
    case english
    case translation

    mutating func toggle(translation: Bool = false) {
        self = self == .chinese ? (translation ? .translation : .english) : .chinese
    }
}

/// 标点模式：全角/半角。
///
/// 中文模式和英文模式各有一份独立的标点设置。`rawValue` 是对外契约：
/// 它作为 `LingxiConfiguration` 中 `chinesePunctuationMode` /
/// `englishPunctuationMode` 的存储值，必须保持稳定。
public enum PunctuationMode: String, Codable, CaseIterable, Sendable {
    case fullwidth  // 全角
    case halfwidth  // 半角

    public var displayName: String {
        switch self {
        case .fullwidth: return "全角"
        case .halfwidth: return "半角"
        }
    }

    /// 切换到另一种模式
    mutating func toggle() {
        self = (self == .fullwidth) ? .halfwidth : .fullwidth
    }
}

/// 中英文切换快捷键配置
public enum InputModeSwitchKey: String, Codable, CaseIterable, Sendable {
    case shift      // 单按 Shift（默认）
    case control    // 单按 Control
    case capsLock   // 短按 CapsLock（可能与系统冲突）
    case disabled   // 禁用快捷键切换

    public var displayName: String {
        switch self {
        case .shift: return "单按 Shift"
        case .control: return "单按 Control"
        case .capsLock: return "短按 CapsLock"
        case .disabled: return "禁用"
        }
    }

    public static let `default`: InputModeSwitchKey = .shift
}
