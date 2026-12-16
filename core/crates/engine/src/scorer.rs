//! 转移分（spec §7.2）：一处定义，束搜索、前缀候选、补全与 explain 共用。
//! 有语言模型：命中 bigram（句首查 `SSUC`）取其值，否则一元 + 可配置回退项（默认中性）；无模型：一元。用户词的
//! 一元是 `user_unigram_floor + weight(text)`（lm 查不到用户词 id，自然走回退）。挂了 learner
//! 时，前词已知或句首（前文 `<s>`）都再与个人 n-gram 在概率域插值（spec §8.2）。最后加拼写惩罚：
//! 路径上各类非精确边的条数 × 各自惩罚（占位弧不参与）。
use std::cell::{Cell, RefCell};
use std::collections::HashMap;

use dict::WordId;
use lm::LanguageModel;
use pinyin::SyllableSpec;

use crate::base::Base;
use crate::config::EngineConfig;
use crate::dag::SpellingStats;
use crate::lattice::arcs::Arc;
use crate::learner::{Learner, SENTENCE_START};
use crate::lexicon::{Lexicon, is_domain, is_user};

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
    /// 含个人插值与拼写惩罚的转移分。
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

#[derive(Clone, Copy)]
pub struct Scorer<'a> {
    lexicon: Lexicon<'a>,
    lm: Option<&'a LanguageModel>,
    learner: Option<&'a dyn Learner>,
    backoff_penalty: f32,
    character_backoff_penalty: f32,
    user_unigram_floor: f32,
    penalties: Penalties,
    /// The committed context word (last commit or committed segment) and the memo for its
    /// joined-word evidence; `None` outside the engine, so the evidence is engine-only.
    joined: Option<(WordId, &'a JoinedWords)>,
    joined_enabled: bool,
}

/// Continuations of one committed context word, built once per context: the remainder text of
/// every dictionary word that starts with it, with that remainder's syllables and
/// `ln P(rest | prev)`. The engine owns it so a commit costs one prefix lookup and every lattice
/// arc afterwards costs one hash probe.
/// Remainder text → (remainder syllables, `ln P(remainder | context word)`).
type Continuations = HashMap<Box<str>, (Box<[u16]>, f32)>;

#[derive(Debug, Default)]
pub struct JoinedWords {
    prev: Cell<Option<WordId>>,
    table: RefCell<Continuations>,
}

impl JoinedWords {
    fn get(
        &self,
        prev: WordId,
        text: &str,
        build: impl FnOnce(&mut Continuations),
    ) -> Option<(Box<[u16]>, f32)> {
        if self.prev.get() != Some(prev) {
            let mut table = self.table.borrow_mut();
            table.clear();
            build(&mut table);
            self.prev.set(Some(prev));
        }
        self.table.borrow().get(text).cloned()
    }
}

