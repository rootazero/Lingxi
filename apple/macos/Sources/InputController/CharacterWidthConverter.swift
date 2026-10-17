import Foundation

/// 全角/半角字符转换
public enum CharacterWidthConverter {
    
    /// 全角 → 半角转换映射表
    /// 全角字符范围：U+FF01-FF5E（对应 ASCII 0x21-0x7E）
    /// 转换公式：全角码位 - 0xFEE0 = 半角码位
    public static func toHalfwidth(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let value = scalar.value
            // 全角空格 (U+3000) → 半角空格 (U+0020)
            if value == 0x3000 {
                result.append("\u{0020}")
            }
            // 全角字符 (U+FF01-FF5E) → 半角 (U+0021-007E)
            else if (0xFF01...0xFF5E).contains(value) {
                let halfwidth = value - 0xFEE0
                result.append(String(UnicodeScalar(halfwidth)!))
            }
            // 已经是半角或其他字符，保持不变
            else {
                result.append(String(scalar))
            }
        }
        return result
    }
    
    /// 半角 → 全角转换
    public static func toFullwidth(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            let value = scalar.value
            // 半角空格 (U+0020) → 全角空格 (U+3000)
            if value == 0x0020 {
                result.append("\u{3000}")
            }
            // 半角字符 (U+0021-007E) → 全角 (U+FF01-FF5E)
            else if (0x0021...0x007E).contains(value) {
                let fullwidth = value + 0xFEE0
                result.append(String(UnicodeScalar(fullwidth)!))
            }
            // 已经是全角或其他字符，保持不变
            else {
                result.append(String(scalar))
            }
        }
        return result
    }
}
