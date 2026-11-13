//! 辅助码候选投影与注释：只在非空码下过滤候选，不改拼音候选顺序。

use crate::types::CandidateKind;

use super::index::AuxiliaryIndex;

/// 辅助码投影允许保留的候选类别；Raw / English / Emoji / Utility 在非空码下排除。
pub(crate) fn is_aux_eligible(kind: CandidateKind) -> bool {
    matches!(
        kind,
        CandidateKind::PersonalExpression { .. }
            | CandidateKind::Sentence
            | CandidateKind::Word
            | CandidateKind::Char
            | CandidateKind::Completion
    )
}

/// 候选注释：辅助态展示实际匹配前缀的码；非辅助态展示首个规范码。
pub(crate) fn annotation(index: &AuxiliaryIndex, text: &str, code: &[u8]) -> Option<String> {
    if code.is_empty() {
        index.first_code(text)
    } else {
        index.matching_code(text, code)
    }
}