impl<'a> Scorer<'a> {
    pub fn new(
        lexicon: Lexicon<'a>,
        lm: Option<&'a LanguageModel>,
        learner: Option<&'a dyn Learner>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        Scorer {
            lexicon,
            lm,
            learner,
            backoff_penalty: config.backoff_penalty,
            character_backoff_penalty: config.character_backoff_penalty,
            user_unigram_floor: config.user_unigram_floor,
            penalties: Penalties {
                abbrev: config.abbrev_penalty,
                partial: config.partial_penalty,
                fuzzy: config.fuzzy_penalty,
                correction: config.correction_penalty,
            },
            joined: None,
            joined_enabled: config.joined_word_context,
        }
    }

    /// Enables joined-word evidence for transitions out of `committed`, memoised in `memo`.
    pub fn with_joined_words(self, committed: Option<WordId>, memo: &'a JoinedWords) -> Scorer<'a> {
        Scorer {
            joined: committed
                .filter(|_| self.joined_enabled)
                .map(|word| (word, memo)),
            ..self
        }
    }

    /// 只有基座、没有学习层的计分器。
    pub fn for_base(base: &'a Base, config: &EngineConfig) -> Scorer<'a> {
        Scorer::for_engine(base, None, config)
    }

    /// 引擎用：用户词典取自 learner（没有可见用户词时 `None`）。
    pub fn for_engine(
        base: &'a Base,
        learner: Option<&'a dyn Learner>,
        config: &EngineConfig,
    ) -> Scorer<'a> {
        let user = learner.and_then(|l| l.user_words());
        Scorer::new(
            Lexicon::with_domain(&base.dict, base.domain.as_ref(), user),
            base.lm.as_ref(),
            learner,
            config,
        )
    }

    /// 打分所查的两本词典；词图取词、整句文本与前缀候选都经它。
    pub fn lexicon(&self) -> Lexicon<'a> {
        self.lexicon
    }

    pub fn has_model(&self) -> bool {
        self.lm.is_some()
    }

    /// base 词：词库一元；用户词：`user_unigram_floor + weight(text)`；查不到：`MISSING_LOGP`。
    pub fn unigram(&self, word: WordId) -> f32 {
        if is_user(word) {
            return match self.lexicon.text(word) {
                Some(text) => self.user_unigram_floor + self.weight(text),
                None => MISSING_LOGP,
            };
        }
        if is_domain(word) {
            // 领域词有自己的词典与一元表（同一份 counts 算出，量纲一致）；
            // 越界 / 没挂领域词典时退回下限，不借 base 的同下标词打分。
            return self.lexicon.logp(word).unwrap_or(MISSING_LOGP);
        }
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

    /// 一个词在前文 `ctx` 下、读自拼写统计为 `spelling` 的格子时的分数拆解（spec §7.2、§8.2）。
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
            (Some(_), None) => (
                unigram
                    + self
                        .character_backoff(ctx, word)
                        .unwrap_or(self.backoff_penalty),
                false,
            ),
        };
        let base = match (self.lm, ctx, self.joined) {
            (Some(_), Context::Word(prev), Some((committed, memo))) if prev == committed => self
                .joined_word(prev, word, memo)
                .map_or(base, |joined| log_add(base, joined)),
            _ => base,
        };
        Transition {
            unigram,
            score: self.personal(ctx, word, base) + penalty,
            bigram_hit,
            spelling: penalty,
        }
    }

    /// 前缀候选与补全的排序分（spec §7.3、§8.2 用途 (b)）：转移分，base 词另加 `weight(text)`；
    /// 用户词的一元已含 weight，不再加。
    pub fn prefix_score(&self, ctx: Context, word: WordId, spelling: &SpellingStats) -> f32 {
        let score = self.breakdown(ctx, word, spelling).score;
        if is_user(word) {
            return score;
        }
        score
            + self
                .lexicon
                .text(word)
                .map_or(0.0, |text| self.weight(text))
    }

    /// How much personal learning moves this word's prefix score; zero without a learner.
    pub fn learning_lift(&self, ctx: Context, word: WordId) -> f32 {
        let spelling = SpellingStats::default();
        let unlearned = Scorer {
            learner: None,
            ..*self
        };
        self.prefix_score(ctx, word, &spelling) - unlearned.prefix_score(ctx, word, &spelling)
    }

    /// 走这条弧的转移分：词弧 = `breakdown(ctx, 词, &arc.spelling).score`；占位弧 = 它存的占位分，
    /// 不参与拼写惩罚。
    pub fn transition(&self, ctx: Context, arc: &Arc) -> f32 {
        match arc.word {
            Some(word) => self.breakdown(ctx, word, &arc.spelling).score,
            None => arc.logp,
        }
    }

    /// 学习层给的个人权重；NaN 或无穷一律当 0（与 `mix` 同样不信任学习层的数）。
    fn weight(&self, text: &str) -> f32 {
        self.learner
            .map(|learner| learner.weight(text))
            .filter(|weight| weight.is_finite())
            .unwrap_or(0.0)
    }

    /// `ln P(word | prev)` from the dictionary word that `prev` and `word` spell together when a
    /// commit boundary split it (有空|吗 → 有空吗, 红绿|灯 → 红绿灯). The corpus counts such text as
    /// one token, so the static bigram never sees the pair; the joined word's own frequency restores
    /// it as `c(PW) / (c(P) + c(PW))`. The remainder must also match `word`'s syllables, so a
    /// heteronym typed with another reading gets nothing. Base words only: user and domain ids have
    /// no comparable counts.
    fn joined_word(&self, prev: WordId, word: WordId, memo: &JoinedWords) -> Option<f32> {
        if is_user(prev) || is_domain(prev) || is_user(word) || is_domain(word) {
            return None;
        }
        let base = self.lexicon.base;
        let (key, logp) = memo.get(prev, base.text(word)?, |table| {
            self.joined_continuations(prev, table)
        })?;
        (base.key_of(word)?.as_slice() == &*key).then_some(logp)
    }

    fn joined_continuations(&self, prev: WordId, table: &mut Continuations) {
        let base = self.lexicon.base;
        let (Some(left), Some(key), Some(head)) =
            (base.text(prev), base.key_of(prev), base.logp(prev))
        else {
            return;
        };
        let room = JOINED_WORD_MAX_CHARS.saturating_sub(left.chars().count());
        let specs: Vec<SyllableSpec> = key.iter().copied().map(SyllableSpec::exact).collect();
        if room == 0 {
            return;
        }
        for id in base.lookup_prefix(&specs, JOINED_CONTINUATIONS) {
            let (Some(text), Some(whole), Some(full)) =
                (base.text(id), base.logp(id), base.key_of(id))
            else {
                continue;
            };
            let Some(rest) = text.strip_prefix(left).filter(|rest| !rest.is_empty()) else {
                continue;
            };
            if rest.chars().count() <= room {
                table
                    .entry(rest.into())
                    .or_insert_with(|| (full[key.len()..].into(), whole - log_add(head, whole)));
            }
        }
    }

    /// Character evidence is a separate backoff, never a synthetic word-bigram hit.
    fn character_backoff(&self, ctx: Context, word: WordId) -> Option<f32> {
        if is_user(word) {
            return None;
        }
        let lm = self.lm?;
        let mut chars = self.lexicon.text(word)?.chars();
        let next = chars.next()?;
        let second = chars.next();
        match ctx {
            Context::Start => lm.character_start(next),
            Context::Word(prev) if !is_user(prev) => {
                let previous = self.lexicon.text(prev)?.chars().next_back()?;
                lm.character_transition(previous, next, second, self.character_backoff_penalty)
            }
            Context::Word(_) => None,
        }
    }

    /// 个人 n-gram 插值：前词已知或句首（前文 `<s>`），且 learner 给出 (logp, μ) 时
    /// `ln((1−μ)·e^base + μ·e^logp)`，否则原样。v1 只传一个前词（`Context` 只有一个前词，三元停放
    /// 分期 5，spec §13）；句首传 `SENTENCE_START`（2026-09-24 修订（分期 4，句首上下文））。
    fn personal(&self, ctx: Context, word: WordId, base: f32) -> f32 {
        let Some(learner) = self.learner else {
            return base;
        };
        let prev_text = match ctx {
            Context::Start => Some(SENTENCE_START),
            Context::Word(prev) => self.lexicon.text(prev),
        };
        let (Some(prev_text), Some(text)) = (prev_text, self.lexicon.text(word)) else {
            return base;
        };
        match learner.personal_log_prob(&[prev_text], text) {
            Some((logp, mu)) => mix(base, logp, mu),
            None => base,
        }
    }
}

