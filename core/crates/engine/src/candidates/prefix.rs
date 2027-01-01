//! 前缀候选与补全的来源内归并：保留不同覆盖、身份及评分证据供装配层统一排序、按文本去重。
//! 分数是 `Scorer::prefix_score`：转移分（§7.2 同一套），base 词另加个人权重。
use dict::WordId;

use crate::config::EngineConfig;
use crate::constants::CORRECTION_LOOKUPS;
use crate::dag::{SpanPath, paths_from, shuangpin_fallback_paths_from};
use crate::lattice::Lattice;
use crate::lexicon::{Lexicon, is_user};
use crate::scorer::{Context, Scorer};

#[derive(Clone, Debug, PartialEq)]
pub struct Ranked {
    pub word_id: WordId,
    pub correction: u8,
    pub key_span: usize,
    pub syllables: usize,
    pub added_syllables: usize,
    /// 路径上每条边都是 `Exact`（第一层）。
    pub exact: bool,
    /// 完整匹配：前缀词为真；补全词为假（它的键长于已输入部分，spec §7.3 R2）。
    pub complete: bool,
    pub score: f32,
}

impl Ranked {
    /// 「用户词」排序项 = `is_user && all_exact`（R3）：经模糊音 / 纠错到达的用户词不享有优先。
    pub fn user_first(&self) -> bool {
        is_user(self.word_id) && self.exact
    }
}

/// 前缀候选，在来源内排序并去除相同证据；文本去重由装配层完成。
pub fn rank(scorer: &Scorer<'_>, config: &EngineConfig, keys: &[u8], ctx: Context) -> Vec<Ranked> {
    merge(
        rank_paths(
            scorer,
            paths_from(
                config.scheme.clone(),
                &config.edge_options(),
                keys,
                0,
                config.max_word_syllables,
                config.max_paths_per_start,
            ),
            ctx,
            config,
        ),
        &scorer.lexicon(),
    )
}

/// Reuse correction words already admitted by the endpoint's shared search budget.
/// The caller merges these proofs with completions in a single stable sort.
pub(crate) fn prefixes_with_lattice(
    scorer: &Scorer<'_>,
    config: &EngineConfig,
    keys: &[u8],
    ctx: Context,
    lattice: &Lattice,
) -> Vec<Ranked> {
    let mut options = config.edge_options();
    options.correction = false;
    let mut ranked = rank_paths(
        scorer,
        paths_from(
            config.scheme.clone(),
            &options,
            keys,
            0,
            config.max_word_syllables,
            config.max_paths_per_start,
        ),
        ctx,
        config,
    );
    ranked.extend(lattice.corrected_prefixes().filter_map(|arc| {
        let word_id = arc.word?;
        Some(Ranked {
            word_id,
            correction: arc.spelling.correction,
            key_span: arc.end,
            syllables: arc.bounds.len(),
            added_syllables: 0,
            exact: false,
            complete: true,
            score: scorer.prefix_score(ctx, word_id, &arc.spelling),
        })
    }));
    ranked
}

/// 双拼零中文候选后的单键简拼查询；复用正常前缀候选的查词、评分和归并。
pub fn shuangpin_fallback_rank(
    scorer: &Scorer<'_>,
    config: &EngineConfig,
    keys: &[u8],
    ctx: Context,
) -> Vec<Ranked> {
    merge(
        rank_paths(
            scorer,
            shuangpin_fallback_paths_from(
                config.scheme.clone(),
                keys,
                0,
                config.max_word_syllables,
                config.max_paths_per_start,
            ),
            ctx,
            config,
        ),
        &scorer.lexicon(),
    )
}

fn rank_paths(
    scorer: &Scorer<'_>,
    paths: Vec<SpanPath>,
    ctx: Context,
    config: &EngineConfig,
) -> Vec<Ranked> {
    let lexicon = scorer.lexicon();
    let mut ranked = Vec::new();
    let mut correction_lookups = 0;
    for path in paths {
        let exact = path.spelling.is_exact();
        let limit = if path.spelling.correction != 0 {
            if correction_lookups >= CORRECTION_LOOKUPS {
                continue;
            }
            correction_lookups += 1;
            crate::lattice::arcs::span_limit(&path.spelling, config)
        } else {
            usize::MAX
        };
        let hits = if limit == usize::MAX {
            lexicon.unranked_hits(&path.specs)
        } else {
            lexicon.lookup(&path.specs, limit)
        };
        for word_id in hits {
            ranked.push(Ranked {
                correction: path.spelling.correction,
                word_id,
                key_span: path.key_end(),
                syllables: path.specs.len(),
                added_syllables: 0,
                exact,
                complete: true,
                score: scorer.prefix_score(ctx, word_id, &path.spelling),
            });
        }
    }
    // Callers merge after all of their evidence sources have been added.
    ranked
}

