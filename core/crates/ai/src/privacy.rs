//! Privacy policy for Intent routing and pre-cloud PII sanitization.
//!
//! spec §7：密码框/安全输入禁止云端；显式云端操作必须先经本地脱敏；
//! 断网或 Full Access 不可用时保留 L1；Provider 失败时原始 final 优先于精炼结果。
//! Rust 不保存完整云端响应或完整宿主文档。

use crate::{Intent, PrivacyContext};

const REDACTED: &str = "[REDACTED]";

/// Privacy 拒绝原因。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RejectReason {
    /// 安全输入（密码框 / 安全文本输入）禁止云端请求。
    SecureInputForbidsCloud,
}

impl RejectReason {
    /// 稳定的机器可读代码。
    #[must_use]
    pub const fn name(self) -> &'static str {
        match self {
            Self::SecureInputForbidsCloud => "secure_input_forbids_cloud",
        }
    }
}

/// 隐私路由决策；这是隐私分类，不是 Track A/B/C 路由。
///
/// - `LocalEntry`：纯键盘文本输入；不进入 AI；不需要脱敏。
/// - `LocalProcessing`：本地 AI 处理；不允许上云；不需要脱敏（数据不离开设备）。
/// - `CloudProcessing`：本地或云端处理；云端前必须经过 `sanitized_text` 脱敏。
/// - `Rejected`：隐私策略拒绝当前 Intent（典型为安全输入 + 显式云端意图）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RouteDecision {
    LocalEntry { sanitized_text: String },
    LocalProcessing { sanitized_text: String },
    CloudProcessing { sanitized_text: String },
    Rejected { reason: RejectReason },
}

impl RouteDecision {
    /// 此决策是否允许文本上云。
    #[must_use]
    pub const fn allows_cloud(&self) -> bool {
        matches!(self, Self::CloudProcessing { .. })
    }

    /// 此决策是否允许任何 AI 处理（本地或云端）。
    #[must_use]
    pub const fn allows_ai(&self) -> bool {
        !matches!(self, Self::Rejected { .. })
    }
}

/// Intent → 隐私决策的纯函数；不读取时钟、线程或网络。
pub struct PrivacyPolicy;

impl PrivacyPolicy {
    /// 在 `[PrivacyPolicy::route]` 内部复用的脱敏入口（用于属性测试）。
    #[must_use]
    pub fn sanitize_for_cloud(text: &str) -> String {
        sanitize_for_cloud(text)
    }

    /// 录音无法局部脱敏。原文及口述形式都须通过，存疑的长数字串整段拒绝。
    #[must_use]
    pub fn allows_voice_audio(text: &str) -> bool {
        if !text.chars().any(char::is_alphanumeric)
            || text.chars().any(|c| c.is_control() && !c.is_whitespace())
            || text.contains(['@', '＠'])
            || text.contains(REDACTED)
            || sanitize_for_cloud(text) != text
        {
            return false;
        }
        let lower = text.to_ascii_lowercase();
        if contains_spoken_email(text, &lower) {
            return false;
        }
        let normalized = normalize_voice_text(&lower);
        !normalized.contains('@')
            && sanitize_for_cloud(&normalized) == normalized
            && !contains_voice_number(&normalized)
    }

    /// 依据 PrivacyContext 与 Intent 决定隐私路径与脱敏文本。
    ///
    /// 决策表：
    /// | Intent       | secure | cloud-capable? | result           |
    /// |--------------|--------|----------------|------------------|
    /// | TextEntry    | any    | any            | LocalEntry       |
    /// | Rewrite/Act. | yes    | yes            | Rejected         |
    /// | Rewrite/Act. | any    | no             | LocalProcessing  |
    /// | Rewrite/Act. | no     | yes            | CloudProcessing  |
    #[must_use]
    pub fn route(context: &PrivacyContext, intent: &Intent) -> RouteDecision {
        match intent {
            Intent::Translation(_) => RouteDecision::Rejected {
                reason: RejectReason::SecureInputForbidsCloud,
            },
            Intent::TextEntry { text, .. } => RouteDecision::LocalEntry {
                sanitized_text: text.clone(),
            },
            Intent::Rewrite { text, .. } | Intent::Action { command: text, .. } => {
                let cloud_capable = context.allow_cloud && context.full_access;
                if context.secure_input && cloud_capable {
                    return RouteDecision::Rejected {
                        reason: RejectReason::SecureInputForbidsCloud,
                    };
                }
                if cloud_capable {
                    RouteDecision::CloudProcessing {
                        sanitized_text: sanitize_for_cloud(text),
                    }
                } else {
                    RouteDecision::LocalProcessing {
                        sanitized_text: text.clone(),
                    }
                }
            }
        }
    }
}

