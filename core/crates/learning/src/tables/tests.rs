mod full_capacity;

use super::*;
use engine::{ConfirmedExpression, JoinedWord, PersonalExpression, SENTENCE_START, syllable_id};

use crate::tsv::write::render;

fn config() -> LearnerConfig {
    LearnerConfig::default()
}

fn syl(names: &str) -> Vec<u16> {
    names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
}

fn seg(text: &str, selected: bool) -> CommittedSegment {
    CommittedSegment {
        text: text.into(),
        syllables: Vec::new(),
        source: if selected {
            SegmentSource::Static(0)
        } else {
            SegmentSource::Sentence
        },
        selected,
    }
}

fn raw(text: &str) -> CommittedSegment {
    CommittedSegment {
        text: text.into(),
        syllables: Vec::new(),
        source: SegmentSource::Raw,
        selected: false,
    }
}

fn commit(
    segments: Vec<CommittedSegment>,
    context: Option<&str>,
    joined: Option<JoinedWord>,
) -> Commit {
    Commit {
        segments,
        context: context.map(str::to_string),
        confirmed: None,
        joined,
    }
}

fn confirmed(text: &str, names: &str) -> ConfirmedExpression {
    ConfirmedExpression {
        text: text.into(),
        syllables: syl(names),
        sources: Vec::new(),
    }
}

fn joined(text: &str, names: &str, exists: bool) -> Option<JoinedWord> {
    Some(JoinedWord {
        text: text.into(),
        syllables: syl(names),
        exists,
    })
}

fn expression_commit(expression: ConfirmedExpression) -> Commit {
    Commit {
        segments: Vec::new(),
        context: None,
        confirmed: Some(expression),
        joined: None,
    }
}
fn heat(t: &Tables, text: &str) -> f32 {
    t.interner.get(text).map_or(0.0, |id| {
        t.counts.heat_now(id, t.tick, config().heat_half_life)
    })
}

fn id(t: &Tables, text: &str) -> u32 {
    t.interner.get(text).unwrap()
}

fn user_texts(t: &Tables) -> Vec<String> {
    let mut texts: Vec<_> = t
        .words
        .book_keys(&t.interner)
        .into_iter()
        .filter_map(|key| {
            let text = t.interner.text(key.text)?;
            t.user_words()?.find(&key.syllables, text)?;
            Some(text.to_owned())
        })
        .collect();
    texts.sort();
    texts
}

#[test]
fn ngram_decay_reduces_personal_mu() {
    let c = config();
    let mut t = Tables::default();
    t.set_day(0, c.heat_half_life);
    t.apply(&commit(vec![seg("爱", false)], Some("我"), None), &c);
    let (_, fresh_mu) = t.personal_log_prob(&["我"], "爱", &c).unwrap();
    t.set_day(30, c.heat_half_life);
    let (aged_logp, aged_mu) = t.personal_log_prob(&["我"], "爱", &c).unwrap();
    assert!(aged_logp.is_finite());
    assert!(aged_mu < fresh_mu);
}

#[test]
fn mixed_age_context_totals_match_edges() {
    let c = config();
    let mut t = Tables::default();
    t.set_day(0, c.heat_half_life);
    t.apply(&commit(vec![seg("丁", false)], Some("甲"), None), &c);
    t.set_day(15, c.heat_half_life);
    t.apply(&commit(vec![seg("丙", false)], Some("甲"), None), &c);
    t.set_day(30, c.heat_half_life);
    t.apply(&commit(vec![seg("丁", false)], Some("乙"), None), &c);

    let half = 2.0_f64.powf(-0.5);
    let context_total = 0.5 + half;
    let word_total = 0.5 + 1.0;
    let total = context_total + 1.0;
    let expected_p = 0.8 * 0.5 / context_total + 0.2 * word_total / total;
    let (logp, mu) = t.personal_log_prob(&["甲"], "丁", &c).unwrap();
    assert!((logp.exp() as f64 - expected_p).abs() < 1e-6);
    assert!((f64::from(mu) - context_total / (context_total + 8.0)).abs() < 1e-6);
}

#[test]
fn eviction_subtracts_current_mass() {
    let c = LearnerConfig {
        max_transitions: 300,
        max_trigrams: 300,
        ..config()
    };
    let mut t = Tables::default();
    t.set_day(0, c.heat_half_life);
    t.ngram.add_bigram(1, 10_000, 2);
    t.set_day(59, c.heat_half_life);
    for word in 2..301 {
        t.ngram.add_bigram(1, word, 2);
    }
    t.set_day(60, c.heat_half_life);
    t.ngram.add_bigram(1, 400, 1);
    t.ngram.add_bigram(1, 401, 1);
    t.ngram.evict_over(c.max_transitions, c.max_trigrams);
    assert_eq!(t.ngram.bigram(1, 10_000), 0);
    assert_eq!(t.ngram.bigram(1, 400), 1);
}

