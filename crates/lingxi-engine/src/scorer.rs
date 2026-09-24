//! 转移分（spec §7.2）：一处定义，束搜索、前缀候选与 explain 共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 回退惩罚；无模型：一元。
//! 再加拼写惩罚：路径上各类非精确边的条数 × 各自惩罚（占位弧不参与）。
use lingxi_dict::WordId;
use lingxi_lm::LanguageModel;

use crate::base::Base;
use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::arcs::Arc;
use crate::lexicon::Lexicon;

/// 词 id 越界（词库损坏）时的一元下限：量化范围是 [-20, 0]，-40 比任何真实值都低。
pub const MISSING_LOGP: f32 = -40.0;

/// 转移的前文：句首查 `SSUC`；前词已知查它的后继行。无语言模型时两者都退化为一元。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Context {
    Start,
    Word(WordId),
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Transition {
    pub unigram: f32,
    /// 含拼写惩罚的转移分。
    pub score: f32,
    pub bigram_hit: bool,
    /// 拼写惩罚（≤ 0，已计入 `score`）。
    pub spelling: f32,
}

/// 四个拼写惩罚（奈特），来自 `EngineConfig`。
#[derive(Clone, Copy, Debug, PartialEq)]
struct Penalties {
    abbrev: f32,
    partial: f32,
    fuzzy: f32,
    correction: f32,
}

pub struct Scorer<'a> {
    lexicon: Lexicon<'a>,
    lm: Option<&'a LanguageModel>,
    backoff_penalty: f32,
    penalties: Penalties,
}

