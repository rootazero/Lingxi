import Foundation

/// 全角/半角字符转换
public enum CharacterWidthConverter {

    /// 显式标点映射：ASCII 标点 → 全角标点。
    ///
    /// 这是标点宽度的**唯一事实源**（P4）：只有本表内的字符参与转换。
    /// 字母、数字、空格以及中文专有标点（`、` `“` `”` `‘` `’`）永不转换，
    /// 因此对整串文本调用也不会破坏拼音/英文/数字输入。
    public static let asciiPunctuationToFullwidth: [Character: Character] = [
        ",": "，",
        ".": "。",
        "!": "！",
        "?": "？",
        ";": "；",
        ":": "：",
        "(": "（",
        ")": "）",
        "[": "［",
        "]": "］",
        "{": "｛",
        "}": "｝"
    ]

    /// 全角标点 → ASCII 标点的反向映射（由 ``asciiPunctuationToFullwidth`` 派生，避免两份表漂移）。
    private static let fullwidthPunctuationToAscii: [Character: Character] =
        Dictionary(uniqueKeysWithValues: asciiPunctuationToFullwidth.map { ($1, $0) })

    /// 该字符是否属于标点宽度映射（ASCII 侧或全角侧）。
    ///
    /// 宿主用它判定「这个 event 字符是标点」，从而走独立上屏路径，
    /// 不把标点交给 Rust 的单字节拼音接口。
    public static func isConvertiblePunctuation(_ character: Character) -> Bool {
        asciiPunctuationToFullwidth[character] != nil
            || fullwidthPunctuationToAscii[character] != nil
    }

    /// 按标点模式转换文本中的显式映射标点。
    ///
    /// - `fullwidth`：只把 ASCII 标点转成全角标点。
    /// - `halfwidth`：只把对应的全角标点转成 ASCII 标点。
    ///
    /// 非映射字符（字母、数字、空格、中文专有标点等）原样保留。
    public static func punctuation(_ text: String, mode: PunctuationMode) -> String {
        let map = mode == .fullwidth ? asciiPunctuationToFullwidth : fullwidthPunctuationToAscii
        return String(text.map { map[$0] ?? $0 })
    }

    /// 全角 → 半角转换映射表
    /// 全角字符范围：U+FF01-FF5E（对应 ASCII 0x21-0x7E）
    /// 转换公式：全角码位 - 0xFEE0 = 半角码位
    ///
    /// - Important: 这是**整串**宽度转换，会一并转换字母/数字。输入路径禁止用它
    ///   处理用户键入的完整字符串（P4：英文 `handle` 只能用 ``punctuation(_:mode:)``）。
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
    ///
    /// - Important: 同 ``toHalfwidth(_:)``，这是整串转换，不得用于输入路径的整串上屏。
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
