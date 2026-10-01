//! 学习表入内存、读取和写出共用的文本规则。
use lingxi_engine::SENTENCE_START;

pub(crate) fn text_ok(text: &str) -> bool {
    !text.is_empty() && !text.contains(['\t', '\n', '\r'])
}

pub(crate) fn word_ok(text: &str) -> bool {
    text_ok(text) && text != SENTENCE_START
}

pub(crate) fn context_word_ok(text: &str, position: usize) -> bool {
    text_ok(text) && !text.contains(' ') && (position == 0 || text != SENTENCE_START)
}
