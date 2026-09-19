//! 前缀候选：从起点 0 出发的所有格子查词，按覆盖长度、概率排序，按文本去重。
use std::collections::HashSet;

use lingxi_dict::{Dictionary, WordId};
use lingxi_pinyin::InputScheme;

use crate::config::EngineConfig;
use crate::dag::paths_from;

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub key_span: usize,
    pub syllables: usize,
    pub logp: f32,
    pub bounds: Vec<usize>,
}

pub fn rank(
    dict: &Dictionary,
    scheme: InputScheme,
    keys: &[u8],
    config: &EngineConfig,
) -> Vec<Ranked> {
    let mut ranked = Vec::new();
    for path in paths_from(
        scheme,
        keys,
        0,
        config.max_word_syllables,
        config.max_paths_per_start,
    ) {
        for word_id in dict.lookup(&path.specs) {
            if let Some(logp) = dict.logp(word_id) {
                ranked.push(Ranked {
                    word_id,
                    key_span: path.key_end(),
                    syllables: path.specs.len(),
                    logp,
                    bounds: path.bounds.clone(),
                });
            }
        }
    }
    ranked.sort_by(|a, b| {
        b.key_span
            .cmp(&a.key_span)
            .then(b.logp.total_cmp(&a.logp))
            .then(a.word_id.cmp(&b.word_id))
    });
    dedupe_by_text(dict, ranked)
}

fn dedupe_by_text(dict: &Dictionary, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut seen: HashSet<&str> = HashSet::new();
    ranked
        .into_iter()
        .filter(|r| dict.text(r.word_id).is_some_and(|text| seen.insert(text)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;

    const SAMPLE: &str = include_str!("../../../../assets/sample/sample.tsv");

    fn ranked(scheme: &str, keys: &[u8]) -> (Base, Vec<Ranked>) {
        let base = Base::from_tsv(SAMPLE).unwrap();
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        let ranked = rank(&base.dict, config.scheme, keys, &config);
        (base, ranked)
    }

    fn texts<'a>(base: &'a Base, ranked: &[Ranked]) -> Vec<&'a str> {
        ranked
            .iter()
            .map(|r| base.dict.text(r.word_id).unwrap())
            .collect()
    }

    #[test]
    fn longest_cover_first_then_probability() {
        let (base, ranked) = ranked("xiaohe", b"hcde");
        assert_eq!(
            texts(&base, &ranked),
            vec!["好的", "好得", "好", "号", "豪", "浩", "耗"]
        );
        assert_eq!(ranked[0].key_span, 4);
        assert_eq!(ranked[0].syllables, 2);
        assert_eq!(ranked[0].bounds, vec![2, 4]);
        assert_eq!(ranked[2].key_span, 2);
    }

    #[test]
    fn dedupes_by_text_keeping_longest_cover() {
        let (base, ranked) = ranked("quanpin", b"nihao");
        assert_eq!(texts(&base, &ranked), vec!["你好", "你", "泥"]);
        assert_eq!(ranked[1].key_span, 2);
    }

    #[test]
    fn ambiguous_split_is_ranked_by_probability() {
        let (base, ranked) = ranked("quanpin", b"xian");
        assert_eq!(
            texts(&base, &ranked),
            vec!["先", "想", "西安", "线", "西", "行"]
        );
        assert_eq!(ranked[2].syllables, 2);
    }

    #[test]
    fn no_candidates_for_unreadable_keys() {
        let (_, ranked) = ranked("quanpin", b"iu");
        assert!(ranked.is_empty());
    }
}
