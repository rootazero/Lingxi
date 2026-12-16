import Foundation
import HostSupport

/// 中文标点的**成对**与**上下文**状态层（P4 无状态映射之上的一层）。
///
/// 无状态码位映射在 ``CharacterWidthConverter`` 里（`，` `。` `【` `】` …）；
/// 本类型只处理两类**必须跨按键记忆**的行为，二者都无法用无状态映射表达：
///
/// 1. **成对引号**：`"` 第一次是 `“`，下一次是 `”`；`'` 同理产出 `‘` / `’`。
/// 2. **小数点**：紧跟 ASCII 数字的 `.` 保持半角 `.`，而不是 `。`（`3.14` 不能变 `3。14`）。
///
/// 设计边界（L1 独立）：
/// - 转换是**纯函数**（``convert(_:mode:)``）：只读自身状态，不读引擎、不读文档、
///   不读剪贴板、不进日志、不参与 AI；
/// - 状态**只**从「确实上屏的文本」推进（``didCommit(_:)``），因此
///   组合提交失败 / 客户端不可用 / 结构化 ASCII 直通等路径都不会让引号开关漂移；
/// - 不含任何 UI / AppKit / FFI 依赖，可脱离输入法单测。
public struct PunctuationTransformer: Equatable, Sendable {

    /// 已上屏一个**未闭合的左双引号** `“`：下一个 `"` 转为右引号 `”`。
    /// 与 ``convert(_:mode:)`` 的 `doubleQuoteOpen ? "”" : "“"` 一一对应。
    public private(set) var doubleQuoteOpen = false

    /// 已上屏一个**未闭合的左单引号** `‘`：下一个 `'` 转为右引号 `’`。
    /// 与 ``convert(_:mode:)`` 的 `singleQuoteOpen ? "’" : "‘"` 一一对应。
    public private(set) var singleQuoteOpen = false

    /// 上一个已上屏字符是 ASCII 数字：`.` 必须保持半角小数点。
    public private(set) var afterDigit = false
    private(set) var afterASCIILetter = false

    /// 需要成对判定的引号（不在 ``CharacterWidthConverter`` 的无状态表里）。
    public static let pairedQuotes: Set<Character> = ["\"", "'"]

    /// 反引号键（`` ` ``）在中文状态下产出的间隔号。
    ///
    /// 间隔号 `·` 是中文专有字符，**不是**全角/半角的宽度变体，
    /// 因此不进 ``CharacterWidthConverter`` 的宽度表（那里的反向映射是宽度语义）。
    /// 它也不需要跨按键记忆，所以不进成对引号集合，只在本转换器的全角分支里替换。
    ///
    /// 背景：反引号此前既不在宽度表也不在成对引号里 ⇒ 中文模式下它落到
    /// normalizer 的 `.char(0x60)`，而引擎的组成接口只收 `a-z` 与 `'`，
    /// 于是按键既不上屏也不提交（静默吞键），中文状态下根本打不出间隔号。
    public static let middleDotKey: Character = "`"

    /// 间隔号（中文状态下的反引号产出）。
    public static let middleDot: Character = "·"

    public init() {}

    /// 该字符是否由本类型成对处理。
    public static func isPairedQuote(_ character: Character) -> Bool {
        pairedQuotes.contains(character)
    }

    /// 该字符是否属于中文标点路径（无状态映射 ∪ 成对引号 ∪ 反引号）。
    ///
    /// 输入路径用它判定「这个 event 字符是标点」，从而走独立上屏路径，
    /// 不把标点交给只接受 `a-z` 的 Rust 组成接口。
    public static func isConvertible(_ character: Character) -> Bool {
        CharacterWidthConverter.isConvertiblePunctuation(character)
            || isPairedQuote(character)
            || character == middleDotKey
    }

    /// 整个字符串是否都由中文标点路径处理（空串返回 `false`）。
    public static func isConvertible(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy(isConvertible)
    }

