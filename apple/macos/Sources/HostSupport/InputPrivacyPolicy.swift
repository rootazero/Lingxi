import Foundation

/// 隐私限制的稳定语义名（用于日志 / UI / 测试，不参与 wire 协议）。
public enum InputPrivacyRestriction: String, CaseIterable, Equatable, Sendable {
    /// 无法识别当前宿主应用 bundle id —— 保守禁止 AI 与学习。
    case unknownBundle
    /// 宿主标记为安全输入（密码框等）。
    case secureInput
    /// 用户手动开启的全局隐私模式。
    case privacyMode
    /// 当前应用在「禁用 AI」列表中。
    case aiAppDisabled
    /// 当前应用在「禁用学习」列表中。
    case learningAppDisabled
    /// 用户暂停了学习。
    case learningPaused
    /// 当前应用在「禁用历史」列表中（不记录学习历史）。
    case historyAppDisabled
    /// 当前上下文命中本地敏感规则（认证 token / 一次性验证码 / 银行卡号）。
    case sensitiveContext
}

/// 本地敏感上下文类别。识别完全在进程内完成，不依赖网络，也不上传任何片段。
public enum InputSensitiveKind: String, CaseIterable, Equatable, Sendable {
    case authenticationToken
    case oneTimeCode
    case paymentCard
}

/// 一次按键事件上的纯值隐私判定结果。
///
/// 调用方（production 输入管线）只需要读取 `aiAllowed` / `learningAllowed`：
/// - `aiAllowed == false`：该事件不得触发任何云端请求（含 L2/L3）。
/// - `learningAllowed == false`：该事件不得进入学习 / 历史落盘。
///
/// `restrictions` 与 `sensitiveKinds` 仅用于本地日志 / 设置界面展示，
/// **不得** 随请求上传（敏感性成分类别本身就是用户隐私）。
public struct InputPrivacyDecision: Equatable, Sendable {
    public let aiAllowed: Bool
    public let learningAllowed: Bool
    public let restrictions: Set<InputPrivacyRestriction>
    public let sensitiveKinds: Set<InputSensitiveKind>

    public init(aiAllowed: Bool,
                learningAllowed: Bool,
                restrictions: Set<InputPrivacyRestriction> = [],
                sensitiveKinds: Set<InputSensitiveKind> = []) {
        self.aiAllowed = aiAllowed
        self.learningAllowed = learningAllowed
        self.restrictions = restrictions
        self.sensitiveKinds = sensitiveKinds
    }

    /// 两者都允许（未触发任何限制）——等价于沿用既有行为。
    public var isUnrestricted: Bool {
        aiAllowed && learningAllowed && restrictions.isEmpty
    }
}

/// 纯值隐私策略：无状态、无 I/O、无 AppKit 依赖，可被 production 与测试共同使用。
///
/// 判定顺序（先禁后放，任何一条命中即收紧）：
/// 1. `bundleID` 缺失 / 空白 → 未知应用，AI 与学习全部禁止；
/// 2. `isSecure`（宿主安全输入）→ 全部禁止；
/// 3. `configuration.privacyMode` → 全部禁止；
/// 4. `aiDisabledBundleIDs` / `learningDisabledBundleIDs` / `historyDisabledBundleIDs`
///    按应用分别收紧对应能力；
/// 5. `configuration.learningPaused` → 禁止学习；
/// 6. 本地敏感上下文规则 → 该次事件 AI 与学习都禁止（最小范围，不上传）。
///
/// 重要边界：本策略**不**声称能识别浏览器私密 / 无痕模式。系统没有提供可靠的
/// 跨浏览器接口，因此只有当用户手动开启隐私模式或命中上述规则时才收紧；
/// 识别不到的应用一律按「未知」处理，不会启用 AI。
public enum InputPrivacyPolicy {

    // MARK: - Public API

