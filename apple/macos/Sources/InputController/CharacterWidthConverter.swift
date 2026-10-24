import Foundation
import HostSupport

/// 全角/半角字符转换
public enum CharacterWidthConverter {

    /// 显式标点映射：ASCII 标点 → 全角标点。
    ///
    /// 这是标点宽度的**唯一事实源**（P4）：只有本表内的字符参与转换。
    /// 字母、数字、空格以及已有中文专有标点（`、` `“` `”` `‘` `’`）永不转换，
    /// 因此对整串文本调用也不会破坏拼音/英文/数字输入。
    /// 【2026-10-20 扩充】除了中文常用标点，显式映射表还覆盖 US 布局上
    /// **Shift + 数字/符号键位**真实产出的 ASCII 符号（`@#$%^&*_+|~<>-=/\\`），
    /// 使中文全角模式下这些键位按全角映射上屏，而不是被送给只接受 `a-z` 的 Rust 组成接口。
    ///
    /// 刻意**不**收录 `"` / `'`：引号需要跨按键配对（智能引号），
    /// 本转换器是无状态码位映射，收录后会产出孤立的全角/弯引号，反而破坏配对。
    /// 成对引号与「数字后 `.` 保持半角」由 ``PunctuationTransformer`` 负责。
    /// 同样不收录 `` ` ``（反引号）：它不是宽度的全/半角变体，
    /// 中文状态下的产出是间隔号 `·`（见 ``PunctuationTransformer``）。
    /// 数字与字母不在此表内，永不被宽度转换。
    ///
    /// 【2026-10-21 修正】括号按中文输入法的实际约定映射：
    /// `[` `]` → `【】`、`{` `}` → `「」`、`<` `>` → `《》`。
    /// 旧值 `［］` `｛｝` `＜＞` 既不是中文标点也不是系统拼音的行为，
    /// 且 `[`/`]` 此前被输入路径硬性排除，普通用户根本打不出方括号。
    public static let asciiPunctuationToFullwidth: [Character: Character] = [
        ",": "，",
        ".": "。",
        "!": "！",
        "?": "？",
        ";": "；",
        ":": "：",
        "(": "（",
        ")": "）",
        "[": "【",
        "]": "】",
        "{": "「",
        "}": "」",
        // Shift + 数字/符号键位（US 布局）的 ASCII 产出。
        "@": "＠",
        "#": "＃",
        "$": "￥",
        "%": "％",
        "^": "＾",
        "&": "＆",
        "*": "＊",
        "_": "＿",
        "+": "＋",
        "|": "｜",
        "~": "～",
        "<": "《",
        ">": "》",
        "-": "－",
        "=": "＝",
        "/": "／",
        "\\": "、"
    ]

    /// 全角标点 → ASCII 标点的反向映射（从输入表派生；已有中文顿号不反转为反斜杠）。
    /// 用循环构造而不是 `Dictionary(uniqueKeysWithValues:)`：后者在值重复时会**直接崩溃**
    /// （静态初始化阶段，Release 也一样）。这里退化为后写覆盖 + 断言，
    /// 并配合单测断言「值唯一 + 往返可逆」，把未来改表引入的重复变成测试失败而不是偶发崩溃。
    private static let fullwidthPunctuationToAscii: [Character: Character] = {
        var reverse: [Character: Character] = [:]
        reverse.reserveCapacity(asciiPunctuationToFullwidth.count)
        for (ascii, fullwidth) in asciiPunctuationToFullwidth {
            reverse[fullwidth] = ascii
        }
        assert(reverse.count == asciiPunctuationToFullwidth.count,
               "asciiPunctuationToFullwidth 的值必须唯一，否则反向映射会丢字符")
        // `\\` → `、` 是中文输入语义，不是可逆的字符宽度变换。
        reverse.removeValue(forKey: "、")
        return reverse
    }()

    /// 用户指定的键盘符号始终以 ASCII 半角输出，不受中英文状态或标点宽度设置影响。
    ///
    /// 这些字符仍需走宿主标点路径，避免进入只接受拼音字符的 Rust 组成接口；这里只改变
    /// 最终上屏形式。候选组合中的 `-` 仍由候选导航快捷键优先处理。
    public static let asciiKeyboardPunctuation: Set<Character> = Set("@#%^&*-")

    public static func isAsciiKeyboardPunctuation(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { asciiKeyboardPunctuation.contains($0) }
    }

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

    /// 结构化 ASCII 感知的标点转换（v2）。
    ///
    /// 当当前连续 ASCII token（URL / email / IP / date / time / 数字 / 路径）已经形成结构，
    /// 或本字符正好是结构边界（首个 `:` `@` `,` `.` `-` `/` 等）时，返回**原文**
    /// （半角直通）；否则退回 ``punctuation(_:mode:)``。
    ///
    /// 只做「保持半角」这一件事：不改变其余字符、不回改已上屏内容、不落盘。
    public static func smartPunctuation(_ text: String, mode: PunctuationMode,
                                        token: String, smartEnabled: Bool) -> String {
        guard smartEnabled, mode == .fullwidth else {
            return punctuation(text, mode: mode)
        }
        let structured = AsciiStructureContext.isStructural(token)
            || AsciiStructureContext.isEmailAtBoundary(token)
            || AsciiStructureContext.isStructureBoundary(token)
        return structured ? text : punctuation(text, mode: mode)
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
