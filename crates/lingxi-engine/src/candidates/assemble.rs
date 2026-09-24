//! 候选列表（spec §7.3）：整句 K 条（单词退化为 `Static`，全占位为 `Raw`）→ 前缀词 → 补全词，
//! 全表按文本去重（先出现者保留）。分页与首帧截断由 `Engine` 做。
use std::collections::HashSet;

use lingxi_dict::WordId;

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::Sentence;
use crate::lexicon::Lexicon;
use crate::types::{Candidate, CandidateKind, TextRef};

/// `key_count` 是剩余键数：补全候选的 `key_span` 取它（补全覆盖全部剩余键）。
pub fn assemble(
    sentences: &[Sentence],
    ranked: &[Ranked],
    completions: &[WordId],
    key_count: usize,
    lexicon: &Lexicon<'_>,
) -> Vec<Candidate> {
    let mut out = Vec::new();
    let mut taken: HashSet<&str> = HashSet::new();
    for sentence in sentences {
        if taken.insert(sentence.text.as_str()) {
            out.push(sentence_candidate(sentence, lexicon));
        }
    }
    for r in ranked {
        if !lexicon
            .text(r.word_id)
            .is_some_and(|text| taken.insert(text))
        {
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
    for &word_id in completions {
        if lexicon.text(word_id).is_some_and(|text| taken.insert(text)) {
            out.push(Candidate {
                text: TextRef::Static { word_id },
                key_span: span(key_count),
                kind: CandidateKind::Completion,
            });
        }
    }
    out
}

fn sentence_candidate(sentence: &Sentence, lexicon: &Lexicon<'_>) -> Candidate {
    let key_span = span(sentence.key_span);
    match sentence.single_word {
        Some(word_id) => Candidate {
            text: TextRef::Static { word_id },
            key_span,
            kind: if lexicon.text(word_id).map_or(0, |t| t.chars().count()) == 1 {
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
    use crate::candidates::completion::completions;
    use crate::candidates::prefix::rank;
    use crate::candidates::sentence::sentences;
    use crate::config::EngineConfig;
    use crate::lattice::Lattice;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn list(base: &Base, scheme: &str, keys: &[u8]) -> Vec<Candidate> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let scorer = Scorer::for_base(base, &config);
        let lexicon = scorer.lexicon();
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, keys, Context::Start);
        let s = sentences(&lattice, &lexicon, keys, 3);
        let r = rank(&scorer, &config, keys, Context::Start);
        let c = completions(&lattice, &lexicon, &config);
        assemble(&s, &r, &c, keys.len(), &lexicon)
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
        // 三条整句（好的 退化为 Static、好得、好+地）在前，前缀词里重复的 好的/好得 被去掉
        assert_eq!(
            texts,
            vec!["好的", "好得", "好地", "好", "号", "豪", "浩", "耗"]
        );
        assert!(matches!(list[0].text, TextRef::Static { .. }));
        assert_eq!(list[0].kind, CandidateKind::Word);
        assert_eq!(list[2].kind, CandidateKind::Sentence);
        assert_eq!(list[3].kind, CandidateKind::Char);
    }

    #[test]
    fn multi_word_sentence_is_owned_and_first() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"woaibeijing");
        assert_eq!(text(&base, &list[0]), "我爱北京");
        assert_eq!(list[0].kind, CandidateKind::Sentence);
        assert_eq!(list[0].key_span, 11);
        assert!(matches!(list[0].text, TextRef::Owned(_)));
        let first_word = list
            .iter()
            .position(|c| c.kind != CandidateKind::Sentence)
            .unwrap();
        assert!((1..=3).contains(&first_word));
        assert_eq!(text(&base, &list[first_word]), "我");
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

    #[test]
    fn completions_come_last_cover_all_keys_and_dedupe() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"zhonghua");
        let last = list.last().unwrap();
        assert_eq!(text(&base, last), "中华人民共和国");
        assert_eq!(last.kind, CandidateKind::Completion);
        assert_eq!(last.key_span, 8);
        assert_eq!(
            list.iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .count(),
            1
        );
        // 与整句 / 前缀词同文本的补全被去掉
        let words = [base.dict.entries().find(|e| e.text == "中华").unwrap().id];
        let deduped = assemble(
            &[],
            &rank_of(&base, b"zhonghua"),
            &words,
            8,
            &Lexicon::new(&base.dict, None),
        );
        assert!(deduped.iter().all(|c| c.kind != CandidateKind::Completion));
    }

    fn rank_of(base: &Base, keys: &[u8]) -> Vec<Ranked> {
        let config = EngineConfig::default();
        rank(
            &Scorer::for_base(base, &config),
            &config,
            keys,
            Context::Start,
        )
    }
}