#[test]
fn dated_expression_capacity_evicts_earliest_unpromoted() {
    let c = config();
    let alphabet: Vec<char> = "甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳午未申酉戌亥天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏闰余成岁律吕调阳云腾致雨露结为霜金生丽水玉出昆冈"
        .chars()
        .fold(Vec::new(), |mut chars, ch| {
            if !chars.contains(&ch) {
                chars.push(ch);
            }
            chars
        });
    assert!(alphabet.len() >= 64);
    let reading = syl("jia yi");
    let expressions = (0..4096)
        .map(|i| PersonalExpression {
            text: format!("{}{}", alphabet[i / 64], alphabet[i % 64]),
            syllables: reading.clone(),
            uses: 1,
            last_tick: 1,
        })
        .collect();
    let (mut tables, dropped) = Tables::from_rows(
        Rows {
            tick: 100,
            expressions,
            ..Rows::default()
        },
        &c,
    );
    assert_eq!(dropped, 0);
    tables.set_day(0, c.heat_half_life);
    for _ in 0..9 {
        tables.apply(&expression_commit(confirmed("甲丙", "jia yi")), &c);
    }
    tables.apply(&expression_commit(confirmed("龙凤", "jia yi")), &c);
    assert!(tables.expressions.find(&reading, "甲丙").is_some());
    assert!(tables.expressions.find(&reading, "甲甲").is_none());
    assert!(tables.expressions.find(&reading, "龙凤").is_some());
}
#[test]
fn legacy_loaded_ngrams_anchor_without_tick_decay() {
    let c = config();
    let rows = Rows {
        tick: 120,
        ngrams: vec![NgramRow {
            context: vec!["甲".into()],
            word: "乙".into(),
            count: 4,
        }],
        ..Rows::default()
    };
    let (mut tables, dropped) = Tables::from_rows(rows, &c);
    assert_eq!(dropped, 0);
    let before = tables.personal_log_prob(&["甲"], "乙", &c).unwrap();

    tables.set_day(0, c.heat_half_life);
    let baseline = tables.personal_log_prob(&["甲"], "乙", &c).unwrap();
    assert!((baseline.0 - before.0).abs() < 1e-6);
    assert!((baseline.1 - before.1).abs() < 1e-6);

    tables.set_day(30, c.heat_half_life);
    let aged = tables.personal_log_prob(&["甲"], "乙", &c).unwrap();
    assert!((aged.0 - baseline.0).abs() < 1e-6);
    assert!((aged.1 - 2.0 / 10.0).abs() < 1e-6);
}
#[test]
fn legacy_loaded_expressions_anchor_without_tick_decay() {
    let c = config();
    let reading = syl("jia yi");
    let (mut tables, dropped) = Tables::from_rows(
        Rows {
            tick: 1000,
            expressions: vec![
                PersonalExpression {
                    text: "甲乙".into(),
                    syllables: reading.clone(),
                    uses: 4,
                    last_tick: 0,
                },
                PersonalExpression {
                    text: "甲丙".into(),
                    syllables: reading.clone(),
                    uses: 1,
                    last_tick: 1000,
                },
            ],
            ..Rows::default()
        },
        &c,
    );
    assert_eq!(dropped, 0);
    assert_eq!(tables.personal_expressions(&reading)[0].text, "甲乙");

    tables.set_day(0, c.heat_half_life);
    assert_eq!(tables.personal_expressions(&reading)[0].text, "甲乙");
    tables.set_day(30, c.heat_half_life);
    assert_eq!(tables.personal_expressions(&reading)[0].text, "甲乙");
}
#[test]
fn expression_heat_shares_half_life_without_reordering() {
    let c = config();
    let mut t = Tables::default();
    t.set_day(0, c.heat_half_life);
    t.apply(&expression_commit(confirmed("甲乙", "jia yi")), &c);
    t.apply(&expression_commit(confirmed("甲乙", "jia yi")), &c);
    t.set_day(30, c.heat_half_life);
    t.apply(&expression_commit(confirmed("丙丁", "jia yi")), &c);
    let day30 = t.personal_expressions(&syl("jia yi"));
    assert_eq!(day30[0].text, "甲乙");
    assert_eq!(day30[1].text, "丙丁");
    t.set_day(60, c.heat_half_life);
    t.apply(&expression_commit(confirmed("戊己", "jia yi")), &c);
    let day60 = t.personal_expressions(&syl("jia yi"));
    assert_eq!(day60[0].text, "甲乙");
    assert_eq!(day60[2].text, "戊己");
    let masses: Vec<_> = t.expressions.dated_rows().map(|row| row.mass).collect();
    assert_eq!(masses, [0.5, 0.5, 1.0]);
    assert!(day60.iter().any(|row| row.text == "甲乙"));
    assert_eq!(
        day60
            .iter()
            .find(|row| row.text == "甲乙")
            .unwrap()
            .syllables,
        syl("jia yi")
    );
}
fn haode() -> Commit {
    commit(
        vec![seg("豪", true), seg("的", true)],
        None,
        joined("豪的", "hao de", false),
    )
}

#[test]
fn calendar_date_uses_day_not_logical_tick() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("甲", true)], None, None), &c);
    t.set_day(0, c.heat_half_life);
    let day_zero = t.weight("甲", &c);
    for _ in 0..200 {
        t.apply(&commit(vec![seg("乙", false)], None, None), &c);
    }
    assert!((t.weight("甲", &c) - day_zero).abs() < 1e-6);
    t.set_day(30, c.heat_half_life);
    let expected = (1.0_f32 + 2.0 * 0.5).ln();
    assert!((t.weight("甲", &c) - expected).abs() < 1e-6);
    assert_eq!(t.tick(), 201);
}

#[test]
fn first_day_migration_uses_legacy_tick_half_life() {
    let c = LearnerConfig {
        heat_half_life: 10.0,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("甲", true)], None, None), &c);
    for _ in 0..9 {
        t.apply(&commit(vec![seg("乙", false)], None, None), &c);
    }
    t.set_day(0, c.heat_half_life);
    let expected = (1.0 + 2.0 * 2.0_f32.powf(-9.0 / 10.0)).ln();
    assert!((t.weight("甲", &c) - expected).abs() < 1e-6);
}

#[test]
fn day_zero_is_valid_and_rollback_does_not_rejuvenate() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&commit(vec![seg("甲", true)], None, None), &c);
    t.set_day(0, c.heat_half_life);
    t.set_day(30, c.heat_half_life);
    let aged = t.weight("甲", &c);
    t.set_day(0, c.heat_half_life);
    assert!((t.weight("甲", &c) - aged).abs() < 1e-6);
}

#[test]
fn dated_eviction_ranks_current_calendar_mass() {
    let mut counts = Counts::default();
    counts.set_day(0, 0, 200.0);
    counts.add_dated(1, 1.0);
    counts.set_day(30, 0, 200.0);
    counts.add_dated(2, 0.6);
    let evicted = counts.evict_over(1, 0, 200.0);
    assert_eq!(evicted, [1]);
    assert_eq!(counts.len(), 1);
}

