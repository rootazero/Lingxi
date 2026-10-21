import Foundation

/// 结构化 ASCII 片段的分类结果（纯值，无 AppKit / 无 FFI）。
///
/// 只用于决定「这段连续 ASCII token 是否必须保持半角直通」，
/// 不表达任何语言模型判断，也不读宿主文档。
public enum AsciiStructureKind: String, Codable, Sendable, CaseIterable {
    /// 未识别出结构（普通拼音字母 / 普通英文单词）。
    case none
    /// URL：`http://` `https://` `ftp://` `file://` `mailto:` `www.`
    case url
    /// 邮箱：`name@example.com`
    case email
    /// IPv4：`192.168.0.1`
    case ipv4
    /// IPv6：`[::1]` `2001:db8::1`
    case ipv6
    /// 日期：`2026-10-20` `2026/10/20`
    case date
    /// 时间：`12:30` `12:30:45` `12:30:45.500`
    case time
    /// 数字：`1,234,567.89` `-3.14` `+7` `50%`
    case number
    /// 路径：`/usr/local` `~/x` `./a` `../b` `C:\Windows`
    case path
}

/// 纯值、有界、无时间窗的 ASCII 结构识别器。
///
/// 设计约束（与隐私/性能有关，必须保持）：
/// - **有界**：token 最多 ``maxTokenLength`` 个字符，超界即丢弃整个 token 并停止增长，
///   不存在无限增长的缓冲。
/// - **无时间窗**：不做计时、不做启发式衰减；只用「当前连续 token」的字符内容。
///   空白、中文/非 ASCII 上屏、提交、焦点切换都必须显式 ``reset()``。
/// - **只读已有输入**：不读宿主旧文档、不读剪贴板、不落盘、不进日志、不外发。
/// - **偏保守**：无法确定的结构返回 ``AsciiStructureKind/none``，
///   调用方按原有中文标点规则处理（宁可全角，不乱改）。
public enum AsciiStructureContext {

    /// token 上限：128 字符。超过即整段丢弃（保持 `none`）。
    public static let maxTokenLength = 128

    /// 识别连续 token 的结构。token 必须已经过 ``AsciiStructureTracker`` 的 ASCII 过滤；
    /// 这里仍对含空白 / 非 ASCII 的输入直接返回 `none`（防御式）。
    public static func classify(_ rawToken: String) -> AsciiStructureKind {
        guard !rawToken.isEmpty, rawToken.count <= maxTokenLength else { return .none }
        // 含空白或非 ASCII：不是「连续 ASCII token」，一律不结构。
        for scalar in rawToken.unicodeScalars {
            guard scalar.isASCII, scalar.value >= 0x21, scalar.value <= 0x7E else { return .none }
        }
        let token = rawToken
        let lower = token.lowercased()

        if isURLLike(lower) { return .url }
        if isPathLike(token) { return .path }
        // 时间先于 IPv6：`12:30:45` 由冒号连接的十六进制字符集也匹配 IPv6 形状，
        // 但「时:分[:秒]」是更具体、更常见的解释。
        if isTimeLike(token) { return .time }
        if isIPv6Like(lower) { return .ipv6 }
        if isEmailLike(token) { return .email }
        if isIPv4Like(token) { return .ipv4 }
        if isDateLike(token) { return .date }
        if isNumberLike(token) { return .number }
        return .none
    }

    /// 该 token 是否已构成需要保持半角直通的结构。
    public static func isStructural(_ token: String) -> Bool {
        classify(token) != .none
    }

    /// token 是否是「URL / 邮箱前缀」，用于在首个分隔符到达时判断
    /// 「先按原文提交原始组合，而不是提交中文候选」。
    ///
    /// 覆盖：`http` `https` `ftp` `file` `mailto` `www`（大小写不敏感）。
    /// 只对**完整前缀**成立：`h` `htt` 之类的部分前缀不算（否则单个英文字母就开始
    /// 改变输入行为）。
    public static func isURLLikePrefix(_ rawToken: String) -> Bool {
        let lower = rawToken.lowercased()
        return ["http", "https", "ftp", "file", "mailto", "www"].contains(lower)
    }

    /// 邮箱的「首个 `@` 出现」判定：需要本地部分非空且全为邮箱本地字符。
    /// 仅当 token 以 `@` 结尾（用户刚敲下 `@`）时返回 true。
    public static func isEmailAtBoundary(_ rawToken: String) -> Bool {
        guard rawToken.hasSuffix("@"), rawToken.count > 1 else { return false }
        let local = String(rawToken.dropLast())
        return local.allSatisfy { $0.isEmailLocalCharacter } && rawToken.count <= maxTokenLength
    }