/// Match at every offset: one transcript boundary can split a word while the next
/// joins two digits. Only the last five prefix counts can feed another digit word.
fn contains_voice_number(normalized: &str) -> bool {
    const WORDS: [&[u8]; 11] = [
        b"zero", b"oh", b"one", b"two", b"three", b"four", b"five", b"six", b"seven", b"eight",
        b"nine",
    ];
    let bytes = normalized.as_bytes();
    let mut counts = [0; 6];
    for (index, byte) in bytes.iter().enumerate() {
        let end = index + 1;
        let count = if byte.is_ascii_digit() {
            counts[index % counts.len()] + 1
        } else {
            WORDS
                .iter()
                .filter(|word| bytes[..end].ends_with(word))
                .map(|word| counts[(end - word.len()) % counts.len()] + 1)
                .max()
                .unwrap_or(0)
        };
        if count >= 11 {
            return true;
        }
        counts[end % counts.len()] = count;
    }
    false
}

// A final segment can split a spoken separator into several tokens. Accept
// adjacent pieces of the separator, but never a substring of an ordinary word.
fn split_spoken_word<'a>(text: &'a str, word: &str) -> Option<(&'a str, &'a str)> {
    const HYPHENS: [char; 3] = ['-', '‐', '‑'];
    let mut remaining = word;
    let mut start = 0;
    let mut offset = 0;
    for token in text.split_inclusive(|c: char| !c.is_ascii_alphabetic()) {
        let letters = token.trim_end_matches(|c: char| !c.is_ascii_alphabetic());
        if remaining == word || !remaining.starts_with(letters) {
            start = offset;
            remaining = word;
        }
        remaining = remaining.strip_prefix(letters).unwrap_or(word);
        let tail = &text[offset + letters.len()..];
        // “a T-shirt” is not a split “at”.
        if remaining.is_empty() && (start == offset || !tail.starts_with(HYPHENS)) {
            return Some((&text[..start], tail));
        }
        let joins_parts = tail.starts_with(char::is_whitespace) || tail.starts_with(HYPHENS);
        if !joins_parts || remaining.is_empty() {
            remaining = word;
        }
        offset += token.len();
    }
    None
}

fn is_decimal_point(before: &str, after: &str) -> bool {
    before.trim_end().ends_with(char::is_numeric)
        && after.trim_start().starts_with(char::is_numeric)
}

fn is_domain_point(before: &str, after: &str) -> bool {
    let left = before.trim_end();
    let right = after.trim_start();
    if !left.ends_with(char::is_alphanumeric)
        || !right.starts_with(char::is_alphanumeric)
        || is_decimal_point(left, right)
    {
        return false;
    }
    // A trailing period and a new capitalized sentence ("noon. Bring lunch.").
    let mut letters = right.chars();
    !(left == before
        && right != after
        && letters.next().is_some_and(char::is_uppercase)
        && letters.next().is_some_and(char::is_lowercase)
        && right.split_whitespace().nth(1).is_some())
}

fn contains_spoken_email(text: &str, lower: &str) -> bool {
    let Some((_, domain)) = split_spoken_word(lower, "at") else {
        return false;
    };
    let mut rest = domain;
    while let Some((before, after)) = split_spoken_word(rest, "dot") {
        if !is_decimal_point(before, after) {
            return true;
        }
        rest = after;
    }
    // ASCII case folding preserves byte offsets. Keep case for sentence breaks.
    let original = &text[text.len() - domain.len()..];
    domain.contains('点')
        || original
            .match_indices(['.', '．', '。'])
            .any(|(index, dot)| is_domain_point(&original[..index], &original[index + dot.len()..]))
}

fn normalize_voice_text(text: &str) -> String {
    let mut output = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '零' | '〇' | '洞' => output.push('0'),
            '一' | '幺' | '壹' => output.push('1'),
            '二' | '两' | '兩' | '贰' => output.push('2'),
            '三' | '叁' => output.push('3'),
            '四' | '肆' => output.push('4'),
            '五' | '伍' => output.push('5'),
            '六' | '陆' => output.push('6'),
            '七' | '柒' => output.push('7'),
            '八' | '捌' => output.push('8'),
            '九' | '玖' => output.push('9'),
            '０'..='９' => output.push(char::from(b'0' + (c as u32 - '０' as u32) as u8)),
            _ if c.is_alphanumeric() => output.push(c),
            _ => {}
        }
    }
    output.replace("艾特", "@")
}

