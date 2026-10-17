import Foundation

/// 输入模式：中文/英文。
///
/// - 中文模式：拼音输入，输出中文 + 全角标点（默认）
/// - 英文模式：直接输出英文字母 + 半角标点
public enum InputMode {
    case chinese
    case english
    
    /// 切换到另一种模式
    mutating func toggle() {
        self = (self == .chinese) ? .english : .chinese
    }
}

/// 标点模式：全角/半角。
///
/// 中文模式和英文模式各有一份独立的标点设置。
public enum PunctuationMode {
    case fullwidth  // 全角
    case halfwidth  // 半角
    
    /// 切换到另一种模式
    mutating func toggle() {
        self = (self == .fullwidth) ? .halfwidth : .fullwidth
    }
}