    /// 该 token 是否可能是邮箱本地部分（`name` `first.last` `a_b+c`）。
    /// 只用于「`@` 之前的原文提交」判定，不用于整串分类。
    public static func isEmailLocalPart(_ rawToken: String) -> Bool {
        guard !rawToken.isEmpty, rawToken.count <= maxTokenLength else { return false }
        guard rawToken.allSatisfy({ $0.isEmailLocalCharacter }) else { return false }
        // 纯字母/数字/`.`/`_`/`%`/`+`/`-`，且不能以分隔符开头。
        guard let first = rawToken.first, first.isASCIIAlphanumeric || first == "_" else { return false }
        return rawToken.contains { $0.isASCIILetter }
    }

    /// 「结构正在形成」的边界判定：token 以单个分隔符结尾，去掉该分隔符后的前缀
    /// 已经是明确结构，或本身是数字 / 4 位年份 / URL 前缀。
    ///
    /// 例：`1000,`（千分位）、`-` 前面的 `123`、`2026-`（日期）、`https:`（scheme）。
    /// 无法确定时返回 false：调用方保持原有（中文全角）行为。
    public static func isStructureBoundary(_ rawToken: String) -> Bool {
        guard !rawToken.isEmpty, rawToken.count <= maxTokenLength else { return false }
        guard let last = rawToken.last, ",.-:/\\%@".contains(last) else { return false }
        // `/` 保留已有路径起点行为；反斜杠只有在明确路径中才直通，
        // 否则孤立 `\\` / 普通拼音后的 `\\` 会抢走中文顿号输入。
        if last == "/" { return true }
        if last == "\\" { return isPathLike(rawToken) }
        let body = String(rawToken.dropLast())
        guard !body.isEmpty else { return false }
        if last == ":", isURLLikePrefix(body) { return true }
        if last == "@", isEmailLocalPart(body) { return true }
        switch classify(body) {
        case .number, .date, .time, .url, .path, .ipv4, .ipv6, .email:
            return true
        case .none:
            // 4 位年份 + `-`：日期开头。
            if last == "-", body.count == 4, body.allSatisfy(\.isASCIIDigit) { return true }
            return false
        }
    }

    // MARK: - 各结构判定（保守）

    private static func isURLLike(_ lower: String) -> Bool {
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return true }
        if lower.hasPrefix("ftp://") || lower.hasPrefix("file://") { return true }
        if lower.hasPrefix("mailto:") { return true }
        if lower.hasPrefix("www.") { return true }
        return false
    }

    private static func isPathLike(_ token: String) -> Bool {
        if token.hasPrefix("/") || token.hasPrefix("~/") { return true }
        if token.hasPrefix("./") || token.hasPrefix("../") { return true }
        if token.hasPrefix("\\\\") { return true }
        // Windows 盘符：`C:\...` / `C:/...`
        let chars = Array(token)
        if chars.count >= 3, chars[0].isASCIILetter, chars[1] == ":",
           chars[2] == "\\" || chars[2] == "/" {
            return true
        }
        return false
    }

    private static func isIPv6Like(_ lower: String) -> Bool {
        let allowed = Set("0123456789abcdef:.")
        // 方括号形式只在**方括号内确实是 IPv6 字面量**时成立：内容非空、至少两个冒号
        // （`::1` 压缩形式也满足）、且只含十六进制数字 / `:` / `.`（IPv4 尾段）。
        // 裸 `[` / `]` / `[]` 与 `[12:30]`（时间/区间）都不是 IPv6，而是用户要输入的
        // 中文方括号 `【】`：结构判定抢走它们会让中文模式永远打不出括号。
        if lower.hasPrefix("[") || lower.hasSuffix("]") {
            guard lower.hasPrefix("["), lower.hasSuffix("]"), lower.count > 2 else { return false }
            let inner = lower.dropFirst().dropLast()
            return inner.filter({ $0 == ":" }).count >= 2 && inner.allSatisfy { allowed.contains($0) }
        }
        guard lower.filter({ $0 == ":" }).count >= 2 else { return false }
        return lower.allSatisfy { allowed.contains($0) } && lower.contains(":")
    }

    private static func isEmailLike(_ token: String) -> Bool {
        let parts = token.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, !domain.isEmpty else { return false }
        guard local.allSatisfy({ $0.isEmailLocalCharacter }) else { return false }
        guard domain.allSatisfy({ $0.isASCIIAlphanumeric || $0 == "." || $0 == "-" }) else { return false }
        if domain.contains(".") { return !domain.hasPrefix(".") && !domain.hasSuffix(".") }
        return domain.lowercased() == "localhost"
    }

    private static func isTimeLike(_ token: String) -> Bool {
        // `H:MM` / `HH:MM` / `HH:MM:SS` / `HH:MM:SS.mmm`
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return false }
        guard let hour = Int(parts[0]), parts[0].count <= 2, hour <= 23 else { return false }
        guard let minute = Int(parts[1]), parts[1].count == 2, minute <= 59 else { return false }
        if parts.count == 3 {
            let secondsPart = String(parts[2])
            let pieces = secondsPart.split(separator: ".", omittingEmptySubsequences: false)
            guard let second = Int(pieces[0]), pieces[0].count == 2, second <= 59 else { return false }
            if pieces.count == 2 {
                guard !pieces[1].isEmpty, pieces[1].allSatisfy(\.isASCIIDigit) else { return false }
            } else if pieces.count > 2 {
                return false
            }
        }
        return true
    }

    private static func isIPv4Like(_ token: String) -> Bool {
        let octets = token.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        for octet in octets {
            guard (1...3).contains(octet.count), octet.allSatisfy(\.isASCIIDigit),
                  let value = Int(octet), value <= 255 else { return false }
        }
        return true
    }

    private static func isDateLike(_ token: String) -> Bool {
        // 只认「年在前」的明确形式，避免与数字 / 小数 / IPv4 混淆。
        for separator in ["-", "/", "."] {
            let parts = token.split(separator: Character(separator), omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            guard parts[0].count == 4, parts[0].allSatisfy(\.isASCIIDigit) else { continue }
            guard (1...2).contains(parts[1].count), parts[1].allSatisfy(\.isASCIIDigit) else { continue }
            guard (1...2).contains(parts[2].count), parts[2].allSatisfy(\.isASCIIDigit) else { continue }
            if let month = Int(parts[1]), (1...12).contains(month),
               let day = Int(parts[2]), (1...31).contains(day) {
                return true
            }
        }
        return false
    }

    private static func isNumberLike(_ token: String) -> Bool {
        var body = token
        if let first = body.first, first == "+" || first == "-" {
            body.removeFirst()
        }
        if body.hasSuffix("%") { body.removeLast() }
        guard !body.isEmpty else { return false }
        // `1,234,567.89` / `1234.5` / `100`
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2 else { return false }
        if parts.count == 2 {
            guard !parts[1].isEmpty, parts[1].allSatisfy(\.isASCIIDigit) else { return false }
        }
        let integerPart = String(parts[0])
        guard !integerPart.isEmpty else { return false }
        let groups = integerPart.split(separator: ",", omittingEmptySubsequences: false)
        if groups.count == 1 {
            return groups[0].allSatisfy(\.isASCIIDigit)
        }
        // 千分位：首组 1-3 位，其余每组恰好 3 位。
        guard (1...3).contains(groups[0].count), groups[0].allSatisfy(\.isASCIIDigit) else { return false }
        for group in groups.dropFirst() {
            guard group.count == 3, group.allSatisfy(\.isASCIIDigit) else { return false }
        }
        return true
    }
}

