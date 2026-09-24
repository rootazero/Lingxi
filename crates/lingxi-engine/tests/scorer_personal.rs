//! 计分器接学习层（spec §7.2、§8.2，分期 4）：用户词一元分、个人 n-gram 概率域插值、前缀候选的
//! 个人权重，以及学习层给出坏数时的稳健性（Review Focus 2）。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::collections::HashMap;

use lingxi_engine::dag::SpellingStats;
use lingxi_engine::lexicon::user_id;
use lingxi_engine::scorer::{Context, MISSING_LOGP, Scorer, mix};
use lingxi_engine::testkit::{
    FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary,
};
use lingxi_engine::{Base, EngineConfig, Learner, SENTENCE_START, WordId};

fn id(base: &Base, text: &str) -> WordId {
    base.dict.entries().find(|e| e.text == text).unwrap().id
}

fn exact() -> SpellingStats {
    SpellingStats {
        exact_keys: 2,
        ..SpellingStats::default()
    }
}

fn scorer<'a>(base: &'a Base, learner: &'a FakeLearner, config: &EngineConfig) -> Scorer<'a> {
    let learner: &dyn Learner = learner;
    Scorer::for_engine(base, Some(learner), config)
}

fn haoda(weight: f32) -> FakeLearner {
    FakeLearner {
        user: Some(user_dictionary(&[("好哒", "hao da")])),
        weights: HashMap::from([("好哒".to_string(), weight)]),
        ..FakeLearner::default()
    }
}

#[test]
fn user_word_unigram_is_floor_plus_weight() {
    let base = Base::from_dictionary(sample_dictionary());
    let learner = haoda(1.5);
    let config = EngineConfig::default();
    let s = scorer(&base, &learner, &config);
    assert_eq!(s.lexicon().text(user_id(0)), Some("好哒"));
    assert!((s.unigram(user_id(0)) - (config.user_unigram_floor + 1.5)).abs() < 1e-6);
    // 用户词典里没有这个下标：下限，不 panic
    assert_eq!(s.unigram(user_id(5)), MISSING_LOGP);
    let mut tuned = EngineConfig::default();
    tuned.set("user_unigram_floor", "-6").unwrap();
    let s = scorer(&base, &learner, &tuned);
    assert!((s.unigram(user_id(0)) - (-6.0 + 1.5)).abs() < 1e-6);
}

#[test]
fn user_words_back_off_under_a_language_model() {
    let base = sample_base_with_lm();
    let learner = haoda(0.0);
    let config = EngineConfig::default();
    let t = scorer(&base, &learner, &config).breakdown(Context::Start, user_id(0), &exact());
    assert!(!t.bigram_hit);
    assert!((t.score - (config.user_unigram_floor + config.backoff_penalty)).abs() < 1e-5);
}

#[test]
fn personal_bigram_interpolates_in_probability_space() {
    let base = sample_base_with_lm();
    let learner = FakeLearner {
        bigrams: HashMap::from([(("我".to_string(), "先".to_string()), (-0.5, 0.4))]),
        ..FakeLearner::default()
    };
    let config = EngineConfig::default();
    let personal = scorer(&base, &learner, &config);
    let plain = Scorer::for_base(&base, &config);
    let (wo, xian, xian_line) = (id(&base, "我"), id(&base, "先"), id(&base, "线"));
    let static_score = plain.breakdown(Context::Word(wo), xian, &exact()).score;
    let expected = (0.6 * static_score.exp() + 0.4 * (-0.5f32).exp()).ln();
    let got = personal.breakdown(Context::Word(wo), xian, &exact()).score;
    assert!((got - expected).abs() < 1e-5, "{got} vs {expected}");
    // FakeLearner 没有 (`<s>`, 先)：句首不插值；没有 (我, 线)：也不插值
    assert_eq!(
        personal.breakdown(Context::Start, xian, &exact()),
        plain.breakdown(Context::Start, xian, &exact())
    );
    assert_eq!(
        personal.breakdown(Context::Word(wo), xian_line, &exact()),
        plain.breakdown(Context::Word(wo), xian_line, &exact())
    );
}