impl<'a> Scorer<'a> {
    pub fn new(
        lexicon: Lexicon<'a>,
        lm: Option<&'a LanguageModel>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        Scorer {
            lexicon,
            lm,
            backoff_penalty: config.backoff_penalty,
            penalties: Penalties {
                abbrev: config.abbrev_penalty,
                partial: config.partial_penalty,
                fuzzy: config.fuzzy_penalty,
                correction: config.correction_penalty,
            },
        }
    }

    /// 只有基座、没有用户词典的计分器。
    pub fn for_base(base: &'a Base, config: &EngineConfig) -> Scorer<'a> {
        Scorer::new(Lexicon::new(&base.dict, None), base.lm.as_ref(), config)
    }

    /// 打分所查的两本词典；词图取词、整句文本与前缀候选都经它。
    pub fn lexicon(&self) -> Lexicon<'a> {
        self.lexicon
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    pub fn unigram(&self, word: WordId) -> f32 {
        self.lexicon.base.logp(word).unwrap_or(MISSING_LOGP)
    }

    /// `abbrev × ABBREV_PENALTY + partial × PARTIAL_PENALTY + fuzzy × FUZZY_PENALTY +
    /// correction × CORRECTION_PENALTY`（spec §7.2）；按条数线性累加，不看位置。
    /// 全精确时直接返回 +0.0：`0 × 负惩罚` 得 −0.0，explain 会打印「-0.00」。
    pub fn spelling_penalty(&self, spelling: &SpellingStats) -> f32 {
        if spelling.is_exact() {
            return 0.0;
        }
        let p = self.penalties;
        f32::from(spelling.abbrev) * p.abbrev
            + f32::from(spelling.partial) * p.partial
            + f32::from(spelling.fuzzy) * p.fuzzy
            + f32::from(spelling.correction) * p.correction
    }

    /// 一个词在前文 `ctx` 下、读自拼写统计为 `spelling` 的格子时的分数拆解。前缀候选
    /// （没有弧）直接调它；束搜索经 `transition`。
    pub fn breakdown(&self, ctx: Context, word: WordId, spelling: &SpellingStats) -> Transition {
        let unigram = self.unigram(word);
        let penalty = self.spelling_penalty(spelling);
        let hit = self.lm.and_then(|lm| match ctx {
            Context::Start => lm.start_bigram(word),
            Context::Word(prev) => lm.bigram(prev, word),
        });
        let (base, bigram_hit) = match (self.lm, hit) {
            (None, _) => (unigram, false),
            (Some(_), Some(score)) => (score, true),
            (Some(_), None) => (unigram + self.backoff_penalty, false),
        };
        Transition {
            unigram,
            score: base + penalty,
            bigram_hit,
            spelling: penalty,
        }
    }

    /// 走这条弧的转移分：词弧 = `breakdown(ctx, 词, &arc.spelling).score`；占位弧 = 它存的占位分，
    /// 不参与拼写惩罚。
    pub fn transition(&self, ctx: Context, arc: &Arc) -> f32 {
        match arc.word {
            Some(word) => self.breakdown(ctx, word, &arc.spelling).score,
            None => arc.logp,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lattice::arcs::placeholder;
    use crate::testkit::{sample_base_with_lm, sample_dictionary};

    fn id(base: &Base, text: &str) -> WordId {
        base.dict.entries().find(|e| e.text == text).unwrap().id
    }

    fn plain() -> Base {
        Base::from_dictionary(sample_dictionary())
    }

    fn word_arc(word: WordId, spelling: SpellingStats) -> Arc {
        Arc {
            start: 0,
            end: 2,
            word: Some(word),
            spelling,
            tail: false,
            bounds: vec![2],
            logp: 0.0,
        }
    }

    fn exact() -> SpellingStats {
        SpellingStats {
            exact_keys: 2,
            ..SpellingStats::default()
        }
    }

    #[test]
    fn bigram_hit_start_row_and_backoff() {
        let base = sample_base_with_lm();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let (wo, xian, xian2) = (id(&base, "我"), id(&base, "线"), id(&base, "先"));
        assert!(scorer.has_model());
        let start = scorer.transition(Context::Start, &word_arc(wo, exact()));
        assert!((start + 1.0).abs() < 0.01);
        let hit = scorer.breakdown(Context::Word(wo), xian, &exact());
        assert!(hit.bigram_hit && (hit.score + 0.2).abs() < 0.01);
        assert_eq!(hit.spelling, 0.0);
        let miss = scorer.breakdown(Context::Word(wo), xian2, &exact());
        assert!(!miss.bigram_hit);
        assert!((miss.score - (scorer.unigram(xian2) - 4.0)).abs() < 1e-6);
        assert!((miss.unigram - base.dict.logp(xian2).unwrap()).abs() < 1e-6);
    }

    #[test]
    fn spelling_penalty_is_linear_in_edge_counts() {
        let base = plain();
        let config = EngineConfig {
            abbrev_penalty: -1.0,
            partial_penalty: -10.0,
            fuzzy_penalty: -100.0,
            correction_penalty: -1000.0,
            ..EngineConfig::default()
        };
        let scorer = Scorer::for_base(&base, &config);
        let stats = SpellingStats {
            abbrev: 2,
            partial: 1,
            fuzzy: 3,
            correction: 1,
            exact_keys: 9,
        };
        assert_eq!(scorer.spelling_penalty(&stats), -1312.0);
        assert_eq!(scorer.spelling_penalty(&exact()), 0.0);
        // 是 +0.0 而不是 0 × 负惩罚得到的 −0.0：explain 不打印「-0.00」，`total_cmp` 也不区分
        assert!(scorer.spelling_penalty(&exact()).is_sign_positive());
        let d = EngineConfig::default();
        let defaults = Scorer::for_base(&base, &d);
        let one_each = SpellingStats {
            abbrev: 1,
            partial: 1,
            fuzzy: 1,
            correction: 1,
            exact_keys: 0,
        };
        let sum = d.abbrev_penalty + d.partial_penalty + d.fuzzy_penalty + d.correction_penalty;
        assert!((defaults.spelling_penalty(&one_each) - sum).abs() < 1e-5);
    }

    #[test]
    fn transition_adds_the_spelling_penalty_to_the_word_score() {
        let base = sample_base_with_lm();
        let config = EngineConfig::default();
        let scorer = Scorer::for_base(&base, &config);
        let wo = id(&base, "我");
        let abbrev = SpellingStats {
            abbrev: 1,
            ..SpellingStats::default()
        };
        let plain = scorer.transition(Context::Start, &word_arc(wo, exact()));
        let penalised = scorer.transition(Context::Start, &word_arc(wo, abbrev));
        assert!((penalised - (plain + config.abbrev_penalty)).abs() < 1e-5);
        let t = scorer.breakdown(Context::Start, wo, &abbrev);
        assert!((t.spelling - config.abbrev_penalty).abs() < 1e-6);
        assert!((t.score - penalised).abs() < 1e-6);
    }

    #[test]
    fn placeholder_arc_scores_its_stored_value_without_penalty() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        assert_eq!(
            scorer.transition(Context::Start, &placeholder(1, -30.0)),
            -30.0
        );
    }

    #[test]
    fn without_model_transition_is_unigram() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let wo = id(&base, "我");
        assert!(!scorer.has_model());
        let arc = word_arc(wo, exact());
        assert_eq!(
            scorer.transition(Context::Start, &arc),
            base.dict.logp(wo).unwrap()
        );
        assert_eq!(
            scorer.transition(Context::Word(3), &arc),
            base.dict.logp(wo).unwrap()
        );
    }

    #[test]
    fn missing_word_gets_floor_not_panic() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        assert_eq!(scorer.unigram(9999), MISSING_LOGP);
        assert_eq!(
            scorer.transition(Context::Start, &word_arc(9999, exact())),
            MISSING_LOGP
        );
    }

    #[test]
    fn exposes_the_lexicon_it_scores_with() {
        let base = plain();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        assert_eq!(scorer.lexicon().text(0), Some("啊"));
        assert!(scorer.lexicon().user.is_none());
    }
}