/// 有界 token 累加器：喂入的是**已经决定上屏/正在输入的原始字符**，
/// 不含宿主旧文档内容。每次 ``feed(_:)`` 返回当前 token 的结构分类。
public struct AsciiStructureTracker: Equatable, Sendable {

    /// 当前连续 ASCII token（已截断到 ``AsciiStructureContext/maxTokenLength``）。
    public private(set) var token: String = ""
    /// 当前 token 的结构分类。
    public private(set) var kind: AsciiStructureKind = .none
    /// 是否因为超过上限而丢弃过 token（诊断用，不参与决策）。
    public private(set) var didOverflow = false

    public init() {}

    /// 当前是否有活动 token。
    public var isActive: Bool { !token.isEmpty }

    /// 该 token 是否必须保持半角直通。
    public var isStructured: Bool { kind != .none }

    /// 喂入一段用户输入（通常是单个按键字符，也可能是组合原文）。
    ///
    /// - 含空白 / 非可打印 ASCII / 中文时：token 结束（reset），返回 `.none`。
    /// - 追加后超过 ``AsciiStructureContext/maxTokenLength``：整段丢弃并停止增长。
    @discardableResult
    public mutating func feed(_ text: String) -> AsciiStructureKind {
        guard !text.isEmpty else { return kind }
        for scalar in text.unicodeScalars {
            guard scalar.isASCII, scalar.value >= 0x21, scalar.value <= 0x7E else {
                reset()
                return .none
            }
        }
        guard token.count + text.count <= AsciiStructureContext.maxTokenLength else {
            reset()
            didOverflow = true
            return .none
        }
        token.append(contentsOf: text)
        kind = AsciiStructureContext.classify(token)
        return kind
    }

    /// 整个 token 直接用原文上屏（结构化直通）后调用。
    public mutating func reset() {
        token = ""
        kind = .none
    }

    /// 焦点切换 / 会话结束时调用（同时清掉 overflow 诊断位）。
    public mutating func resetSession() {
        reset()
        didOverflow = false
    }
}

// MARK: - 字符辅助

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
    var isASCIILetter: Bool { isASCII && isLetter }
    var isASCIIAlphanumeric: Bool { isASCII && isLetter || isASCIIDigit }
    /// RFC 5322 的常见本地部分字符（保守子集）。
    var isEmailLocalCharacter: Bool {
        isASCIIAlphanumeric || self == "." || self == "_" || self == "%"
            || self == "+" || self == "-"
    }
}