#[test]
fn sentence_start_asks_the_learner_with_the_reserved_context() {
    assert_eq!(SENTENCE_START, "<s>");
    let base = sample_base_with_lm();
    let learner = FakeLearner {
        bigrams: HashMap::from([((SENTENCE_START.to_string(), "先".to_string()), (-0.5, 0.4))]),
        ..FakeLearner::default()
    };
    let config = EngineConfig::default();
    let personal = scorer(&base, &learner, &config);
    let plain = Scorer::for_base(&base, &config);
    let (xian, xian_line) = (id(&base, "先"), id(&base, "线"));
    let static_score = plain.breakdown(Context::Start, xian, &exact()).score;
    let expected = (0.6 * static_score.exp() + 0.4 * (-0.5f32).exp()).ln();
    let got = personal.breakdown(Context::Start, xian, &exact()).score;
    assert!((got - expected).abs() < 1e-5, "{got} vs {expected}");
    // 前缀候选走同一处：base 词另加的 weight 为 0，排序分即插值后的转移分
    let prefix = personal.prefix_score(Context::Start, xian, &exact());
    assert!((prefix - expected).abs() < 1e-5, "{prefix} vs {expected}");
    // learner 对句首这一对不给分：与静态分逐位相同
    assert_eq!(
        personal.breakdown(Context::Start, xian_line, &exact()),
        plain.breakdown(Context::Start, xian_line, &exact())
    );
}

#[test]
fn mix_handles_zero_probability_nan_and_out_of_range_mu() {
    // 个人概率为 0（ln 0 = −∞）：只贡献 ln(1 − μ)
    assert!((mix(-3.0, f32::NEG_INFINITY, 0.5) - (-3.0 + 0.5f32.ln())).abs() < 1e-6);
    // NaN 与非正 μ：当作没有个人分
    assert_eq!(mix(-3.0, f32::NAN, 0.5), -3.0);
    assert_eq!(mix(-3.0, -1.0, f32::NAN), -3.0);
    assert_eq!(mix(-3.0, -1.0, 0.0), -3.0);
    assert_eq!(mix(-3.0, -1.0, -0.2), -3.0);
    // μ 截到 1、个人概率截到 1
    assert!((mix(-3.0, -1.0, 7.0) - (-1.0)).abs() < 1e-6);
    assert!((mix(-3.0, 2.0, 0.5) - (0.5 * (-3.0f32).exp() + 0.5).ln()).abs() < 1e-6);
    // μ = 1 且个人概率为 0：结果会是 −∞，退回静态分
    assert_eq!(mix(-3.0, f32::NEG_INFINITY, 1.0), -3.0);
    // 两边都远低于 exp 下溢点（f32 约 −103）：朴素写法 ln(0.5·e⁻¹²⁰ + 0.5·e⁻¹¹⁰) 得 −∞，
    // 提取最大项后仍准确：≈ −110 + ln 0.5
    let expected = -110.0 + (0.5 * (-10.0f32).exp() + 0.5).ln();
    assert!((mix(-120.0, -110.0, 0.5) - expected).abs() < 1e-4);
    assert!((mix(-110.0, -120.0, 0.5) - expected).abs() < 1e-4);
}

#[test]
fn a_non_finite_weight_from_the_learner_counts_as_zero() {
    let base = Base::from_dictionary(sample_dictionary());
    let config = EngineConfig::default();
    let hao = id(&base, "好");
    let plain = Scorer::for_base(&base, &config).prefix_score(Context::Start, hao, &exact());
    for bad in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
        let mut learner = haoda(bad);
        learner.weights.insert("好".to_string(), bad);
        let s = scorer(&base, &learner, &config);
        assert_eq!(
            s.prefix_score(Context::Start, hao, &exact()),
            plain,
            "{bad}"
        );
        assert_eq!(s.unigram(user_id(0)), config.user_unigram_floor, "{bad}");
    }
}

#[test]
fn prefix_score_adds_weight_to_base_words_only() {
    let base = Base::from_dictionary(sample_dictionary());
    let mut learner = haoda(1.0);
    learner.weights.insert("好".to_string(), 2.0);
    let config = EngineConfig::default();
    let s = scorer(&base, &learner, &config);
    let hao = id(&base, "好");
    let transition = s.breakdown(Context::Start, hao, &exact()).score;
    assert!((s.prefix_score(Context::Start, hao, &exact()) - (transition + 2.0)).abs() < 1e-6);
    // 用户词的一元已含 weight，不再加
    let user = s.breakdown(Context::Start, user_id(0), &exact()).score;
    assert_eq!(s.prefix_score(Context::Start, user_id(0), &exact()), user);
    let plain = Scorer::for_base(&base, &config);
    assert_eq!(
        plain.prefix_score(Context::Start, hao, &exact()),
        plain.breakdown(Context::Start, hao, &exact()).score
    );
}

#[test]
fn fake_learner_swaps_and_stages_user_books() {
    let mut learner = FakeLearner {
        staged: Some(user_dictionary(&[("好哒", "hao da")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    assert!(learner.user_words().is_none());
    learner.persist().unwrap();
    assert!(learner.user_words().is_none());
    learner.rebuild_if_pending();
    assert!(learner.user_words().is_some());
    assert_eq!(learner.user_words_epoch(), 1);
    assert_eq!((log.persists(), log.rebuilds()), (1, 1));
}