/// Longest dictionary word the joined-word evidence looks up; longer joins are names and idioms
/// that already have their own whole-span candidates.
const JOINED_WORD_MAX_CHARS: usize = 6;

/// Most frequent continuations kept per context word; a single-character context such as 我 has
/// thousands, and the rare tail carries no ranking signal.
const JOINED_CONTINUATIONS: usize = 4096;

/// `ln(e^a + e^b)` without overflow.
fn log_add(a: f32, b: f32) -> f32 {
    let (high, low) = if a >= b { (a, b) } else { (b, a) };
    high + (low - high).exp().ln_1p()
}

/// 概率域插值 `ln((1−μ)·e^base + μ·e^logp)`，数值稳定写法。学习层给出的坏数一律退回静态分：
/// NaN 或 μ ≤ 0 不插值；μ 截到 1、个人概率截到 1；结果非有限（μ = 1 且个人概率为 0）时返回 `base`。
pub fn mix(base: f32, logp: f32, mu: f32) -> f32 {
    if mu.is_nan() || logp.is_nan() || mu <= 0.0 {
        return base;
    }
    let mu = mu.min(1.0);
    let logp = logp.min(0.0);
    let top = base.max(logp);
    let mixed = top + ((1.0 - mu) * (base - top).exp() + mu * (logp - top).exp()).ln();
    if mixed.is_finite() { mixed } else { base }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::lattice::{Lattice, arcs::placeholder};
    use crate::lexicon::user_id;
    use crate::testkit::{
        sample_base_with_lm, sample_dictionary, sample_lm_tables, user_dictionary,
    };
    use format::{Container, Kind, Writer};
    use lm::CharTables;
    use pinyin::TABLE_HASH;
    use std::sync::Arc as StdArc;

    fn id(base: &Base, text: &str) -> WordId {
        base.dict.entries().find(|e| e.text == text).unwrap().id
    }

    fn plain() -> Base {
        Base::from_dictionary(sample_dictionary())
    }

    fn base_with_character(
        start: Vec<(u32, f32)>,
        pairs: Vec<(u32, u32, f32)>,
        triples: Option<Vec<(u32, u32, u32, f32)>>,
    ) -> Base {
        let base = sample_base_with_lm();
        let tables = sample_lm_tables(&base.dict);
        let character = match triples {
            Some(triples) => CharTables::from_rows_with_triples(start, pairs, triples).unwrap(),
            None => CharTables::from_rows(start, pairs).unwrap(),
        };
        let mut writer = Writer::new(Kind::Base, 1, TABLE_HASH);
        tables.write(&mut writer);
        character.write(&mut writer);
        let container = StdArc::new(Container::from_vec(writer.finish()).unwrap());
        let lm = LanguageModel::from_container(container).unwrap();
        Base {
            lm: Some(lm),
            ..base
        }
    }

    fn character_fixture() -> Base {
        base_with_character(
            vec![(u32::from('先'), -0.25), (u32::from('你'), 0.0)],
            vec![
                (u32::from('我'), u32::from('线'), -0.05),
                (u32::from('我'), u32::from('先'), -0.5),
                (u32::from('你'), u32::from('线'), 0.0),
                (u32::from('先'), u32::from('先'), -0.1),
            ],
            None,
        )
    }

    fn character_v2_fixture() -> Base {
        base_with_character(
            Vec::new(),
            vec![(u32::from('我'), u32::from('北'), -0.5)],
            Some(vec![(
                u32::from('我'),
                u32::from('北'),
                u32::from('京'),
                -0.75,
            )]),
        )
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
    fn unseen_transitions_are_neutral_by_default() {
        let base = sample_base_with_lm();
        let scorer = Scorer::for_base(&base, &EngineConfig::default());
        let next = id(&base, "先");
        let miss = scorer.breakdown(Context::Word(id(&base, "你")), next, &exact());
        assert!(!miss.bigram_hit);
        assert_eq!(miss.score, scorer.unigram(next));
    }

    #[test]
    fn bigram_hit_start_row_and_backoff() {
        let base = sample_base_with_lm();
        let scorer = Scorer::for_base(
            &base,
            &EngineConfig {
                backoff_penalty: -4.0,
                ..EngineConfig::default()
            },
        );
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

    #[test]
    fn character_backoff_applies_only_to_static_word_model_misses() {
        let base = character_fixture();
        let scorer = Scorer::for_base(
            &base,
            &EngineConfig {
                backoff_penalty: -4.0,
                ..EngineConfig::default()
            },
        );
        let (wo, ni, xian, xian2) = (
            id(&base, "我"),
            id(&base, "你"),
            id(&base, "线"),
            id(&base, "先"),
        );
        let hit = scorer.breakdown(Context::Word(wo), xian, &exact());
        assert!(hit.bigram_hit && (hit.score + 0.2).abs() < 0.001);
        let start = scorer.breakdown(Context::Start, xian2, &exact());
        assert!((start.score - (scorer.unigram(xian2) - 0.25)).abs() < 0.001);
        let pair = scorer.breakdown(Context::Word(wo), xian2, &exact());
        assert!((pair.score - (scorer.unigram(xian2) - 0.5)).abs() < 0.001);
        let missing = scorer.breakdown(Context::Word(ni), xian2, &exact());
        assert!((missing.score - (scorer.unigram(xian2) - 4.0)).abs() < 0.001);
    }

    #[test]
    fn trigram_residual_requires_v2_and_a_two_character_next_word() {
        let base = character_v2_fixture();
        let scorer = Scorer::for_base(
            &base,
            &EngineConfig {
                backoff_penalty: -4.0,
                ..EngineConfig::default()
            },
        );
        let (wo, ni, beijing) = (id(&base, "我"), id(&base, "你"), id(&base, "北京"));
        let observed = scorer.breakdown(Context::Word(wo), beijing, &exact());
        assert!((observed.score - (scorer.unigram(beijing) - 1.25)).abs() < 0.001);
        let missing = scorer.breakdown(Context::Word(ni), beijing, &exact());
        assert!((missing.score - (scorer.unigram(beijing) - 8.0)).abs() < 0.001);
        let single = scorer.breakdown(Context::Word(wo), id(&base, "先"), &exact());
        assert!((single.score - (scorer.unigram(id(&base, "先")) - 4.0)).abs() < 0.001);

        let v1 = base_with_character(
            Vec::new(),
            vec![(u32::from('我'), u32::from('北'), -0.5)],
            None,
        );
        let v1_scorer = Scorer::for_base(&v1, &EngineConfig::default());
        let old = v1_scorer.breakdown(Context::Word(wo), beijing, &exact());
        assert!((old.score - (v1_scorer.unigram(beijing) - 0.5)).abs() < 0.001);
    }

    #[test]
    fn user_words_keep_the_fixed_backoff_on_either_side() {
        let base = character_fixture();
        let user = user_dictionary(&[("先", "xian")]);
        let scorer = Scorer::new(
            Lexicon::new(&base.dict, Some(&user)),
            base.lm.as_ref(),
            None,
            &EngineConfig {
                backoff_penalty: -4.0,
                ..EngineConfig::default()
            },
        );
        let word = user_id(0);
        let start = scorer.breakdown(Context::Start, word, &exact());
        assert!((start.score - (scorer.unigram(word) - 4.0)).abs() < 0.001);
        let next = scorer.breakdown(Context::Word(word), id(&base, "先"), &exact());
        let expected = scorer.unigram(id(&base, "先")) - 4.0;
        assert!((next.score - expected).abs() < 0.001);
    }

    #[test]
    fn character_backoff_preserves_a_path_that_old_beam_pruning_drops() {
        let config = EngineConfig {
            beam_width: 1,
            ..EngineConfig::default()
        };
        let old = sample_base_with_lm();
        let old_scorer = Scorer::for_base(&old, &config);
        let mut old_lattice = Lattice::new(Context::Start);
        old_lattice.rebuild(&old_scorer, &config, b"nixian", Context::Start);
        let old_words: Vec<&str> = old_lattice.best_traces(1)[0]
            .arcs
            .iter()
            .map(|arc| old.dict.text(arc.word.unwrap()).unwrap())
            .collect();
        assert_eq!(old_words, ["你", "先"]);

        let base = character_fixture();
        let scorer = Scorer::for_base(&base, &config);
        let mut lattice = Lattice::new(Context::Start);
        lattice.rebuild(&scorer, &config, b"nixian", Context::Start);
        let words: Vec<&str> = lattice.best_traces(1)[0]
            .arcs
            .iter()
            .map(|arc| base.dict.text(arc.word.unwrap()).unwrap())
            .collect();
        assert_eq!(words, ["你", "线"]);
    }

    /// 有空吗 is one dictionary word, so the corpus never counts the pair (有空, 吗); a stray
    /// (有空, 嘛) bigram must not beat it once 有空 is committed and `ma` typed on its own.
    fn joined_fixture() -> Base {
        let dict = dict::Dictionary::parse_tsv(
            "有空\tyou kong\t100\n有空吗\tyou kong ma\t80\n吗\tma\t1000\n嘛\tma\t200\n\
             银\tyin\t50\n银行\tyin hang\t500\n行\thang\t40\n行\txing\t900\n",
        )
        .unwrap();
        let ids = |text: &str| -> Vec<u32> {
            dict.entries()
                .filter(|e| e.text == text)
                .map(|e| e.id)
                .collect()
        };
        let mut rows = vec![Vec::new(); dict.len()];
        rows[ids("有空")[0] as usize].push((ids("嘛")[0], -0.6));
        let lm = LanguageModel::from_tables(lm::LmTables::from_rows(rows, Vec::new()).unwrap());
        Base {
            lm: Some(lm),
            ..Base::from_dictionary(dict)
        }
    }

    fn first_after_commit(base: Base, config: EngineConfig, typed: &[u8], next: &[u8]) -> String {
        use crate::{Engine, KeyEvent};
        let mut engine = Engine::new(base, config);
        let mut frame = Default::default();
        for &key in typed {
            frame = engine.handle(KeyEvent::Char(key));
        }
        let frame: crate::Frame = frame;
        let index = frame
            .candidates
            .iter()
            .position(|c| {
                usize::from(c.key_span) == typed.len() && engine.resolve(&c.text) == "有空"
            })
            .unwrap();
        assert!(
            engine
                .handle(KeyEvent::Select(index as u32))
                .commit
                .is_some()
        );
        let mut frame = crate::Frame::default();
        for &key in next {
            frame = engine.handle(KeyEvent::Char(key));
        }
        engine.resolve(&frame.candidates[0].text).to_owned()
    }

    #[test]
    fn committed_context_completes_the_dictionary_word_it_starts() {
        let on = EngineConfig::default();
        assert_eq!(
            first_after_commit(joined_fixture(), on.clone(), b"youkong", b"ma"),
            "吗"
        );
        let mut off = on;
        off.set("joined_word_context", "0").unwrap();
        assert_eq!(
            first_after_commit(joined_fixture(), off, b"youkong", b"ma"),
            "嘛"
        );
    }

    #[test]
    fn joined_evidence_needs_the_continuations_reading_and_a_committed_context() {
        let base = joined_fixture();
        let id = |text: &str, key: &str| {
            base.dict
                .entries()
                .find(|e| e.text == text && Some(e.key[0].get()) == pinyin::syllable_id(key))
                .unwrap()
                .id
        };
        let (yin, hang, xing) = (id("银", "yin"), id("行", "hang"), id("行", "xing"));
        let memo = JoinedWords::default();
        let config = EngineConfig::default();
        let scorer = Scorer::for_base(&base, &config).with_joined_words(Some(yin), &memo);
        let plain = Scorer::for_base(&base, &config);
        let lift = |word| {
            scorer.breakdown(Context::Word(yin), word, &exact()).score
                - plain.breakdown(Context::Word(yin), word, &exact()).score
        };
        // P(行 | 银) = c(银行) / (c(银) + c(银行)) = 500 / 550 joins the backoff estimate.
        assert!(lift(hang) > 1.0, "{}", lift(hang));
        // Same text, other reading: 行 (xing) is not the second half of 银行.
        assert_eq!(lift(xing), 0.0);
        // Only transitions out of the committed word: an in-lattice 银 gets nothing.
        let elsewhere = Scorer::for_base(&base, &config).with_joined_words(Some(hang), &memo);
        assert_eq!(
            elsewhere
                .breakdown(Context::Word(yin), hang, &exact())
                .score,
            plain.breakdown(Context::Word(yin), hang, &exact()).score
        );
    }
}
