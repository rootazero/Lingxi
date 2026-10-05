//! `normalize_final` — 规范化语音 final 文本。

/// 按 D15 顺序规范化语音 final 文本：
///
/// 1. `\r\n` → `\n`（合并连在一起的回车换行）
/// 2. 单独的 `\r` → `\n`
/// 3. 删除 `char::is_control` 为真但不是 `\n` / `\t` 的字符
/// 4. Unicode `trim`（删除首尾空白，含普通空格、全角空格等）
///
/// 不改标点、全半角、大小写、空格合并。
#[must_use]
pub fn normalize_final(text: &str) -> String {
    let mut chars = text.chars().peekable();
    let mut out = String::with_capacity(text.len());
    while let Some(c) = chars.next() {
        match c {
            // 合并 \r\n 为单个 \n（先遇到 \r，再看下一个是否为 \n）
            '\r' => {
                if chars.peek() == Some(&'\n') {
                    chars.next(); // 消费 \n
                    out.push('\n');
                } else {
                    out.push('\n');
                }
            }
            // \n 和 \t 保留
            '\n' | '\t' => out.push(c),
            // 其它控制字符跳过（is_control 但不是 \n \t）
            c if c.is_control() => {
                // skip
            }
            // 正常字符
            c => out.push(c),
        }
    }
    // Unicode trim（去除首尾空白，包括普通空格、全角空格、\u{3000} 等）
    out.trim().to_string()
}

#[cfg(test)]
mod tests {
    use super::normalize_final;

    #[test]
    fn empty_string() {
        assert_eq!(normalize_final(""), "");
    }

    #[test]
    fn mixed_crlf_to_lf() {
        assert_eq!(normalize_final("hello\r\nworld\r\n"), "hello\nworld");
    }

    #[test]
    fn standalone_cr_to_lf() {
        assert_eq!(normalize_final("hello\rworld\r"), "hello\nworld");
    }

    #[test]
    fn unicode_whitespace_trimmed() {
        // ideographic space U+3000, em space U+2003
        assert_eq!(
            normalize_final("\u{3000} 你好\r\n世界\r! \u{2003}"),
            "你好\n世界\n!"
        );
    }

    #[test]
    fn control_chars_dropped_except_nl_tab() {
        // U+0000, U+0007 (bell), U+0085 (NEL)
        assert_eq!(normalize_final("a\tb\u{0}c\u{7}d\u{85}e\nf"), "a\tbcde\nf");
    }

    #[test]
    fn punctuation_and_width_preserved() {
        let text = "Hello,  ＡＢＣ，世界。OK";
        assert_eq!(normalize_final(text), text);
    }

    #[test]
    fn idempotent() {
        for text in [
            " \r\n a \u{1}\r\n ",
            "\u{3000}\t\n",
            "x",
        ] {
            let once = normalize_final(text);
            assert_eq!(normalize_final(&once), once, "not idempotent for {text:?}");
        }
    }

    #[test]
    fn all_whitespace_becomes_empty() {
        assert_eq!(normalize_final("\u{3000}\t\r\n\u{0}"), "");
    }
}
