//! 终点前 K 条路径 → 整句候选（spec §7.3 第 1 条）：文本、覆盖、末词、音节边界（给 preedit）。
//! 这 K 条也是 `SentenceScorer`（分期 4）的输入集合：重打分的接缝就在 `sentences` 的返回处。
use lingxi_dict::WordId;

use crate::lattice::{Lattice, Trace};
use crate::lexicon::Lexicon;

/// 一个音节（或一个占位键）的结束偏移；`raw` 表示来自占位弧。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Bound {
    pub end: usize,
    pub raw: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Sentence {
    pub text: String,
    pub score: f32,
    /// 路径上 `Exact` 边覆盖的键数：整句候选按 (它降序, 分数降序) 排。
    pub exact_keys: u16,
    pub key_span: usize,
    /// 整条路径只有一个词库词时是它的 id（候选退化为 `Static`）。
    pub single_word: Option<WordId>,
    /// 全是占位弧（候选是 `Raw`）。
    pub all_raw: bool,
    /// 末弧的词；末弧是占位弧则 `None`。
    pub last_word: Option<WordId>,
    pub word_count: usize,
    pub bounds: Vec<Bound>,
}

/// 终点路径按分数降序、按文本去重取前 `limit` 条，再按 (精确键数降序, 分数降序) 稳定排序：
/// 全精确整句先于含简拼、半音节、模糊音或纠错的整句。没有键时为空。
pub fn sentences(
    lattice: &Lattice,
    lexicon: &Lexicon<'_>,
    keys: &[u8],
    limit: usize,
) -> Vec<Sentence> {
    let mut out: Vec<Sentence> = Vec::new();
    for trace in lattice.best_traces(usize::MAX) {
        let sentence = from_trace(&trace, lexicon, keys);
        if out.iter().any(|s| s.text == sentence.text) {
            continue;
        }
        out.push(sentence);
        if out.len() >= limit {
            break;
        }
    }
    // 分期 4：SentenceScorer 在此对这 K 条重打分。
    out.sort_by(|a, b| {
        b.exact_keys
            .cmp(&a.exact_keys)
            .then(b.score.total_cmp(&a.score))
    });
    out
}

fn from_trace(trace: &Trace<'_>, lexicon: &Lexicon<'_>, keys: &[u8]) -> Sentence {
    let mut text = String::new();
    let mut bounds = Vec::new();
    let mut word_count = 0;
    let mut last_word = None;
    for arc in &trace.arcs {
        match arc.word {
            Some(word) => {
                text.push_str(lexicon.text(word).unwrap_or(""));
                word_count += 1;
                last_word = Some(word);
                bounds.extend(arc.bounds.iter().map(|&end| Bound { end, raw: false }));
            }
            None => {
                let raw = keys.get(arc.start..arc.end).unwrap_or(&[]);
                text.push_str(&String::from_utf8_lossy(raw));
                last_word = None;
                bounds.push(Bound {
                    end: arc.end,
                    raw: true,
                });
            }
        }
    }
    let single_word = match trace.arcs.as_slice() {
        [only] => only.word,
        _ => None,
    };
    Sentence {
        text,
        score: trace.score,
        exact_keys: trace.exact_keys,
        key_span: trace.arcs.last().map_or(0, |a| a.end),
        single_word,
        all_raw: trace.arcs.iter().all(|a| a.is_placeholder()),
        last_word,
        word_count,
        bounds,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::config::EngineConfig;
    use crate::scorer::{Context, Scorer};
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn built(base: &Base, scheme: &str, keys: &[u8]) -> Lattice {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(base, &config),
            &config,
            keys,
            Context::Start,
        );
        lattice
    }

    fn lex(base: &Base) -> Lexicon<'_> {
        Lexicon::new(&base.dict, None)
    }

    #[test]
    fn single_word_sentence_is_static_shaped() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "xiaohe", b"hcde");
        let s = sentences(&lattice, &lex(&base), b"hcde", 3);
        assert_eq!(s[0].text, "好的");
        assert!(s[0].single_word.is_some() && !s[0].all_raw);
        assert_eq!(s[0].key_span, 4);
        assert_eq!(s[0].word_count, 1);
        assert_eq!(
            s[0].bounds,
            vec![Bound { end: 2, raw: false }, Bound { end: 4, raw: false }]
        );
        // 按文本去重：好的 只出现一次，其后是 好得 / 好+的 之类
        assert!(s.iter().skip(1).all(|x| x.text != "好的"));
        assert!(s.len() <= 3);
    }

    #[test]
    fn multi_word_sentence_and_last_word() {
        let base = sample_base_with_lm();
        let lattice = built(&base, "quanpin", b"woaibeijing");
        let s = sentences(&lattice, &lex(&base), b"woaibeijing", 3);
        assert_eq!(s[0].text, "我爱北京");
        assert_eq!(s[0].single_word, None);
        assert_eq!(s[0].word_count, 3);
        let beijing = base.dict.entries().find(|e| e.text == "北京").unwrap().id;
        assert_eq!(s[0].last_word, Some(beijing));
        let ends: Vec<usize> = s[0].bounds.iter().map(|b| b.end).collect();
        assert_eq!(ends, vec![2, 4, 7, 11]);
    }

    #[test]
    fn raw_sentence_for_unreadable_keys() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "quanpin", b"iu");
        let s = sentences(&lattice, &lex(&base), b"iu", 3);
        assert_eq!(s.len(), 1);
        assert_eq!(s[0].text, "iu");
        assert!(s[0].all_raw && s[0].last_word.is_none() && s[0].single_word.is_none());
        assert_eq!(
            s[0].bounds,
            vec![Bound { end: 1, raw: true }, Bound { end: 2, raw: true }]
        );
    }

    #[test]
    fn empty_keys_give_no_sentence() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = Lattice::new(Context::Start);
        assert!(sentences(&lattice, &lex(&base), b"", 3).is_empty());
    }

    #[test]
    fn n_best_puts_more_exact_keys_first_then_score() {
        // 简拼惩罚置 0：「大道安的」（中间 d 是简拼）分最高，但精确键 6 < 7，排到最后
        let base = sample_base_with_lm();
        let config = EngineConfig {
            abbrev_penalty: 0.0,
            ..EngineConfig::new(InputScheme::QuanPin)
        };
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(
            &Scorer::for_base(&base, &config),
            &config,
            b"dadande",
            Context::Start,
        );
        let s = sentences(&lattice, &lex(&base), b"dadande", 3);
        let texts: Vec<&str> = s.iter().map(|x| x.text.as_str()).collect();
        assert_eq!(texts, ["大胆得", "大胆地", "大道安的"]);
        assert_eq!(
            s.iter().map(|x| x.exact_keys).collect::<Vec<_>>(),
            [7, 7, 6]
        );
        assert!(s[2].score > s[0].score && s[0].score >= s[1].score);
    }
}