#[test]
fn dated_commits_keep_count_caps_and_interner_bounded() {
    let c = LearnerConfig {
        max_counts: 8,
        max_transitions: 8,
        max_trigrams: 8,
        ..config()
    };
    let mut t = Tables::default();
    t.set_day(0, c.heat_half_life);
    for i in 0..200 {
        t.apply(&commit(vec![seg(&format!("词{i}"), false)], None, None), &c);
    }
    assert!(t.sizes().counts <= c.max_counts);
    let (active, allocated, free) = t.intern_stats();
    assert!(
        active <= 24,
        "active={active}, allocated={allocated}, free={free}"
    );
    assert!(
        allocated <= 64,
        "active={active}, allocated={allocated}, free={free}"
    );
}
#[test]
fn clear_statistics_removes_dated_heat_and_is_idempotent() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    t.set_day(0, c.heat_half_life);
    assert!(t.clear_statistics());
    assert_eq!(t.weight("豪", &c), 0.0);
    assert_eq!(t.sizes().counts, 0);
    assert!(!t.clear_statistics());
    assert_eq!(t.tick(), 1);
    assert_eq!(user_texts(&t), ["豪的"]);
}
#[test]
fn explicit_selections_count_two_shares_and_sentence_words_one() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(vec![seg("我", true), seg("爱", false)], None, None),
        &c,
    );
    assert_eq!(t.tick(), 1);
    assert_eq!((heat(&t, "我"), heat(&t, "爱")), (2.0, 1.0));
    assert!((t.weight("我", &c) - 3f32.ln()).abs() < 1e-6);
    assert_eq!(t.weight("没见过", &c), 0.0);
    let capped = LearnerConfig {
        weight_cap: 0.5,
        ..c
    };
    assert_eq!(t.weight("我", &capped), 0.5);
}

#[test]
fn bigrams_and_trigrams_follow_the_chain_from_the_context() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(vec![seg("爱", false), seg("北京", false)], Some("我"), None),
        &c,
    );
    let (wo, ai, bj) = (id(&t, "我"), id(&t, "爱"), id(&t, "北京"));
    assert_eq!((t.ngram.bigram(wo, ai), t.ngram.bigram(ai, bj)), (1, 1));
    assert_eq!(t.ngram.trigram(wo, ai, bj), 1);
    assert_eq!(t.sizes().ngrams, 3);
    assert_eq!(heat(&t, "我"), 0.0, "the context is not counted again");
    assert!(t.personal_log_prob(&["我"], "爱", &c).is_some());
    assert_eq!(t.personal_log_prob(&["北京"], "爱", &c), None);
    assert_eq!(t.personal_log_prob(&[], "爱", &c), None);
}

#[test]
fn raw_segments_break_the_chain_and_are_not_counted() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(vec![seg("我", true), raw("i"), seg("爱", true)], None, None),
        &c,
    );
    assert!(t.interner.get("i").is_none());
    // 只有句首那一条 `<s> → 我`；`Raw` 之后不以 `<s>` 重起
    let (start, wo, ai) = (id(&t, SENTENCE_START), id(&t, "我"), id(&t, "爱"));
    assert_eq!(t.sizes().ngrams, 1);
    assert_eq!(t.ngram.bigram(start, wo), 1);
    assert_eq!(t.ngram.bigram(start, ai) + t.ngram.bigram(wo, ai), 0);
    assert_eq!(heat(&t, "爱"), 2.0);
}

#[test]
fn a_sentence_start_commit_chains_from_the_reserved_context() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("我", true), seg("爱", false), seg("北京", false)],
            None,
            None,
        ),
        &c,
    );
    let (start, wo, ai, bj) = (
        id(&t, SENTENCE_START),
        id(&t, "我"),
        id(&t, "爱"),
        id(&t, "北京"),
    );
    assert_eq!(t.ngram.bigram(start, wo), 1);
    assert_eq!(t.ngram.trigram(start, wo, ai), 1);
    assert_eq!(
        (t.ngram.bigram(wo, ai), t.ngram.trigram(wo, ai, bj)),
        (1, 1)
    );
    // `<s>` 只作前文：不计数、不进计数表与用户词表
    assert_eq!(heat(&t, SENTENCE_START), 0.0);
    assert!(
        t.to_rows()
            .counts
            .iter()
            .all(|row| row.text != SENTENCE_START)
    );
    assert_eq!(
        t.sizes(),
        TableSizes {
            user_words: 0,
            counts: 3,
            ngrams: 5
        }
    );
    // c(<s>) = 1，K = 8：μ = 1/9
    let (_, mu) = t.personal_log_prob(&[SENTENCE_START], "我", &c).unwrap();
    assert!((mu - 1.0 / 9.0).abs() < 1e-6, "{mu}");
}

#[test]
fn an_invalid_context_is_not_a_sentence_start() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(vec![seg("爱", true), seg("你", true)], Some("我 们"), None),
        &c,
    );
    assert!(t.interner.get(SENTENCE_START).is_none());
    assert!(
        t.to_rows()
            .ngrams
            .iter()
            .all(|row| row.context[0] != SENTENCE_START)
    );
    assert_eq!(t.sizes().ngrams, 1, "爱 → 你");

    // `Some("")` 最容易和 `None`（句首）混淆：也不当句首
    let mut t2 = Tables::default();
    t2.apply(&commit(vec![seg("爱", true)], Some(""), None), &c);
    assert!(t2.interner.get(SENTENCE_START).is_none());
}

#[test]
fn a_segment_spelled_like_the_marker_is_raw() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg(SENTENCE_START, true), seg("我", true)],
            Some("你"),
            joined(SENTENCE_START, "hao", false),
        ),
        &c,
    );
    // 按 `Raw` 处理：不驻留、不计数，打断链，`你 → <s>` 与 `<s> → 我` 都不记
    assert!(t.interner.get(SENTENCE_START).is_none());
    assert_eq!(t.sizes().ngrams, 0);
    assert_eq!(heat(&t, "我"), 2.0);
    // 拼接词文本恰为 `<s>` 同样不计数、不建用户词（M1）
    assert_eq!(
        t.sizes(),
        TableSizes {
            user_words: 0,
            counts: 1,
            ngrams: 0
        }
    );
}

#[test]
fn texts_with_separators_never_enter_the_tables() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("a\tb", true), seg("x y", true), seg("爱", true)],
            Some("我 们"),
            joined("好\n", "hao", false),
        ),
        &c,
    );
    for bad in ["a\tb", "好\n", "我 们"] {
        assert!(t.interner.get(bad).is_none(), "{bad:?}");
    }
    assert_eq!(heat(&t, "x y"), 2.0);
    assert_eq!(
        t.sizes().ngrams,
        0,
        "a spaced text never joins the n-gram chain"
    );
    assert_eq!(t.sizes().user_words, 0);
    assert_eq!(render(&t.to_rows()).dropped, 0);
}