    /// 按标点模式转换（**纯函数**：不改变自身状态）。
    ///
    /// - `fullwidth`：ASCII 标点 → 中文标点；成对引号按当前开关取左/右；
    ///   数字后的 `.` 保持半角；反引号键产出间隔号 `·`。
    /// - `halfwidth`：整串退回 ``CharacterWidthConverter/punctuation(_:mode:)`` ——
    ///   只把已知全角标点还原成 ASCII，引号与中文专有标点原样保留（既有契约），
    ///   反引号保持 ASCII（代码里的反引号仍打得出）。
    ///
    /// 逐字符推进（局部副本，不改 `self`）：一个 `NSEvent.characters` 里出现多个引号
    /// 或「数字 + 句号」时（部分输入法 / 手写笔 / 粘贴式事件会这样），仍然正确配对、
    /// 正确判定小数点，而不是整串共用一个开关。
    public func convert(_ text: String, mode: PunctuationMode) -> String {
        guard mode == .fullwidth else {
            return CharacterWidthConverter.punctuation(text, mode: .halfwidth)
        }
        var output = ""
        output.reserveCapacity(text.count)
        var nextDoubleQuoteIsClosing = doubleQuoteOpen
        var nextSingleQuoteIsClosing = singleQuoteOpen
        var previousWasDigit = afterDigit
        for character in text {
            let converted: Character
            switch character {
            case "\"":
                converted = nextDoubleQuoteIsClosing ? "”" : "“"
                nextDoubleQuoteIsClosing.toggle()
            case "'":
                converted = nextSingleQuoteIsClosing ? "’" : "‘"
                nextSingleQuoteIsClosing.toggle()
            case ".":
                // 数字后的小数点必须保持半角（`3.14`、`第1.5`）。
                converted = previousWasDigit ? "." : "。"
            case Self.middleDotKey:
                // 反引号键 → 间隔号（中文状态下的通用约定）。
                converted = Self.middleDot
            default:
                converted = CharacterWidthConverter.asciiPunctuationToFullwidth[character] ?? character
            }
            output.append(converted)
            // 与 ``didCommit(_:)`` 同一个派生规则：只有 ASCII 数字会打开小数点状态。
            previousWasDigit = converted.isASCII && converted.isNumber
        }
        return output
    }

    /// 记录「这些文本已经真正上屏」，推进引号配对与数字状态。
    ///
    /// **只有本层产出的弯引号（`“ ” ‘ ’`）能推进配对。** ASCII 直引号 `"` / `'`
    /// 不推进：它们只可能来自英文半角直通（`convert` 半角模式原样返回、英文模式直接
    /// 上屏），并不是本层配对的产物。若把它们算成「已开」，用户英文模式打一个 `"`
    /// 再切回中文全角时第一个引号会错成 `”`——那正是「半角引号污染配对」的缺陷。
    ///
    /// 英文全角模式仍由本层产出弯引号，配对照旧推进。
    ///
    /// - 上屏 `“` / `‘` → 下一个是右引号；上屏 `”` / `’` → 下一个重新是左引号；
    /// - 上屏末尾字符是 ASCII 数字 → `afterDigit = true`。
    ///
    /// 因此引擎候选（如 `“你好”`）、中文标点、直输数字都能让状态自动对齐，
    /// 不需要在每条上屏分支各写一遍。
    public mutating func didCommit(_ text: String) {
        for character in text {
            switch character {
            case "“": doubleQuoteOpen = true
            case "”": doubleQuoteOpen = false
            case "‘": singleQuoteOpen = true
            case "’": singleQuoteOpen = false
            default: break
            }
        }
        if let last = text.last {
            afterDigit = last.isASCII && last.isNumber
            afterASCIILetter = last.isASCII && last.isLetter
        }
    }

    /// 超过半角窗口后清除字母和数字上下文，保留引号配对。
    public mutating func expireAlphanumericContext() {
        afterASCIILetter = false
        afterDigit = false
    }

    /// 会话边界（activate / deactivate / 引擎复位）复位全部状态。
    public mutating func reset() {
        self = PunctuationTransformer()
    }
}
