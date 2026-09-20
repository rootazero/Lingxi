//! 候选列表（spec §7.3）：整句在前（单词退化为 `Static`，全占位为 `Raw`），前缀词随后，
//! 按文本去重。分页与首帧截断由 `Engine` 做。
use lingxi_dict::Dictionary;

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::Sentence;
use crate::types::{Candidate, CandidateKind, TextRef};

pub fn assemble(
    sentence: Option<&Sentence>,
    ranked: &[Ranked],
    dict: &Dictionary,
) -> Vec<Candidate> {
    let mut out = Vec::new();
    let taken: Option<&str> = sentence.map(|s| s.text.as_str());
    if let Some(sentence) = sentence {
        out.push(sentence_candidate(sentence, dict));
    }
    for r in ranked {
        if taken.is_some() && dict.text(r.word_id) == taken {
            continue;
        }
        out.push(Candidate {
            text: TextRef::Static { word_id: r.word_id },
            key_span: span(r.key_span),
            kind: if r.syllables == 1 {
                CandidateKind::Char
            } else {
                CandidateKind::Word
            },
        });
    }
    out
}

fn sentence_candidate(sentence: &Sentence, dict: &Dictionary) -> Candidate {
    let key_span = span(sentence.key_span);
    match sentence.single_word {
        Some(word_id) => Candidate {
            text: TextRef::Static { word_id },
            key_span,
            kind: if dict.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
                CandidateKind::Char
            } else {
                CandidateKind::Word
            },
        },
        None => Candidate {
            text: TextRef::Owned(sentence.text.clone()),
            key_span,
            kind: if sentence.all_raw {
                CandidateKind::Raw
            } else {
                CandidateKind::Sentence
            },
        },
    }
}

/// 键数 ≤ 48，转 u16 不会截断；仍用饱和转换守住不变量。
fn span(n: usize) -> u16 {
    u16::try_from(n).unwrap_or(u16::MAX)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::candidates::prefix::rank;
    use crate::candidates::sentence::sentences;
    use crate::config::EngineConfig;
    use crate::lattice::Lattice;
    use crate::scorer::Context;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, &config, keys, Context::Start);
        let s = sentences(&lattice, &base.dict, keys, 3);
        let r = rank(base, &config, keys, Context::Start);
        assemble(s.first(), &r, &base.dict)
    }

    fn text<'a>(base: &'a Base, c: &'a Candidate) -> &'a str {
        match &c.text {
            TextRef::Static { word_id } => base.dict.text(*word_id).unwrap(),
            TextRef::Owned(s) => s,
        }
    }

    #[test]
    fn single_word_sentence_dedupes_with_prefix_list() {
        let base = Base::from_dictionary(sample_dictionary());
        let list = list(&base, "xiaohe", b"hcde");
        let texts: Vec<&str> = list.iter().map(|c| text(&base, c)).collect();
        assert_eq!(texts, vec!["好的", "好得", "好", "号", "豪", "浩", "耗"]);
        assert!(matches!(list[0].text, TextRef::Static { .. }));
        assert_eq!(list[0].kind, CandidateKind::Word);
        assert_eq!(list[2].kind, CandidateKind::Char);
    }

    #[test]
    fn multi_word_sentence_is_owned_and_first() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"woaibeijing");
        assert_eq!(text(&base, &list[0]), "我爱北京");
        assert_eq!(list[0].kind, CandidateKind::Sentence);
        assert_eq!(list[0].key_span, 11);
        assert!(matches!(list[0].text, TextRef::Owned(_)));
        assert_eq!(text(&base, &list[1]), "我");
    }

    #[test]
    fn raw_sentence_for_unreadable_keys() {
        let base = Base::from_dictionary(sample_dictionary());
        let list = list(&base, "quanpin", b"iu");
        assert_eq!(list.len(), 1);
        assert_eq!(list[0].kind, CandidateKind::Raw);
        assert_eq!(text(&base, &list[0]), "iu");
        assert_eq!(list[0].key_span, 2);
    }

    #[test]
    fn empty_keys_give_empty_list() {
        let base = Base::from_dictionary(sample_dictionary());
        assert!(list(&base, "quanpin", b"").is_empty());
    }
}