/// 对称、确定性的本地 PII 脱敏；只命中中国手机号、中国身份证与电子邮件本地部分。
///
/// - 中国大陆手机号：11 位连续数字，以 `1` 开头。
/// - 中国大陆身份证号：18 位纯数字，或 17 位数字 + `X` / `x`。
/// - 电子邮件：`<local>@<domain>` 形式；保留 local 前 2 个字符与完整 domain，
///   中间替换为 `[REDACTED]`。
///
/// 其它数字与非数字文本原样保留，避免过度脱敏（信用卡、IPv4、URL 等保留
/// 给后续 spec 按需扩展）。
#[must_use]
pub fn sanitize_for_cloud(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut result = String::with_capacity(text.len());
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];

        // 电子邮件：检查 `local@domain` 形态；为避免重复 push local 字符，
        // 先把已追加的 local 段截掉，再以脱敏后的版本替换。
        if c == '@' && i > 0 {
            let local_start = email_local_start(&chars, i);
            let domain_end = email_domain_end(&chars, i + 1);
            if local_start < i && domain_end > i + 1 {
                let local_byte_len: usize =
                    chars[local_start..i].iter().map(|c| c.len_utf8()).sum();
                result.truncate(result.len() - local_byte_len);
                let kept_local: String = chars[local_start..i].iter().take(2).collect();
                let domain: String = chars[i + 1..domain_end].iter().collect();
                result.push_str(&kept_local);
                result.push_str(REDACTED);
                result.push('@');
                result.push_str(&domain);
                i = domain_end;
                continue;
            }
        }

        if c.is_ascii_digit() {
            let start = i;
            while i < chars.len() && chars[i].is_ascii_digit() {
                i += 1;
            }
            let digits: String = chars[start..i].iter().collect();

            // 17 位数字 + 紧随的 X / x：身份证号（最后一位校验位）。
            if digits.len() == 17 && i < chars.len() && (chars[i] == 'X' || chars[i] == 'x') {
                result.push_str(REDACTED);
                i += 1;
                continue;
            }

            if is_cn_phone(&digits) || is_cn_id_card_18_digits(&digits) {
                result.push_str(REDACTED);
            } else {
                result.push_str(&digits);
            }
            continue;
        }

        result.push(c);
        i += 1;
    }
    result
}

fn is_cn_phone(digits: &str) -> bool {
    digits.len() == 11 && digits.starts_with('1') && digits.chars().all(|c| c.is_ascii_digit())
}

fn is_cn_id_card_18_digits(digits: &str) -> bool {
    digits.len() == 18 && digits.chars().all(|c| c.is_ascii_digit())
}

fn email_local_start(chars: &[char], at_pos: usize) -> usize {
    let mut start = at_pos;
    while start > 0 {
        let prev = chars[start - 1];
        if prev.is_ascii_alphanumeric() || prev == '.' || prev == '_' || prev == '+' || prev == '-'
        {
            start -= 1;
        } else {
            break;
        }
    }
    start
}