#[test]
fn a_spaced_text_breaks_the_chain_on_both_sides() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("爱", true), seg("A 股", true), seg("你", true)],
            Some("我"),
            None,
        ),
        &c,
    );
    let (wo, ai, ni) = (id(&t, "我"), id(&t, "爱"), id(&t, "你"));
    let spaced = id(&t, "A 股");
    assert_eq!(heat(&t, "A 股"), 2.0, "counted");
    assert_eq!(t.ngram.bigram(wo, ai), 1);
    assert_eq!(t.ngram.bigram(ai, spaced) + t.ngram.bigram(spaced, ni), 0);
    assert_eq!(
        t.ngram.bigram(ai, ni),
        0,
        "the chain restarts after the spaced text"
    );
    assert_eq!(t.sizes().ngrams, 1);
}

#[test]
fn a_new_joined_word_is_created_with_initial_heat_and_visible_at_once() {
    let c = config();
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    assert_eq!(user_texts(&t), ["豪的"]);
    assert_eq!(t.epoch(), 0);
    assert_eq!(heat(&t, "豪的"), 2.0);
    assert_eq!(t.sizes().user_words, 1);
    t.apply(&haode(), &c);
    assert_eq!(t.epoch(), 0, "same word again: no invalidation");
}

#[test]
fn an_existing_joined_word_is_only_counted() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("好", true), seg("的", true)],
            None,
            joined("好的", "hao de", true),
        ),
        &c,
    );
    assert!(t.user_words().is_none());
    assert_eq!((t.epoch(), t.sizes().user_words), (0, 0));
    assert_eq!(heat(&t, "好的"), 2.0);
}

