//! 句界只关联已经确认的自产 commit；点号采用保守 token 分类。
use format::commit_contract::{CursorAnchor, DocumentAnchor};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SentenceBoundaryKind {
    Period,
    Question,
    Exclamation,
    Enter,
}
/// 保留已提交的原始字符；Enter 确认即使没有插入换行也可形成句界。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SentenceBoundarySource {
    CommittedCharacter(char),
    EnterConfirmation,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SentenceBoundary {
    pub boundary_id: u64,
    pub kind: SentenceBoundaryKind,
    pub source: SentenceBoundarySource,
    pub commit_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub generation: u64,
    pub document_anchor: DocumentAnchor,
    pub cursor_anchor: CursorAnchor,
    pub raw_ascii_context: String,
}
impl SentenceBoundary {
    pub(crate) fn matches_committed_boundary(&self, text: Option<&str>) -> bool {
        match self.source {
            SentenceBoundarySource::CommittedCharacter(c) => {
                text.and_then(|s| s.chars().last()) == Some(c)
                    && classify_sentence_boundary(c, &self.raw_ascii_context) == Some(self.kind)
            }
            SentenceBoundarySource::EnterConfirmation => self.kind == SentenceBoundaryKind::Enter,
        }
    }
}
/// `raw_ascii_context` 是包含当前点号的有界 token（允许两侧空白）。
/// 流式输入尚看不到右侧字符时，`1.`/`host.` 也保守拒绝，不提前纠正 URL/小数。
pub fn classify_sentence_boundary(
    c: char,
    raw_ascii_context: &str,
) -> Option<SentenceBoundaryKind> {
    match c {
        '。' => Some(SentenceBoundaryKind::Period),
        '？' | '?' => Some(SentenceBoundaryKind::Question),
        '！' | '!' => Some(SentenceBoundaryKind::Exclamation),
        '\r' | '\n' => Some(SentenceBoundaryKind::Enter),
        '.' if isolated_dot(raw_ascii_context) => Some(SentenceBoundaryKind::Period),
        _ => None,
    }
}
fn isolated_dot(context: &str) -> bool {
    !context.split_whitespace().any(|token| {
        token.contains("://")
            || (token.contains('.') && token.chars().any(|c| c.is_ascii_alphanumeric()))
    })
}