fn email_domain_end(chars: &[char], start: usize) -> usize {
    let mut end = start;
    while end < chars.len() {
        let c = chars[end];
        if c.is_ascii_alphanumeric() || c == '.' || c == '-' {
            end += 1;
        } else {
            break;
        }
    }
    end
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spoken_digits_are_rejected() {
        assert!(!PrivacyPolicy::allows_voice_audio(
            "电话一三八 零零一三 八零零零"
        ));
        for text in [
            "电话幺三八，〇〇幺三-８０００",
            "+86 (138) 0013 8000",
            "one three eight zero zero one three eight zero zero zero",
            "身份 110105 19491231 002 X",
            "１１０１０５１９４９１２３１００２１",
            "me@example.com",
            "me ＠ example.com",
            "me at example dot com",
            "  ",
            "。",
            "a\0b",
        ] {
            assert!(!PrivacyPolicy::allows_voice_audio(text));
        }
        assert!(PrivacyPolicy::allows_voice_audio("明天上午十点开会。"));
        assert!(PrivacyPolicy::allows_voice_audio("Meet me at noon."));
        let raw = "电话一三八 零零一三 八零零零";
        assert_eq!(PrivacyPolicy::sanitize_for_cloud(raw), raw);
    }

    #[test]
    fn mixed_digit_word_boundaries_are_rejected_for_voice_only() {
        for text in [
            "one three eightzero zero one three eight zero zero zero",
            "ONETHREEEIGHTZEROZEROONETHREEEIGHTZEROZEROZERO",
            "one thr ee ei gh tze ro zer oon eth ree ei ght zero ze ro zero",
            "one三eightoh0one３eightzero00",
            "callonethreeeightzerozeroonethreeeightzerozerozeroagain",
        ] {
            assert!(!PrivacyPolicy::allows_voice_audio(text));
            assert_eq!(PrivacyPolicy::sanitize_for_cloud(text), text);
        }
        assert!(PrivacyPolicy::allows_voice_audio(
            "one two three four five six seven eight nine zero"
        ));
        assert!(PrivacyPolicy::allows_voice_audio(
            "Someone brought eight books to the office."
        ));
        assert!(PrivacyPolicy::allows_voice_audio(&"one note ".repeat(4096)));
    }

    #[test]
    fn earlier_version_number_is_not_a_spoken_domain() {
        for text in [
            "Version 1.2 arrives at noon.",
            "Meet me at noon. Bring lunch.",
            "Look at the dotted line.",
        ] {
            assert!(PrivacyPolicy::allows_voice_audio(text));
        }
    }

    #[test]
    fn spaced_domain_separators_are_rejected_for_voice_only() {
        for text in [
            "alice at example .com",
            "alice at example. com",
            "alice at example. Com",
            "alice at example . com",
            "alice a t example ． org",
            "alice at example 。net",
            "alice at example d o t com",
            "Look at 1 dot 2, contact alice at example dot com",
        ] {
            assert!(!PrivacyPolicy::allows_voice_audio(text));
            assert_eq!(PrivacyPolicy::sanitize_for_cloud(text), text);
        }
    }

    #[test]
    fn hyphenated_spoken_separators_are_rejected_for_voice_only() {
        for joiner in ["-", "‐", "‑", " - ", " "] {
            for at in ["at".to_owned(), format!("a{joiner}t")] {
                for dot in [
                    ".".to_owned(),
                    format!(" d{joiner}ot "),
                    format!(" do{joiner}t "),
                    format!(" d{joiner}o{joiner}t "),
                ] {
                    let text = format!("alice {at} example{dot}com");
                    assert!(!PrivacyPolicy::allows_voice_audio(&text));
                    assert_eq!(PrivacyPolicy::sanitize_for_cloud(&text), text);
                }
            }
            assert!(PrivacyPolicy::allows_voice_audio(&format!(
                "Look at version 1 d{joiner}o{joiner}t 2 today."
            )));
        }
    }

    #[test]
    fn prices_and_versions_are_not_spoken_domains() {
        for text in [
            "I bought a T-shirt for $19.99.",
            "I bought a T-shirt from shop.example.",
            "I bought a T‑shirt from shop.example.",
            "Meet at 1.30 today.",
            "Look at version 1.2.3 today.",
            "Look at version 1 dot 2 dot 3 today.",
            "Look at the price: 19 d ot 99.",
            "Look at the price: $19 . 99.",
            "Look at the price: $19.99.",
            "Look at the dotless line.",
        ] {
            assert!(PrivacyPolicy::allows_voice_audio(text));
        }
    }

    #[test]
    fn mixed_spoken_email_is_rejected_for_voice_only() {
        for text in [
            "alice a t example dot com",
            "alice at example d ot com",
            "alice at example.com",
            "Alice AT mail.example.org",
            "alice at example．com",
            "alice at example。com",
        ] {
            assert!(!PrivacyPolicy::allows_voice_audio(text));
            assert_eq!(PrivacyPolicy::sanitize_for_cloud(text), text);
        }
        assert!(PrivacyPolicy::allows_voice_audio("Meet me at noon."));
    }

    #[test]
    fn phone_redacted_in_cloud_path() {
        assert_eq!(sanitize_for_cloud("电话 13800138000"), "电话 [REDACTED]");
    }

    #[test]
    fn id_card_with_x_check_digit_redacted() {
        assert_eq!(sanitize_for_cloud("ID 11010519491231002X"), "ID [REDACTED]");
    }

    #[test]
    fn email_local_part_truncated_to_two_chars() {
        assert_eq!(
            sanitize_for_cloud("写信 me@example.com"),
            "写信 me[REDACTED]@example.com"
        );
    }

    #[test]
    fn non_pii_text_is_unchanged() {
        let raw = "今天天气不错，去公园散步吧";
        assert_eq!(sanitize_for_cloud(raw), raw);
    }
}
