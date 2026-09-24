//! 前缀候选（spec §7.3 第 2 条）：从剩余键起点出发的每条音节路径查 base 与用户两本词典，按
//! (覆盖长, 每条边都是 Exact 的词在前, 转移分, id) 排序，按文本去重。分数是 `Scorer::prefix_score`：
//! 转移分（§7.2 同一套），base 词另加个人权重。
use std::collections::HashSet;

use lingxi_dict::WordId;

use crate::config::EngineConfig;
use crate::dag::paths_from;
use crate::lexicon::Lexicon;
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub key_span: usize,
    pub syllables: usize,
    pub exact: bool,
    pub score: f32,
}

pub fn rank(scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked> {
    let lexicon = scorer.lexicon();
    let mut ranked = Vec::new();
    for path in paths_from(
        config.scheme,
        &config.edge_options(),
        keys,
        0,
        config.max_word_syllables,
        config.max_paths_per_start,
    ) {
        let exact = path.spelling.is_exact();
        for word_id in lexicon.lookup(&path.specs, usize::MAX) {
            ranked.push(Ranked {
                word_id,
                key_span: path.key_end(),
                syllables: path.specs.len(),
                exact,
                score: scorer.prefix_score(ctx, word_id, &path.spelling),
            });
        }
    }
    ranked.sort_by(|a, b| {
        b.key_span
            .cmp(&a.key_span)
            .then(b.exact.cmp(&a.exact))
            .then(b.score.total_cmp(&a.score))
            .then(a.word_id.cmp(&b.word_id))
    });
    dedupe_by_text(&lexicon, ranked)
}

fn dedupe_by_text(lexicon: &Lexicon<'_>, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut seen: HashSet<&str> = HashSet::new();
    ranked
        .into_iter()
        .filter(|r| {
            lexicon
                .text(r.word_id)
                .is_some_and(|text| seen.insert(text))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};
    use lingxi_pinyin::InputScheme;

    fn ranked(base: &Base, scheme: &str, keys: &[u8], ctx: Context) -> Vec<Ranked> {
        let config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        rank(&Scorer::for_base(base, &config), &config, keys, ctx)
    }

    fn texts<'a>(base: &'a Base, ranked: &[Ranked]) -> Vec<&'a str> {
        ranked
            .iter()
            .map(|r| base.dict.text(r.word_id).unwrap())
            .collect()
    }

    #[test]
    fn longest_cover_first_then_probability() {
        let base = Base::from_dictionary(sample_dictionary());
        let r = ranked(&base, "xiaohe", b"hcde", Context::Start);
        assert_eq!(
            texts(&base, &r),
            vec!["好的", "好得", "好", "号", "豪", "浩", "耗"]
        );
        assert_eq!(r[0].key_span, 4);
        assert!(r[0].exact && r[0].syllables == 2);
    }

    #[test]
    fn exact_tier_precedes_abbreviated_matches() {
        let base = Base::from_dictionary(sample_dictionary());
        let r = ranked(&base, "quanpin", b"xian", Context::Start);
        assert_eq!(texts(&base, &r), vec!["先", "西安", "线", "想", "西", "行"]);
        assert!(r[0].exact && r[1].exact && r[2].exact && !r[3].exact);
        assert_eq!(r[1].syllables, 2);
    }

    #[test]
    fn context_bigram_reorders_within_a_tier() {
        let base = sample_base_with_lm();
        let wo = base.dict.entries().find(|e| e.text == "我").unwrap().id;
        let r = ranked(&base, "quanpin", b"xian", Context::Word(wo));
        // 我→线 -0.2 命中，先/西安 回退：线 升到精确层第一
        assert_eq!(&texts(&base, &r)[..3], ["线", "先", "西安"]);
    }

    #[test]
    fn no_candidates_for_unreadable_keys_or_empty() {
        let base = Base::from_dictionary(sample_dictionary());
        assert!(ranked(&base, "quanpin", b"iu", Context::Start).is_empty());
        assert!(ranked(&base, "quanpin", b"", Context::Start).is_empty());
    }

    #[test]
    fn correction_words_fall_into_the_second_tier() {
        // 开纠错：g→h 把 gao 纠成 hao，「好」等以纠错词出现，只进第二层；
        // 全精确的「高 gao」权重低于「好」，仍在第一层领先
        let base = Base::from_dictionary(sample_dictionary());
        let mut corrected = EngineConfig::new(InputScheme::QuanPin);
        corrected.correction_enabled = true;
        let r = rank(
            &Scorer::for_base(&base, &corrected),
            &corrected,
            b"gao",
            Context::Start,
        );
        assert_eq!(&texts(&base, &r)[..6], ["高", "好", "号", "豪", "浩", "耗"]);
        assert!(r[0].exact);
        assert!(r[1..].iter().all(|x| !x.exact));
        // 默认关纠错：没有这些候选
        assert!(!texts(&base, &ranked(&base, "quanpin", b"gao", Context::Start)).contains(&"好"));
    }
}
