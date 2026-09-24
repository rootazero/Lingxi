//! 候选列表（spec §7.3）：整句 K 条（单词退化为 `Static`，全占位为 `Raw`）→ 前缀与补全的统一归并
//! 结果（`merge` 已排好），全表按文本去重（先出现者保留）。分页与首帧截断由 `Engine` 做。
use std::collections::HashSet;

use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::Sentence;
use crate::lexicon::Lexicon;
use crate::types::{Candidate, CandidateKind, TextRef};

pub fn assemble(
    sentences: &[Sentence],
    ranked: &[Ranked],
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
            kind: ranked_kind(r),
        });
    }
    out
}

/// 补全（非完整匹配）→ `Completion`；单音节 → `Char`；其余 → `Word`。
fn ranked_kind(r: &Ranked) -> CandidateKind {
    if !r.complete {
        CandidateKind::Completion
    } else if r.syllables == 1 {
        CandidateKind::Char
    } else {
        CandidateKind::Word
    }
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
    use crate::candidates::prefix::{merge, rank};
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
        let mut pool = rank(&scorer, &config, keys, Context::Start);
        pool.extend(completions(&lattice, &scorer, &config));
        assemble(&s, &merge(pool, &lexicon), &lexicon)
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
    fn completions_follow_same_span_words_and_precede_shorter_ones() {
        let base = sample_base_with_lm();
        let list = list(&base, "quanpin", b"zhonghua");
        let index = list
            .iter()
            .position(|c| c.kind == CandidateKind::Completion)
            .unwrap();
        assert_eq!(text(&base, &list[index]), "中华人民共和国");
        assert_eq!(list[index].key_span, 8);
        // R2：紧跟同覆盖键数（8）的完整候选之后，先于覆盖更短的词
        let same_span = list
            .iter()
            .take_while(|c| c.key_span == 8 && c.kind != CandidateKind::Completion)
            .count();
        assert_eq!(index, same_span);
        assert!(list[index + 1..].iter().all(|c| c.key_span < 8));
        assert_eq!(
            list.iter()
                .filter(|c| c.kind == CandidateKind::Completion)
                .count(),
            1
        );
    }
}