/// 来源内排序仅安排枚举顺序；不丢弃同文本的不同覆盖、词库身份或评分证据。
pub fn merge(mut ranked: Vec<Ranked>, lexicon: &Lexicon<'_>) -> Vec<Ranked> {
    ranked.sort_by(|a, b| {
        b.key_span
            .cmp(&a.key_span)
            .then(b.complete.cmp(&a.complete))
            .then(b.exact.cmp(&a.exact))
            .then(a.correction.cmp(&b.correction))
            .then(b.user_first().cmp(&a.user_first()))
            .then(b.score.total_cmp(&a.score))
            .then(a.word_id.cmp(&b.word_id))
    });
    dedupe_sorted_evidence(lexicon, ranked)
}

// Every identity field except syllable count participates in the preceding sort.
// Keep the first proof for each syllable count within an equal-key group; distinct
// counts may be interleaved, so adjacent-only deduplication would lose the contract.
fn dedupe_sorted_evidence(lexicon: &Lexicon<'_>, ranked: Vec<Ranked>) -> Vec<Ranked> {
    let mut previous = None;
    let mut syllables = Vec::new();
    ranked
        .into_iter()
        .filter(|r| {
            if lexicon.text(r.word_id).is_none() {
                return false;
            }
            let key = (
                r.word_id,
                r.key_span,
                r.exact,
                r.correction,
                r.complete,
                r.score.to_bits(),
            );
            if previous != Some(key) {
                previous = Some(key);
                syllables.clear();
            }
            if syllables.contains(&r.syllables) {
                return false;
            }
            syllables.push(r.syllables);
            true
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::base::Base;
    use crate::learner::Learner;
    use crate::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
    use pinyin::InputScheme;

    #[test]
    fn dedupe_retains_first_interleaved_syllable_count_proofs() {
        let base = Base::from_dictionary(sample_dictionary());
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_base(&base, &config);
        let first = Ranked {
            word_id: 0,
            correction: 0,
            key_span: 2,
            syllables: 1,
            added_syllables: 11,
            exact: true,
            complete: true,
            score: 0.0,
        };
        let different_count = Ranked {
            syllables: 2,
            added_syllables: 22,
            ..first.clone()
        };
        let duplicate = Ranked {
            added_syllables: 99,
            ..first.clone()
        };
        for (input, expected) in [
            (
                vec![first.clone(), different_count.clone(), duplicate.clone()],
                vec![first.clone(), different_count.clone()],
            ),
            (
                vec![different_count.clone(), first.clone(), duplicate.clone()],
                vec![different_count.clone(), first.clone()],
            ),
            (
                vec![duplicate.clone(), different_count.clone(), first.clone()],
                vec![duplicate, different_count],
            ),
        ] {
            assert_eq!(merge(input, &scorer.lexicon()), expected);
        }
    }

    fn ranked(base: &Base, scheme: &str, keys: &[u8], ctx: Context) -> Vec<Ranked> {
        let mut config = EngineConfig::new(InputScheme::by_name(scheme).unwrap());
        config.correction_enabled = false;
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
        assert_eq!(&texts(&base, &r)[..3], ["先", "西安", "线"]);
        assert!(r[..3].iter().all(|item| item.exact));
        assert!(
            r[3..]
                .iter()
                .filter(|item| item.key_span == 4)
                .all(|item| !item.exact)
        );
        assert!(texts(&base, &r).contains(&"想") && texts(&base, &r).contains(&"行"));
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
    fn fallback_rank_uses_existing_dictionary_and_context_scoring() {
        let base = Base::from_dictionary(
            dict::Dictionary::parse_tsv("我\two\t1\n阿婆\ta po\t100\n阿潘\ta pan\t900\n").unwrap(),
        );
        let config = EngineConfig::new(InputScheme::by_name("xiaohe").unwrap());
        let scorer = Scorer::for_base(&base, &config);
        let start = shuangpin_fallback_rank(&scorer, &config, b"ap", Context::Start);
        assert_eq!(texts(&base, &start), ["阿潘", "阿婆"]);
        assert!(start.iter().all(|item| !item.exact && item.key_span == 2));

        let wo = base
            .dict
            .entries()
            .find(|entry| entry.text == "我")
            .unwrap()
            .id;
        let learner = FakeLearner {
            bigrams: std::collections::HashMap::from([(("我".into(), "阿婆".into()), (0.0, 1.0))]),
            ..FakeLearner::default()
        };
        let scorer = with_user(&base, &learner, &config);
        let after_wo = shuangpin_fallback_rank(&scorer, &config, b"ap", Context::Word(wo));
        assert_eq!(texts(&base, &after_wo), ["阿婆", "阿潘"]);

        let quanpin = EngineConfig::new(InputScheme::QuanPin);
        let scorer = Scorer::for_base(&base, &quanpin);
        assert!(shuangpin_fallback_rank(&scorer, &quanpin, b"ap", Context::Start).is_empty());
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

    fn with_user<'a>(
        base: &'a Base,
        learner: &'a FakeLearner,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        let learner: &dyn Learner = learner;
        Scorer::for_engine(base, Some(learner), config)
    }

    #[test]
    fn exact_user_words_lead_their_span_but_not_via_correction() {
        let base = Base::from_dictionary(sample_dictionary());
        let learner = FakeLearner {
            user: Some(user_dictionary(&[("豪的", "hao de")])),
            ..FakeLearner::default()
        };
        let config = EngineConfig::new(InputScheme::QuanPin);
        let scorer = with_user(&base, &learner, &config);
        let r = rank(&scorer, &config, b"haode", Context::Start);
        let lexicon = scorer.lexicon();
        let texts: Vec<&str> = r.iter().map(|x| lexicon.text(x.word_id).unwrap()).collect();
        // R3：同覆盖键数的第一层里用户词先于非用户词，哪怕它的分最低
        assert_eq!(&texts[..3], ["豪的", "好的", "好得"]);
        assert!(r[0].user_first() && !r[1].user_first());
        // 「纠错候选失去优先权」：经 g→h 纠错到达的用户词在第二层、按分数排
        let mut corrected = config;
        corrected.correction_enabled = true;
        let scorer = with_user(&base, &learner, &corrected);
        let r = rank(&scorer, &corrected, b"gaode", Context::Start);
        let lexicon = scorer.lexicon();
        let pos = |t: &str| {
            r.iter()
                .position(|x| lexicon.text(x.word_id) == Some(t))
                .unwrap()
        };
        assert!(pos("好的") < pos("豪的"));
        assert!(!r[pos("豪的")].user_first());
    }

    #[test]
    fn merge_puts_completions_right_after_complete_words_of_the_same_span() {
        let base = Base::from_dictionary(sample_dictionary());
        let lexicon = Lexicon::new(&base.dict, None);
        let id = |t: &str| base.dict.entries().find(|e| e.text == t).unwrap().id;
        let item = |t: &str, key_span, complete, score| Ranked {
            correction: 0,
            word_id: id(t),
            key_span,
            syllables: 2,
            added_syllables: 0,
            exact: true,
            complete,
            score,
        };
        let merged = merge(
            vec![
                item("中", 5, true, -1.0),
                item("中华人民共和国", 8, false, 0.0),
                item("中华", 8, true, -9.0),
                // 同文本补全的覆盖证据保留，待装配层统一比较。
                item("中华", 8, false, 5.0),
                // 完整匹配但非全 Exact：仍先于全 Exact 的补全（完整匹配先于全 Exact）
                Ranked {
                    correction: 0,
                    exact: false,
                    ..item("人民", 8, true, 10.0)
                },
            ],
            &lexicon,
        );
        let texts: Vec<&str> = merged
            .iter()
            .map(|r| lexicon.text(r.word_id).unwrap())
            .collect();
        assert_eq!(texts, ["中华", "人民", "中华", "中华人民共和国", "中"]);
        assert!(merged[0].complete && merged[1].complete && !merged[2].complete);
        assert!(!merged[1].exact && merged[2].exact);
    }
}