#[test]
fn persist_only_marks_and_the_rebuild_waits_for_the_engine() {
    let c = LearnerConfig {
        heat_half_life: 1.0,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    for _ in 0..6 {
        t.apply(&commit(Vec::new(), None, None), &c);
    }
    // 热度 2·2^−6 ≈ 0.031 < 0.05，但只在建词、淘汰与 persist 时检查隐藏阈
    assert_eq!(user_texts(&t), ["豪的"]);
    t.mark_pending_rebuild(&c);
    assert_eq!(user_texts(&t), ["豪的"], "persist only marks");
    t.rebuild_if_pending(&c);
    assert!(t.user_words().is_none());
    assert_eq!(t.epoch(), 1);
}

#[test]
fn a_rejoined_hidden_word_is_visible_right_after_the_commit() {
    let c = LearnerConfig {
        heat_half_life: 1.0,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    for _ in 0..6 {
        t.apply(&commit(Vec::new(), None, None), &c);
    }
    t.mark_pending_rebuild(&c);
    t.rebuild_if_pending(&c);
    assert!(t.user_words().is_none(), "decayed below the hide threshold");
    assert_eq!(
        (t.sizes().user_words, t.epoch()),
        (1, 1),
        "hidden, not evicted"
    );
    // 引擎看不到隐藏的词，报 exists == false；份数把它拉回阈上，本次上屏后即可见
    t.apply(&haode(), &c);
    assert_eq!(user_texts(&t), ["豪的"]);
    assert_eq!(t.epoch(), 2);
}

#[test]
fn capacity_limits_evict_small_batches() {
    let c = LearnerConfig {
        max_counts: 2,
        max_transitions: 1,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("甲", true), seg("乙", true), seg("丙", true)],
            None,
            None,
        ),
        &c,
    );
    assert_eq!(t.sizes().counts, 2);
    // 三条二元、两条三元超过 1：不足一批，全部淘汰
    assert_eq!(t.sizes().ngrams, 0);
    let c = LearnerConfig {
        max_user_words: 1,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    t.apply(
        &commit(
            vec![seg("好", true), seg("哒", true)],
            None,
            joined("好哒", "hao da", false),
        ),
        &c,
    );
    assert_eq!(t.sizes().user_words, 1);
    assert_eq!(
        user_texts(&t),
        ["好哒"],
        "the colder word was evicted and the book rebuilt"
    );
}

#[test]
fn rows_round_trip_through_from_rows() {
    let c = config();
    let mut t = Tables::default();
    t.apply(
        &commit(
            vec![seg("我", true), seg("爱", false), seg("北京", false)],
            Some("你"),
            None,
        ),
        &c,
    );
    t.apply(&haode(), &c);
    let rows = t.to_rows();
    let (again, dropped) = Tables::from_rows(rows.clone(), &c);
    assert_eq!(dropped, 0);
    assert_eq!(again.to_rows(), rows);
    assert_eq!(again.tick(), t.tick());
    assert_eq!(user_texts(&again), user_texts(&t));
}

#[test]
fn from_rows_enforces_caps_and_reports_drops() {
    let rows = Rows {
        tick: 5,
        counts: ["甲", "乙", "丙"]
            .map(|text| CountRow {
                text: text.into(),
                heat: 1.0,
                last_tick: 5,
            })
            .to_vec(),
        ..Rows::default()
    };
    let c = LearnerConfig {
        max_counts: 1,
        ..config()
    };
    let (t, dropped) = Tables::from_rows(rows, &c);
    assert_eq!((t.sizes().counts, dropped), (1, 2));
}

#[test]
fn from_rows_drops_sum_counts_words_and_ngrams() {
    let texts = ["甲乙", "丙丁", "戊己"];
    let rows = Rows {
        preferences: Vec::new(),
        expressions: Vec::new(),
        tick: 5,
        counts: texts
            .map(|text| CountRow {
                text: text.into(),
                heat: 1.0,
                last_tick: 5,
            })
            .to_vec(),
        words: [("甲乙", "jia yi"), ("丙丁", "bing ding"), ("戊己", "wu ji")]
            .map(|(text, names)| WordRow {
                syllables: syl(names),
                text: text.into(),
                tick: 5,
            })
            .to_vec(),
        ngrams: [("甲乙", "丙丁"), ("丙丁", "戊己"), ("戊己", "甲乙")]
            .map(|(v, w)| NgramRow {
                context: vec![v.into()],
                word: w.into(),
                count: 1,
            })
            .to_vec(),
        ..Rows::default()
    };
    let c = LearnerConfig {
        max_counts: 2,
        max_user_words: 2,
        max_transitions: 2,
        ..config()
    };
    let (t, dropped) = Tables::from_rows(rows, &c);
    // 计数与用户词各淘汰 1 条；n-gram 超限，不足一批的三条全删
    assert_eq!(
        (t.sizes().counts, t.sizes().user_words, t.sizes().ngrams),
        (2, 2, 0)
    );
    assert_eq!(dropped, 1 + 1 + 3);
}

/// 句首先接一个 `Raw` 段，使被淘汰文本不再由 n-gram 持有。
fn fill_with_dead_texts(t: &mut Tables, c: &LearnerConfig) {
    for i in 0..1500 {
        t.apply(
            &commit(vec![raw("x"), seg(&format!("词{i}"), true)], None, None),
            c,
        );
    }
}

#[test]
fn compaction_keeps_tables_and_user_book_intact() {
    let c = LearnerConfig {
        max_counts: 10,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    fill_with_dead_texts(&mut t, &c);
    let rows = t.to_rows();
    let epoch = t.epoch();
    assert!(t.interner.len() < 32, "上屏时已经回收死文本");
    assert!(!t.compact_if_bloated());
    assert_eq!(t.to_rows(), rows);
    assert_eq!(t.epoch(), epoch);
    assert!(user_texts(&t).is_empty(), "热度已淘汰，源词保留但隐藏");
    assert_eq!(rows.words.len(), 1);
    assert!(!t.compact_if_bloated(), "nothing left to reclaim");
}

#[test]
fn compaction_keeps_trigrams_and_texts_only_the_user_book_still_holds() {
    let c = LearnerConfig {
        max_counts: 10,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    t.apply(
        &commit(
            vec![seg("我", true), seg("爱", true), seg("你", true)],
            None,
            None,
        ),
        &c,
    );
    fill_with_dead_texts(&mut t, &c);
    // 先手动复活，再模拟尚未应用的删除；旧视图仍需保留文本。
    t.apply(&haode(), &c);
    // 「豪的」只剩用户词典还引用：词表与计数都清掉，不重建
    t.words.evict_over(0, |_| 0.0);
    t.counts.evict_over(0, t.tick, c.heat_half_life);
    let trigrams: Vec<NgramRow> = t
        .to_rows()
        .ngrams
        .into_iter()
        .filter(|row| row.context.len() == 2)
        .collect();
    assert_eq!(trigrams.len(), 3, "<s> 豪 → 的、<s> 我 → 爱、我 爱 → 你");
    assert!(!t.compact_if_bloated());
    let after: Vec<NgramRow> = t
        .to_rows()
        .ngrams
        .into_iter()
        .filter(|row| row.context.len() == 2)
        .collect();
    assert_eq!(after, trigrams);
    assert!(
        t.interner.get("豪的").is_some(),
        "测试中的源表引用仍保留文本"
    );
    assert_eq!(t.words.book_keys(&t.interner).len(), 1);
    assert_eq!(user_texts(&t), ["豪的"]);
}

#[test]
fn explicit_compaction_remaps_live_reference_counts() {
    let c = LearnerConfig {
        max_counts: 2_000,
        ..config()
    };
    let rows = Rows {
        counts: (0..1_500)
            .map(|i| CountRow {
                text: format!("词{i}"),
                heat: 1.0,
                last_tick: 0,
            })
            .collect(),
        ..Rows::default()
    };
    let (mut tables, dropped) = Tables::from_rows(rows, &c);
    assert_eq!(dropped, 0);
    tables.enforce_caps(&LearnerConfig { max_counts: 1, ..c });
    tables.interner.reclaim();
    let before = tables.to_rows();
    assert!(tables.compact_if_bloated());
    assert_eq!(tables.to_rows(), before);
    let kept = id(&tables, &before.counts[0].text);
    assert_eq!(tables.interner.stats(), (1, 1, 0));
    assert!(tables.interner.release(kept));
    tables.interner.reclaim();
    assert_eq!(tables.interner.stats(), (0, 1, 1));
}

#[test]
fn from_rows_rejects_reserved_positions_before_interning() {
    let rows = Rows {
        preferences: Vec::new(),
        expressions: Vec::new(),
        tick: 1,
        words: ["<s>", "bad\tword", "好"]
            .map(|text| WordRow {
                text: text.into(),
                syllables: syl("hao"),
                tick: 1,
            })
            .to_vec(),
        counts: ["<s>", "bad\tword", "好"]
            .map(|text| CountRow {
                text: text.into(),
                heat: 2.0,
                last_tick: 1,
            })
            .to_vec(),
        ngrams: vec![
            NgramRow {
                context: vec!["我".into()],
                word: "<s>".into(),
                count: 1,
            },
            NgramRow {
                context: vec!["我".into(), "<s>".into()],
                word: "你".into(),
                count: 1,
            },
            NgramRow {
                context: vec!["bad word".into()],
                word: "你".into(),
                count: 1,
            },
            NgramRow {
                context: vec!["<s>".into()],
                word: "好".into(),
                count: 1,
            },
            NgramRow {
                context: vec!["<s>".into(), "好".into()],
                word: "你".into(),
                count: 1,
            },
        ],
        ..Rows::default()
    };
    let (t, dropped) = Tables::from_rows(rows, &config());
    assert_eq!(dropped, 7);
    assert_eq!(
        t.sizes(),
        TableSizes {
            user_words: 1,
            counts: 1,
            ngrams: 2
        }
    );
    assert_eq!(t.weight("<s>", &config()), 0.0);
    assert_eq!(user_texts(&t), ["好"]);
    assert!(t.interner.get("bad\tword").is_none());
    assert!(t.interner.get("bad word").is_none());
    let rows = t.to_rows();
    assert_eq!(rows.ngrams[0].context, ["<s>"]);
    assert_eq!(rows.ngrams[1].context, ["<s>", "好"]);
    assert_eq!(crate::tsv::write::render(&rows).dropped, 0);
}

#[test]
fn new_word_is_visible_without_snapshot_rebuild() {
    use engine::lexicon::DELTA_USER_TAG;
    let c = config();
    let mut seed = Tables::default();
    seed.apply(
        &commit(Vec::new(), None, joined("甲乙", "jia yi", false)),
        &c,
    );
    let (mut t, _) = Tables::from_rows(seed.to_rows(), &c);
    let before = t.epoch();
    let snapshot = t.words.dict().unwrap() as *const _;
    let old_id = t
        .user_words()
        .unwrap()
        .find(&syl("jia yi"), "甲乙")
        .unwrap();
    t.apply(&haode(), &c);
    let view = t.user_words().unwrap();
    let new_id = view.find(&syl("hao de"), "豪的").unwrap();
    assert_ne!(new_id & DELTA_USER_TAG, 0, "new words must use delta IDs");
    assert_eq!(t.words.dict().unwrap() as *const _, snapshot);
    assert_eq!(t.words.dict().unwrap().entries().count(), 1);
    assert_eq!(view.text(old_id), Some("甲乙"));
    assert_eq!(
        t.epoch(),
        before,
        "adding a word invalidates no existing ID"
    );
}

#[test]
fn delta_lookup_matches_every_spec_position() {
    use engine::SyllableSpec;
    let c = config();
    let mut t = Tables::default();
    for (text, key) in [("豪的", "hao de"), ("好哒", "hao da"), ("海的", "hai de")] {
        t.apply(&commit(Vec::new(), None, joined(text, key, false)), &c);
    }
    let view = t.user_words().unwrap();
    let specs = [SyllableSpec::range(115, 119), SyllableSpec::range(63, 67)];
    let mut texts: Vec<_> = view
        .lookup(&specs)
        .into_iter()
        .map(|id| view.text(id).unwrap())
        .collect();
    texts.sort();
    assert_eq!(texts, ["海的", "豪的"]);
    assert!(
        view.lookup(&[SyllableSpec::exact(119), SyllableSpec::exact(221)])
            .is_empty()
    );
    assert!(
        t.words.dict().is_none(),
        "queries must not build a snapshot"
    );
}

#[test]
fn tombstone_hides_evicted_snapshot_word() {
    let c = LearnerConfig {
        max_user_words: 1,
        ..config()
    };
    let mut seed = Tables::default();
    seed.apply(&haode(), &c);
    let (mut t, _) = Tables::from_rows(seed.to_rows(), &c);
    let old = t
        .user_words()
        .unwrap()
        .find(&syl("hao de"), "豪的")
        .unwrap();
    let before = t.epoch();
    t.apply(
        &commit(Vec::new(), None, joined("好哒", "hao da", false)),
        &c,
    );
    assert_eq!(
        t.words.dict().unwrap().text(old),
        Some("豪的"),
        "old snapshot stays packed"
    );
    assert_eq!(t.user_words().unwrap().find(&syl("hao de"), "豪的"), None);
    assert_eq!(t.user_words().unwrap().text(old), None);
    assert!(t.epoch() > before);
    t.apply(&haode(), &c);
    let view = t.user_words().unwrap();
    let specs: Vec<_> = syl("hao de")
        .into_iter()
        .map(engine::SyllableSpec::exact)
        .collect();
    assert_eq!(view.lookup(&specs).len(), 1);
    assert_eq!(view.text(view.lookup(&specs)[0]), Some("豪的"));
}

#[test]
fn trait_backed_delta_ids_round_trip_through_engine_lexicon() {
    use engine::lexicon::{Lexicon, is_delta_user, user_index};
    let base = engine::testkit::sample_dictionary();
    let mut t = Tables::default();
    t.apply(&haode(), &config());
    let lexicon = Lexicon::new(&base, t.user_words());
    let key = syl("hao de");
    let id = lexicon.find_user(&key, "豪的").unwrap();
    assert!(is_delta_user(id));
    assert_eq!(lexicon.text(id), Some("豪的"));
    assert_eq!(lexicon.key_of(id), Some(key.clone()));
    let specs: Vec<_> = key.iter().copied().map(SyllableSpec::exact).collect();
    assert_eq!(lexicon.lookup(&specs, 0), [id]);
    assert_eq!(t.user_words().unwrap().text(user_index(id)), Some("豪的"));
    assert_eq!(lexicon.find_user(&syl("hao di"), "豪的"), None);
    assert_eq!(lexicon.find_user(&key, "好的"), None);
    assert_eq!(lexicon.find_user(&[], "豪的"), None);
    assert_eq!(lexicon.text(u32::MAX), None);
    assert_eq!(lexicon.key_of(u32::MAX), None);
    assert!(t.lookup(&[]).is_empty());
    assert!(t.lookup(&[SyllableSpec::exact(119); 9]).is_empty());
}

#[test]
fn reused_delta_slot_advances_epoch_before_publishing_a_different_word() {
    let c = LearnerConfig {
        max_user_words: 1,
        ..config()
    };
    let mut t = Tables::default();
    t.apply(&haode(), &c);
    let id = t.find(&syl("hao de"), "豪的").unwrap();
    let epoch = t.epoch();
    t.apply(
        &commit(Vec::new(), None, joined("好哒", "hao da", false)),
        &c,
    );
    assert!(t.epoch() > epoch);
    assert_eq!(t.find(&syl("hao de"), "豪的"), None);
    assert_eq!(t.find(&syl("hao da"), "好哒"), Some(id));
    assert_eq!(t.text(id), Some("好哒"));
    assert_eq!(t.key_of(id), Some(syl("hao da")));
}

#[test]
fn zero_caps_and_oversized_rows_terminate() {
    let rows = || Rows {
        ngrams: (0..1_000)
            .map(|key| NgramRow {
                context: vec!["前".into(), "词".into()],
                word: format!("词{key}"),
                count: 1,
            })
            .chain((0..300).map(|key| NgramRow {
                context: vec!["前".into()],
                word: format!("词{key}"),
                count: 2,
            }))
            .collect(),
        ..Rows::default()
    };
    let config = LearnerConfig {
        max_transitions: 500,
        max_trigrams: 400,
        ..config()
    };
    let (tables, dropped) = Tables::from_rows(rows(), &config);
    assert_eq!(tables.sizes().ngrams, 444);
    assert_eq!(dropped, 856);
    assert!(
        tables
            .to_rows()
            .ngrams
            .iter()
            .all(|r| r.count == if r.context.len() == 2 { 1 } else { 2 })
    );
    let config = LearnerConfig {
        max_transitions: 0,
        max_trigrams: 0,
        ..config
    };
    let (tables, dropped) = Tables::from_rows(rows(), &config);
    assert_eq!(tables.sizes().ngrams, 0);
    assert_eq!(dropped, 1_300);
}

#[test]
fn apply_enforces_zero_trigram_cap_without_changing_bigrams() {
    let config = LearnerConfig {
        max_trigrams: 0,
        ..config()
    };
    let mut tables = Tables::default();
    let commit = commit(
        vec![seg("甲", true), seg("乙", true), seg("丙", true)],
        None,
        None,
    );
    tables.apply(&commit, &config);
    tables.apply(&commit, &config);
    let rows = tables.to_rows();
    assert_eq!(rows.ngrams.len(), 3);
    assert!(
        rows.ngrams
            .iter()
            .all(|row| row.context.len() == 1 && row.count == 2)
    );
}

#[test]
fn churn_without_maintenance_records_index_and_resident_high_water() {
    let c = LearnerConfig {
        max_counts: 3,
        max_user_words: 2,
        max_transitions: 3,
        max_trigrams: 1,
        ..config()
    };
    let seed = Rows {
        tick: 1,
        words: [("旧一", "hao de"), ("旧二", "hao da")]
            .into_iter()
            .map(|(text, names)| WordRow {
                text: text.into(),
                syllables: syl(names),
                tick: 1,
            })
            .collect(),
        counts: ["旧一", "旧二"]
            .into_iter()
            .map(|text| CountRow {
                text: text.into(),
                heat: 2.0,
                last_tick: 1,
            })
            .collect(),
        ..Rows::default()
    };
    let (mut tables, dropped) = Tables::from_rows(seed, &c);
    assert_eq!(dropped, 0);
    let mut peak_delta = 0;
    let mut peak_delta_slots = 0;
    let mut peak_tombstones = 0;
    let mut peak_resident_slots = 0;
    let mut peak_sizes = TableSizes::default();
    for i in 0..40_000 {
        let text = format!("新词{i}");
        tables.apply(
            &commit(
                vec![seg(&text, true)],
                Some("前词"),
                joined(&text, "xin ci", false),
            ),
            &c,
        );
        let (delta, delta_slots, tombstones) = tables.words.index_stats();
        let (active, slots, free) = tables.intern_stats();
        let sizes = tables.sizes();
        peak_delta = peak_delta.max(delta);
        peak_delta_slots = peak_delta_slots.max(delta_slots);
        peak_tombstones = peak_tombstones.max(tombstones);
        peak_resident_slots = peak_resident_slots.max(slots);
        peak_sizes.user_words = peak_sizes.user_words.max(sizes.user_words);
        peak_sizes.counts = peak_sizes.counts.max(sizes.counts);
        peak_sizes.ngrams = peak_sizes.ngrams.max(sizes.ngrams);
        assert_eq!(active + free, slots);
        if i % 1_000 == 0 {
            assert!(active <= 16, "active={active}, i={i}");
            assert!(slots <= 32, "slots={slots}, i={i}");
            let rows = tables.to_rows();
            assert!(rows.words.iter().all(|row| !row.text.is_empty()));
            assert!(rows.ngrams.iter().all(|row| !row.word.is_empty()));
            assert_eq!(
                tables
                    .user_words()
                    .unwrap()
                    .find(&syl("xin ci"), &text)
                    .is_some(),
                rows.words.iter().any(|row| row.text == text)
            );
        }
    }
    println!(
        "high-water: delta={peak_delta}, delta_slots={peak_delta_slots}, tombstones={peak_tombstones}, resident_slots={peak_resident_slots}, tables={peak_sizes:?}"
    );
    assert!((1..=c.max_user_words).contains(&peak_delta));
    assert!(peak_delta_slots <= c.max_user_words);
    assert!(
        (1..=2).contains(&peak_tombstones),
        "snapshot tombstones were exercised"
    );
    assert!(peak_resident_slots <= 32);
    assert!(peak_sizes.user_words <= c.max_user_words);
    assert!(peak_sizes.counts <= c.max_counts);
    assert!(peak_sizes.ngrams <= c.max_transitions);
    let before = tables.to_rows();
    let (loaded, dropped) = Tables::from_rows(before.clone(), &c);
    assert_eq!(dropped, 0);
    assert_eq!(loaded.to_rows(), before);
}

#[test]
fn loaded_tables_match_before_after_memory_work() {
    let c = config();
    let mut seed = Tables::default();
    seed.apply(&haode(), &c);
    seed.apply(
        &commit(vec![seg("天", true), seg("地", true)], Some("人"), None),
        &c,
    );
    let rows = seed.to_rows();
    let bytes = render(&rows);
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join(crate::tsv::WORDS_FILE), &bytes.words).unwrap();
    std::fs::write(dir.path().join(crate::tsv::COUNTS_FILE), &bytes.counts).unwrap();
    std::fs::write(dir.path().join(crate::tsv::NGRAM_FILE), &bytes.ngram).unwrap();
    let (parsed, report) = crate::tsv::read::load(dir.path());
    assert_eq!(report.skipped_lines, 0);
    let (mut loaded, dropped) = Tables::from_rows(parsed, &c);
    assert_eq!(dropped, 0);
    assert_eq!(loaded.to_rows(), rows);
    let rendered = render(&loaded.to_rows());
    assert_eq!(
        (rendered.words, rendered.counts, rendered.ngram),
        (bytes.words, bytes.counts, bytes.ngram)
    );
    assert_eq!(loaded.weight("豪", &c), seed.weight("豪", &c));
    assert_eq!(
        loaded.personal_log_prob(&["人"], "天", &c),
        seed.personal_log_prob(&["人"], "天", &c)
    );
    loaded.maintain_snapshot(&c).unwrap();
    assert_eq!(loaded.to_rows(), rows);
}

#[test]
fn word_key_order_and_v1_bytes_survive_inline_syllables() {
    use std::hash::{Hash, Hasher};

    let mut keys = [
        WordKey {
            text: 2,
            syllables: SyllableKey::try_from_slice(&[9, 1]).unwrap(),
        },
        WordKey {
            text: 1,
            syllables: SyllableKey::try_from_slice(&[9, 2]).unwrap(),
        },
        WordKey {
            text: 1,
            syllables: SyllableKey::try_from_slice(&[9]).unwrap(),
        },
        WordKey {
            text: 1,
            syllables: SyllableKey::try_from_slice(&[9, 1]).unwrap(),
        },
    ];
    keys.sort();
    assert_eq!(keys[1].syllables.as_slice(), &[9, 1]);
    let mut old_hash = std::collections::hash_map::DefaultHasher::new();
    vec![9_u16, 1].hash(&mut old_hash);
    let mut new_hash = std::collections::hash_map::DefaultHasher::new();
    keys[1].syllables.hash(&mut new_hash);
    assert_eq!(new_hash.finish(), old_hash.finish());
    assert_eq!(
        keys.iter()
            .map(|key| (key.text, key.syllables.as_slice()))
            .collect::<Vec<_>>(),
        [
            (1, &[9][..]),
            (1, &[9, 1][..]),
            (1, &[9, 2][..]),
            (2, &[9, 1][..]),
        ]
    );

    let rows = Rows {
        tick: 7,
        words: vec![
            WordRow {
                syllables: syl("jia yi"),
                text: "甲乙".into(),
                tick: 2,
            },
            WordRow {
                syllables: syl("jia"),
                text: "甲".into(),
                tick: 1,
            },
        ],
        ..Rows::default()
    };
    let (tables, dropped) = Tables::from_rows(rows, &config());
    assert_eq!(dropped, 0);
    assert_eq!(
        render(&tables.to_rows()).words,
        "# learning v1 tick=7\njia\t甲\t1\njia yi\t甲乙\t2\n"
    );
}

#[test]
fn a_trigram_keeps_its_context_text_after_other_references_are_evicted() {
    let c = LearnerConfig {
        max_counts: 0,
        max_user_words: 0,
        max_transitions: 1,
        max_trigrams: 1,
        ..config()
    };
    let rows = Rows {
        counts: vec![CountRow {
            text: "前词".into(),
            heat: 1.0,
            last_tick: 0,
        }],
        words: vec![WordRow {
            text: "前词".into(),
            syllables: syl("qian ci"),
            tick: 0,
        }],
        ngrams: vec![NgramRow {
            context: vec!["前词".into(), "前词".into()],
            word: "后词".into(),
            count: 1,
        }],
        ..Rows::default()
    };
    let (mut tables, dropped) = Tables::from_rows(rows.clone(), &c);
    assert_eq!(dropped, 2, "热度和源词均被容量淘汰");
    assert_eq!((tables.sizes().counts, tables.sizes().user_words), (0, 0));
    assert_eq!(tables.to_rows().ngrams, rows.ngrams);
    let context_id = id(&tables, "前词");
    for i in 0..1_000 {
        tables.apply(
            &commit(vec![raw("x"), seg(&format!("词{i}"), true)], None, None),
            &c,
        );
    }
    assert_eq!(tables.interner.get("前词"), Some(context_id));
    assert_eq!(tables.to_rows().ngrams, rows.ngrams);
    assert!(tables.intern_stats().1 < 16, "淘汰文本反复复用槽");
}

// 热度淘汰必须隐藏同文本的全部读音，快照与增量都不依赖 persist。
#[test]
fn counts_eviction_hides_snapshot_and_delta_readings_without_persist() {
    for snapshot in [false, true] {
        let c = LearnerConfig {
            max_counts: 1,
            heat_half_life: 0.0,
            ..config()
        };
        let mut t = Tables::default();
        for reading in ["hao de", "hao di"] {
            t.apply(&commit(vec![], None, joined("好的", reading, false)), &c);
        }
        if snapshot {
            t.maintain_snapshot(&c).unwrap();
        }
        let old_ids: Vec<_> = ["hao de", "hao di"]
            .iter()
            .map(|r| t.find(&syl(r), "好的").unwrap())
            .collect();
        let epoch = t.epoch();
        for _ in 0..3 {
            t.apply(
                &commit(vec![seg("热词", true)], None, None),
                &LearnerConfig { max_counts: 2, ..c },
            );
        }
        t.apply(&commit(vec![], None, None), &c);
        assert_eq!(t.weight("好的", &c), 0.0);
        assert_eq!(t.sizes().user_words, 2);
        assert!(
            t.user_words().is_none(),
            "snapshot={snapshot}: heat eviction must hide all readings"
        );
        assert_ne!(t.epoch(), epoch);
        for old in old_ids {
            assert!(t.text(old).is_none());
        }
        t.maintain_snapshot(&c).unwrap();
        assert!(t.user_words().is_none());
    }
}

// 多次越限及槽复用后，同输入在独立哈希种子的实例中仍须完全一致。
#[test]
fn repeated_eviction_is_deterministic_across_instances() {
    for with_words in [false, true] {
        let c = LearnerConfig {
            max_counts: 5_000,
            max_user_words: 200,
            max_transitions: 500,
            max_trigrams: 200,
            heat_half_life: 0.0,
            ..config()
        };
        let mut expected = None;
        for _ in 0..6 {
            let rows = Rows {
                counts: (0..5_000)
                    .map(|i| CountRow {
                        text: format!("旧词{i}"),
                        heat: 1.0,
                        last_tick: 0,
                    })
                    .collect(),
                ..Rows::default()
            };
            let (mut t, _) = Tables::from_rows(rows, &c);
            for i in 0..6_200 {
                let text = format!("新词{i}");
                t.apply(
                    &commit(
                        vec![seg(&text, true)],
                        if with_words { None } else { Some(" ") },
                        if with_words {
                            joined(&text, "xin ci", false)
                        } else {
                            None
                        },
                    ),
                    &c,
                );
            }
            let rows = t.to_rows();
            let survivors: Vec<_> = rows.counts.iter().map(|r| r.text.clone()).collect();
            let visible: Vec<_> = rows
                .words
                .iter()
                .map(|r| (r.text.clone(), t.find(&r.syllables, &r.text)))
                .collect();
            let probabilities: Vec<_> = rows
                .ngrams
                .iter()
                .map(|r| t.personal_log_prob(&[SENTENCE_START], &r.word, &c))
                .collect();
            let bytes = render(&rows);
            let result = (
                survivors,
                visible,
                probabilities,
                bytes.words,
                bytes.counts,
                bytes.ngram,
            );
            if let Some(expected) = &expected {
                assert!(
                    result == *expected,
                    "with_words={with_words}: survivors, visible IDs, probabilities or TSV bytes differ"
                );
            } else {
                expected = Some(result);
            }
        }
    }
}
