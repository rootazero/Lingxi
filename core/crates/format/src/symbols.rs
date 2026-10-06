//! 静态词库和个人学习共用的协议符号。

/// 句首前文；保留值，不能作为词文本。
pub const SENTENCE_START: &str = "<s>";

#[cfg(test)]
mod tests {
    #[test]
    fn sentence_start_protocol_value() {
        assert_eq!(super::SENTENCE_START, "<s>");
        assert_eq!(crate::SENTENCE_START, super::SENTENCE_START);
    }
}