    /// 唯一判定入口。
    ///
    /// - Parameters:
    ///   - bundleID: 宿主编译的 bundle identifier；`nil` / 空白表示无法识别。
    ///   - isSecure: 宿主是否标记为安全输入（密码框）。
    ///   - context: 当前输入上下文（可选，仅本地匹配敏感规则，不落盘、不联网）。
    ///   - configuration: 用户配置（隐私模式 / 学习暂停 / 按应用列表）。
    public static func evaluate(bundleID: String?,
                                isSecure: Bool,
                                context: String?,
                                configuration: LingxiConfiguration) -> InputPrivacyDecision {
        var restrictions: Set<InputPrivacyRestriction> = []
        var aiAllowed = true
        var learningAllowed = true

        let bundle = normalizedBundleID(bundleID)
        if bundle == nil {
            restrictions.insert(.unknownBundle)
            aiAllowed = false
            learningAllowed = false
        }

        if isSecure {
            restrictions.insert(.secureInput)
            aiAllowed = false
            learningAllowed = false
        }

        if configuration.privacyMode {
            restrictions.insert(.privacyMode)
            aiAllowed = false
            learningAllowed = false
        }

        if let bundle {
            if normalizedBundleList(configuration.aiDisabledBundleIDs).contains(bundle) {
                restrictions.insert(.aiAppDisabled)
                aiAllowed = false
            }
            if normalizedBundleList(configuration.learningDisabledBundleIDs).contains(bundle) {
                restrictions.insert(.learningAppDisabled)
                learningAllowed = false
            }
            if normalizedBundleList(configuration.historyDisabledBundleIDs).contains(bundle) {
                restrictions.insert(.historyAppDisabled)
                learningAllowed = false
            }
        }

        if configuration.learningPaused {
            restrictions.insert(.learningPaused)
            learningAllowed = false
        }

        let kinds = sensitiveKinds(in: context)
        if !kinds.isEmpty {
            restrictions.insert(.sensitiveContext)
            aiAllowed = false
            learningAllowed = false
        }

        return InputPrivacyDecision(aiAllowed: aiAllowed,
                                    learningAllowed: learningAllowed,
                                    restrictions: restrictions,
                                    sensitiveKinds: kinds)
    }

    /// 本地敏感片段识别（纯本地、无网络）。空 / `nil` 上下文返回空集合。
    ///
    /// 规则刻意保守但**不**做「纯数字即敏感」的粗暴拦截：
    /// - 认证 token：常见前缀（`sk-` / `ghp_` / `AKIA` …）、`Bearer `、
    ///   `Authorization:` 头、以及 `password` / `api_key` / `密码` 等关键字；
    /// - 一次性验证码：必须同时出现验证码关键字（验证码 / OTP / 2FA /
    ///   verification code 等）与 4–8 位连续数字，中文手机号单独出现不拦截；
    /// - 银行卡号：13–19 位连续数字（允许空格 / 连字符分隔）且通过 Luhn 校验。
    public static func sensitiveKinds(in context: String?) -> Set<InputSensitiveKind> {
        guard let context, !context.isEmpty else { return [] }
        var kinds: Set<InputSensitiveKind> = []
        if containsAuthenticationToken(context) { kinds.insert(.authenticationToken) }
        if containsOneTimeCode(context) { kinds.insert(.oneTimeCode) }
        if containsPaymentCard(context) { kinds.insert(.paymentCard) }
        return kinds
    }

    // MARK: - Bundle ID helpers

