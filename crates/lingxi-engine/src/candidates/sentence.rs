//! 终点最优路径 → 整句候选：文本、覆盖、末词、音节边界（给 preedit）。
use lingxi_dict::{Dictionary, WordId};

use crate::lattice::{Lattice, Trace};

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

/// 终点路径按分数降序、按文本去重，最多 `limit` 条；没有键时为空。
pub fn sentences(lattice: &Lattice, dict: &Dictionary, keys: &[u8], limit: usize) -> Vec<Sentence> {
    let mut out: Vec<Sentence> = Vec::new();
    for trace in lattice.best_traces(usize::MAX) {
        let sentence = from_trace(&trace, dict, keys);
        if out.iter().any(|s| s.text == sentence.text) {
            continue;
        }
        out.push(sentence);
        if out.len() >= limit {
            break;
        }
    }
    out
}

fn from_trace(trace: &Trace<'_>, dict: &Dictionary, keys: &[u8]) -> Sentence {
    let mut text = String::new();
    let mut bounds = Vec::new();
    let mut word_count = 0;
    let mut last_word = None;
    for arc in &trace.arcs {
        match arc.word {
            Some(word) => {
                text.push_str(dict.text(word).unwrap_or(""));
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
    use crate::scorer::Context;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn built(base: &Base, scheme: &str, keys: &[u8]) -> Lattice {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(base, &config, keys, Context::Start);
        lattice
    }

    #[test]
    fn single_word_sentence_is_static_shaped() {
        let base = Base::from_dictionary(sample_dictionary());
        let lattice = built(&base, "xiaohe", b"hcde");
        let s = sentences(&lattice, &base.dict, b"hcde", 3);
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
        let s = sentences(&lattice, &base.dict, b"woaibeijing", 3);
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
        let s = sentences(&lattice, &base.dict, b"iu", 3);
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
        assert!(sentences(&lattice, &base.dict, b"", 3).is_empty());
    }
}