    /// 空白 / 缺失 bundle id 视为无法识别（返回 nil）。
    static func normalizedBundleID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 配置文件中的 Bundle ID 列表允许多行 / 逗号 / 分号分隔，逐项 trim + 小写。
    static func normalizedBundleList(_ raw: [String]) -> Set<String> {
        var result: Set<String> = []
        for entry in raw {
            for piece in entry.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "," || $0 == ";" }) {
                let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !trimmed.isEmpty { result.insert(trimmed) }
            }
        }
        return result
    }

    // MARK: - Sensitive detectors

    /// 常见凭据前缀；大小写不敏感匹配（`AKIA` 等大写 AWS key 亦覆盖）。
    private static let tokenPrefixes = [
        "sk-", "sk_live_", "sk_test_", "rk_live_", "rk_test_",
        "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_",
        "xoxb-", "xoxp-", "xoxa-", "xoxr-",
        "akia", "asia", "aida", "aroa",
        "-----begin "
    ]

    private static let tokenKeywords = [
        "authorization:", "authorization=", "bearer ",
        "api_key", "api-key", "apikey", "access_token", "access-token",
        "refresh_token", "refresh-token", "client_secret", "client-secret",
        "private_key", "private-key", "session_token", "session-token",
        "password", "passwd", "secret_key",
        "密码", "密钥", "口令"
    ]

    private static let otpKeywords = [
        "验证码", "校验码", "动态码", "动态密码", "一次性密码",
        "verification code", "verification-code", "verify code",
        "security code", "one-time code", "one time code", "auth code",
        "otp", "2fa", "two-factor", "two factor"
    ]

    private static func containsAuthenticationToken(_ context: String) -> Bool {
        let lowered = context.lowercased()
        if tokenKeywords.contains(where: { lowered.contains($0) }) { return true }
        return tokenPrefixes.contains(where: { lowered.contains($0) })
    }

    private static func containsOneTimeCode(_ context: String) -> Bool {
        let lowered = context.lowercased()
        guard otpKeywords.contains(where: { lowered.contains($0) }) else { return false }
        return digitRuns(in: context).contains { (4...8).contains($0.count) }
    }

    private static func containsPaymentCard(_ context: String) -> Bool {
        digitRuns(in: context).contains { run in
            guard (13...19).contains(run.count) else { return false }
            // 全同数字（如 0000000000000000）不是有效卡号形态，同时必然 Luhn 通过，单独排除。
            guard Set(run).count > 1 else { return false }
            return luhnValid(run)
        }
    }

    /// 提取连续数字片段；空格 / 连字符允许出现在片段内部（`4111 1111 1111 1111`）。
    private static func digitRuns(in text: String) -> [[Int]] {
        var runs: [[Int]] = []
        var current: [Int] = []
        for scalar in text.unicodeScalars {
            if scalar.properties.numericType != nil, let value = Int(String(scalar)), (0...9).contains(value) {
                current.append(value)
            } else if scalar == " " || scalar == "-" || scalar == "\u{00A0}" {
                // 分隔符不打断片段；但如果当前还没有数字，直接忽略。
                continue
            } else if !current.isEmpty {
                runs.append(current)
                current = []
            }
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    /// 标准 Luhn 校验：从右往左，偶数位（0 起）双写并在 >9 时减 9。
    static func luhnValid(_ digits: [Int]) -> Bool {
        guard digits.count >= 2 else { return false }
        var sum = 0
        for (offset, digit) in digits.reversed().enumerated() {
            if offset % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }
}

extension InputPrivacyPolicy {
    /// Cloud ASR may split a spoken keyword or digit across final segments.
    public static func containsSensitiveVoiceInput(_ text: String) -> Bool {
        guard sensitiveKinds(in: text).isEmpty else { return true }
        let lower = text.lowercased()
        let compact = lower.filter { $0.isLetter || $0.isNumber }
        let words = lower.split { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }
        if containsSpokenKeyword(spokenCredentials, words: words, compact: compact) { return true }
        guard otpKeywords.contains(where: { lower.contains($0) }) ||
              containsSpokenKeyword(spokenCodeKeywords, words: words, compact: compact, allowDigitWords: true)
        else { return false }
        return containsSpokenCode(lower)
    }

    private static let spokenCredentials = (tokenKeywords + tokenPrefixes).filter { $0.allSatisfy(\.isLetter) }
    private static let spokenCodeKeywords = otpKeywords.map { $0.filter { $0.isLetter || $0.isNumber } }

    private static func containsSpokenKeyword(_ keywords: [String], words: [Substring], compact: String,
                                              allowDigitWords: Bool = false) -> Bool {
        // Only try English word starts, so “paid a” and “a road” cannot create key prefixes.
        for keyword in keywords where compact.contains(keyword) {
            if !keyword.allSatisfy(\.isASCII) { return true }
            for start in words.indices where words[start].first == keyword.first {
                var rest = keyword[...]
                for index in words[start...].indices {
                    let word = words[index]
                    if word.hasPrefix(rest) {
                        let suffix = word.dropFirst(rest.count)
                        if suffix.isEmpty || suffix.first?.isNumber == true { return true }
                        // The first digit can straddle words too, as in “O T Po-ne”.
                        if allowDigitWords {
                            let tail = words[index...].lazy.flatMap { $0 }.dropFirst(rest.count)
                            if digitWords.contains(where: { tail.starts(with: $0) }) { return true }
                        }
                        break
                    }
                    guard rest.hasPrefix(word) else { break }
                    rest = rest.dropFirst(word.count)
                }
            }
        }
        return false
    }

    private static let digitWords = ["zero", "oh", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]

    private static func containsSpokenCode(_ text: String) -> Bool {
        // Keep both counts: pauses may separate digits within one code, two codes,
        // or a code and its duration. Only consecutive digit words can join.
        var letters: [Character] = []
        var starts = Set<Int>()
        var pauses = Set<Int>()
        for character in text {
            if character.isLetter || character.isNumber {
                letters.append(character)
            } else {
                starts.insert(letters.count)
                if !character.isWhitespace && character != "-" { pauses.insert(letters.count) }
            }
        }
        var remaining = letters[...]
        var count = 0
        var group = 0
        func isCode() -> Bool { (4...8).contains(count) || (4...8).contains(group) }
        while let character = remaining.first {
            let index = remaining.startIndex
            let startsWord = index == 0 || starts.contains(index) || !letters[index - 1].isASCII
            if pauses.contains(index) || (startsWord && character.isNumber && character.isASCII) {
                if isCode() { return true }
                group = 0
            }
            if "幺洞两兩".contains(character) || character.wholeNumberValue.map({ (0...9).contains($0) }) == true {
                remaining = remaining.dropFirst()
            } else if let word = digitWords.first(where: { remaining.starts(with: $0) }),
                      startsWord || count > 0 || spokenCodeKeywords.contains(where: {
                          letters[..<index].suffix($0.count).elementsEqual($0)
                      }) {
                remaining = remaining.dropFirst(word.count)
            } else {
                if isCode() { return true }
                count = 0
                group = 0
                remaining = remaining.dropFirst()
                continue
            }
            count += 1
            group += 1
        }
        return isCode()
    }
}
