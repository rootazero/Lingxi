//! Stable habits compete by canonical reading, not ownership, heat, or last passive use.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::{
    Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, SelectionIntent,
    SelectionThreshold,
};
use learning::{FileLearner, LearnerConfig};
use std::path::Path;

fn dictionary() -> engine::Dictionary {
    engine::Dictionary::parse_tsv("好好\thao hao\t10000\n豪豪\thao hao\t1\n好\thao\t1000\n豪\thao\t1\n先\txian\t10000\n西安\txi an\t1\n").unwrap()
}
fn engine(dir: &Path, domain: bool) -> Engine {
    let mut base = Base::from_dictionary(dictionary());
    if domain {
        base = base.with_domain(dictionary());
    }
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = false;
    let mut engine = Engine::new(base, config)
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
    engine.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    engine
}
fn calendar_engine(dir: &Path, domain: bool) -> Engine {
    let mut base = Base::from_dictionary(dictionary());
    if domain {
        base = base.with_domain(dictionary());
    }
    Engine::new(base, EngineConfig::new(InputScheme::QuanPin))
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
}
fn type_keys(e: &mut Engine, keys: &str) {
    for k in keys.bytes() {
        e.handle(KeyEvent::Char(k));
    }
}
fn head(e: &Engine) -> String {
    e.resolve(&e.frame().candidates[0].text).into()
}
fn choose(e: &mut Engine, text: &str) -> engine::Frame {
    let index = e
        .candidates(0, 100)
        .iter()
        .position(|c| e.resolve(&c.text) == text)
        .unwrap();
    e.handle_with_selection_intent(KeyEvent::Select(index as u32), SelectionIntent::Explicit)
}
fn reading(names: &str) -> Vec<u16> {
    names
        .split(' ')
        .map(|s| engine::syllable_id(s).unwrap())
        .collect()
}

#[test]
fn static_and_domain_owners_keep_active_preference_and_dedupe() {
    for domain in [false, true] {
        for n in 1..=4 {
            let dir = tempfile::tempdir().unwrap();
            let mut e = engine(dir.path(), domain);
            e.set_selection_threshold(SelectionThreshold::try_from(n).unwrap());
            for vote in 1..=n {
                type_keys(&mut e, "haohao");
                if vote == 1 {
                    assert_eq!(e.current_selection_preference(), None);
                }
                choose(&mut e, "豪豪");
                e.reset();
            }
            type_keys(&mut e, "haohao");
            assert_eq!(head(&e), "豪豪", "domain={domain}, N={n}");
            let preferred = e.current_selection_preference().unwrap();
            assert_eq!(preferred.target.text, "豪豪");
            assert_eq!(preferred.target.syllables, reading("hao hao"));
            assert!(matches!(
                e.frame().candidates[0].text,
                engine::TextRef::Static { .. }
            ));
            assert_eq!(
                e.candidates(0, 100)
                    .iter()
                    .filter(|c| e.resolve(&c.text) == "豪豪")
                    .count(),
                1
            );
            e.persist().unwrap();
            e.reset();
            let mut reopened = engine(dir.path(), domain);
            type_keys(&mut reopened, "haohao");
            assert_eq!(head(&reopened), "豪豪");
        }
    }
}

#[test]
fn passive_acceptance_and_one_challenger_vote_do_not_replace_established_habit() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), true);
    for _ in 0..2 {
        type_keys(&mut e, "haohao");
        choose(&mut e, "豪豪");
        e.reset();
    }
    type_keys(&mut e, "haohao");
    choose(&mut e, "好好");
    e.reset();
    for _ in 0..20 {
        type_keys(&mut e, "haohao");
        assert_eq!(head(&e), "豪豪");
        assert_eq!(
            e.current_selection_preference().unwrap().established_tick,
            2
        );
        e.handle(KeyEvent::Space);
        e.reset();
    }
    type_keys(&mut e, "haohao");
    choose(&mut e, "好好");
    e.reset();
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "好好");
    choose(&mut e, "豪豪");
    e.reset();
    type_keys(&mut e, "haohao");
    assert_eq!(
        head(&e),
        "好好",
        "old winner still needs its second new-round vote"
    );
}

#[test]
fn xian_preferences_can_be_reclaimed_after_n_votes() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), false);
    for text in ["先", "西安", "先", "西安"] {
        for vote in 1..=2 {
            type_keys(&mut e, "xian");
            let previous = e.current_selection_preference();
            let frame = choose(&mut e, text);
            assert_eq!(
                frame.confirmed_expression.unwrap().syllables,
                reading(if text == "先" { "xian" } else { "xi an" })
            );
            e.reset();
            type_keys(&mut e, "xian");
            if vote == 1 {
                if let Some(p) = previous {
                    assert_eq!(head(&e), p.target.text);
                }
            } else {
                assert_eq!(head(&e), text);
            }
            e.handle(KeyEvent::Escape);
        }
        e.persist().unwrap();
        e = engine(dir.path(), false);
    }
}

#[test]
fn one_different_target_vote_keeps_incumbent_across_day_thirty() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), false);
    e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    for _ in 0..2 {
        type_keys(&mut e, "haohao");
        choose(&mut e, "豪豪");
        e.reset();
    }
    e.set_learning_day(0);
    e.set_learning_day(29);
    type_keys(&mut e, "haohao");
    choose(&mut e, "好好");
    e.reset();
    e.set_learning_day(30);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    assert_eq!(
        e.current_selection_preference().unwrap().target.text,
        "豪豪"
    );
}

#[test]
fn explicit_separator_excludes_other_reading() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("selection-preferences-v1.tsv"),
        "# learning v1 tick=4\nxian\t先\tP\t0\t0\t4\t4\nxi an\t西安\tP\t0\t0\t2\t2\n",
    )
    .unwrap();
    let mut e = engine(dir.path(), false);
    type_keys(&mut e, "xi'an");
    assert_eq!(head(&e), "西安");
    assert_eq!(
        e.current_selection_preference().unwrap().target.syllables,
        reading("xi an")
    );
    assert!(
        !e.candidates(0, 100)
            .iter()
            .any(|c| usize::from(c.key_span) == 5 && e.resolve(&c.text) == "先"),
        "a partial prefix is not a complete xian reading of xi'an"
    );
    assert_eq!(
        choose(&mut e, "西安")
            .confirmed_expression
            .unwrap()
            .syllables,
        reading("xi an")
    );
}

#[test]
fn oov_without_model_does_not_receive_a_zero_score_advantage() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("expressions-v1.tsv"),
        "# learning v1 tick=9\nhao hao\t号号\t99\t9\n",
    )
    .unwrap();
    let mut e = engine(dir.path(), false);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "好好");
    assert!(
        e.candidates(0, 100)
            .iter()
            .any(|c| e.resolve(&c.text) == "号号")
    );
    assert_eq!(
        e.current_selection_preference(),
        None,
        "legacy uses cannot create a habit"
    );
}

#[test]
fn preference_reserves_a_recall_slot_but_does_not_recreate_deleted_expression() {
    let dir = tempfile::tempdir().unwrap();
    let mut expressions = String::from("# learning v1 tick=100\n");
    for (i, text) in ["号号", "号浩", "号豪", "浩号", "浩浩", "豪号"]
        .iter()
        .enumerate()
    {
        expressions.push_str(&format!("hao hao\t{text}\t{}\t100\n", 100 - i));
    }
    expressions.push_str("hao hao\t耗耗\t1\t1\n");
    std::fs::write(dir.path().join("expressions-v1.tsv"), expressions).unwrap();
    std::fs::write(
        dir.path().join("selection-preferences-v1.tsv"),
        "# learning v1 tick=100\nhao hao\t耗耗\tP\t0\t0\t1\t1\n",
    )
    .unwrap();
    let mut e = engine(dir.path(), false);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "耗耗");
    assert!(matches!(
        e.frame().candidates[0].kind,
        CandidateKind::PersonalExpression { .. }
    ));
    e.handle(KeyEvent::Escape);
    e.clear_personal_expressions().unwrap();
    type_keys(&mut e, "haohao");
    assert_eq!(e.current_selection_preference(), None);
    assert!(
        !e.candidates(0, 100)
            .iter()
            .any(|c| e.resolve(&c.text) == "耗耗")
    );
}

#[test]
fn active_composition_keeps_preference_and_candidate_identities_across_day_thirty() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = calendar_engine(dir.path(), false);
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    e.set_learning_day(0);
    type_keys(&mut e, "haohao");
    choose(&mut e, "豪豪");
    e.reset();
    e.set_learning_day(29);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    let before = e.frame();
    e.set_learning_day(30);
    assert_eq!(e.frame(), before);
    e.handle(KeyEvent::Escape);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    assert_eq!(
        e.current_selection_preference().unwrap().target.text,
        "豪豪"
    );
}

#[test]
fn learning_pause_across_day_thirty_preserves_preference() {
    for date_first in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let mut e = calendar_engine(dir.path(), false);
        e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
        e.set_learning_day(0);
        type_keys(&mut e, "haohao");
        choose(&mut e, "豪豪");
        e.reset();
        if date_first {
            e.set_learning_day(30);
        }
        e.set_learning(false);
        if !date_first {
            e.set_learning_day(30);
        }
        e.set_learning(true);
        type_keys(&mut e, "haohao");
        assert_eq!(head(&e), "豪豪");
        assert_eq!(
            e.current_selection_preference().unwrap().target.text,
            "豪豪"
        );
    }
}

#[test]
fn calendar_preference_survives_day_thirty_and_rollback() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = calendar_engine(dir.path(), false);
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut e, "haohao");
    choose(&mut e, "豪豪");
    e.reset();

    e.set_learning_day(0);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    e.reset();
    e.set_learning_day(29);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    e.reset();
    e.set_learning_day(30);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    assert_eq!(
        e.current_selection_preference().unwrap().target.text,
        "豪豪"
    );
    e.reset();
    e.set_learning_day(1);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    assert_eq!(
        e.current_selection_preference().unwrap().target.text,
        "豪豪"
    );
}

#[test]
fn unknown_day_keeps_active_preference_without_calendar_expiry() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = calendar_engine(dir.path(), false);
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut e, "haohao");
    choose(&mut e, "豪豪");
    e.reset();
    for _ in 0..40 {
        type_keys(&mut e, "haohao");
        assert_eq!(head(&e), "豪豪");
        e.handle(KeyEvent::Space);
        e.reset();
    }
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    assert!(e.current_selection_preference().is_some());
}

#[test]
fn legacy_undated_preference_survives_first_calendar_day() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("selection-preferences-v1.tsv"),
        "# learning v1 tick=120\nhao hao\t豪豪\tP\t0\t0\t1\t120\n",
    )
    .unwrap();
    let mut e = calendar_engine(dir.path(), false);
    e.set_learning_day(30);
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    assert!(e.current_selection_preference().is_some());
}
#[test]
fn incomplete_or_longer_input_cannot_borrow_a_short_preference() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("selection-preferences-v1.tsv"),
        "# learning v1 tick=1\nhao hao\t豪豪\tP\t0\t0\t1\t1\n",
    )
    .unwrap();
    for keys in ["hh", "haoha", "haohaohao"] {
        let mut e = engine(dir.path(), false);
        type_keys(&mut e, keys);
        assert_eq!(e.current_selection_preference(), None, "{keys}");
    }
}

fn default_threshold_engine(dir: &Path) -> Engine {
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = false;
    Engine::new(Base::from_dictionary(dictionary()), config)
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
}

#[test]
fn default_threshold_promotes_a_lower_candidate_on_the_second_pick() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = default_threshold_engine(dir.path());
    let mut heads = Vec::new();
    for _ in 0..3 {
        type_keys(&mut e, "haohao");
        heads.push(head(&e));
        choose(&mut e, "豪豪");
        e.reset();
    }
    type_keys(&mut e, "haohao");
    heads.push(head(&e));
    assert_eq!(heads, ["好好", "好好", "豪豪", "豪豪"]);
}

#[test]
fn zero_threshold_never_promotes_and_hides_existing_preferences_until_reenabled() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = default_threshold_engine(dir.path());
    e.set_selection_threshold(SelectionThreshold::try_from(0).unwrap());
    for _ in 0..4 {
        type_keys(&mut e, "haohao");
        assert_eq!(head(&e), "好好");
        choose(&mut e, "豪豪");
        e.reset();
    }
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "好好");
    assert_eq!(e.current_selection_preference(), None);
    e.reset();
    e.persist().unwrap();
    assert!(
        learning::tsv::read::load(dir.path())
            .0
            .preferences
            .is_empty()
    );

    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut e, "haohao");
    choose(&mut e, "豪豪");
    e.reset();
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
    e.reset();

    e.set_selection_threshold(SelectionThreshold::try_from(0).unwrap());
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "好好");
    e.reset();

    e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    type_keys(&mut e, "haohao");
    assert_eq!(head(&e), "豪豪");
}

#[test]
fn one_pending_vote_keeps_every_candidate_in_place() {
    let dir = tempfile::tempdir().unwrap();
    let dictionary = engine::Dictionary::parse_tsv(
        "先\txian\t10000\n线\txian\t102\n县\txian\t101\n现\txian\t100\n",
    )
    .unwrap();
    let mut e = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    type_keys(&mut e, "xian");
    let cold = e.candidates(0, 100);
    assert_eq!(
        cold.iter().map(|c| e.resolve(&c.text)).collect::<Vec<_>>(),
        ["先", "线", "县", "现"]
    );
    assert_eq!(
        choose(&mut e, "现").confirmed_expression.unwrap().text,
        "现"
    );
    e.reset();
    type_keys(&mut e, "xian");
    assert_eq!(e.current_selection_preference(), None);
    assert_eq!(e.candidates(0, 100), cold);
}

#[test]
fn confirming_an_existing_sentence_keeps_the_base_identity_and_reading() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::new(
        Base::from_tsv("我\two\t100\n爱\tai\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
    type_keys(&mut e, "woai");
    let cold = e.candidates(0, usize::MAX);
    assert_eq!(cold[0].kind, CandidateKind::Sentence);
    assert_eq!(cold[0].key_span, 4);
    for _ in 0..2 {
        let confirmed = choose(&mut e, "我爱").confirmed_expression.unwrap();
        assert_eq!(confirmed.syllables, reading("wo ai"));
        e.reset();
        type_keys(&mut e, "woai");
        assert_eq!(e.candidates(0, usize::MAX), cold);
    }
}

#[test]
fn promoting_a_word_moves_only_that_word_even_with_a_leading_prefix() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::new(Base::from_tsv(
        "好好好\thao hao hao\t10000\n豪豪豪\thao hao hao\t10\n好好\thao hao\t1000\n豪豪\thao hao\t1\n好\thao\t100\n",
    ).unwrap(), EngineConfig::new(InputScheme::QuanPin))
        .with_learner(Box::new(FileLearner::open(dir.path(), LearnerConfig::default())));
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut e, "haohaohao");
    let mut expected = e.candidates(0, usize::MAX);
    assert_eq!(e.resolve(&expected[0].text), "好好好");
    assert_eq!(e.resolve(&expected[1].text), "好好");
    let at = expected
        .iter()
        .position(|c| e.resolve(&c.text) == "豪豪豪")
        .unwrap();
    expected[..=at].rotate_right(1);
    choose(&mut e, "豪豪豪");
    e.reset();
    type_keys(&mut e, "haohaohao");
    assert_eq!(e.candidates(0, usize::MAX), expected);
}

#[test]
fn unpreferred_personal_expression_cannot_displace_a_rare_exact_word() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("expressions-v1.tsv"),
        "# learning v1 tick=4\nhao hao\t豪豪\t4\t4\n",
    )
    .unwrap();
    let mut e = Engine::new(
        Base::from_tsv("好好\thao hao\t1\n我\two\t100000000\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    type_keys(&mut e, "haohao");
    let frame = e.frame();
    assert_eq!(e.resolve(&frame.candidates[0].text), "好好");
    assert_eq!(e.resolve(&frame.candidates[1].text), "豪豪");
    assert!(matches!(
        frame.candidates[1].kind,
        CandidateKind::PersonalExpression { .. }
    ));
}

#[test]
fn new_expression_preserves_the_static_emoji_and_word_order() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("expressions-v1.tsv"),
        "# learning v1 tick=1\nhao hao\t浩浩\t1\t1\n",
    )
    .unwrap();
    let build = || {
        let emoji = engine::emoji::EmojiIndex::parse(&format!(
            "{}\n好好\t👌\n",
            engine::emoji::EMOJI_RESOURCE_HEADER
        ))
        .unwrap();
        Engine::new(
            Base::from_tsv("好好\thao hao\t100\n豪豪\thao hao\t10\n")
                .unwrap()
                .with_emoji(emoji),
            EngineConfig::new(InputScheme::QuanPin),
        )
    };
    let mut cold = build();
    type_keys(&mut cold, "haohao");
    let mut e = build().with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    type_keys(&mut e, "haohao");
    let mut after = e.candidates(0, usize::MAX);
    assert_eq!(
        after.iter().map(|c| e.resolve(&c.text)).collect::<Vec<_>>(),
        ["好好", "浩浩", "豪豪", "👌"]
    );
    assert!(matches!(
        after.remove(1).kind,
        CandidateKind::PersonalExpression { .. }
    ));
    assert_eq!(after, cold.candidates(0, usize::MAX));
}

#[test]
fn ordinary_passive_and_pending_selections_do_not_create_expression_aliases() {
    for (tsv, kind) in [
        ("我\two\t100\n爱\tai\t100\n", CandidateKind::Sentence),
        ("我爱\two ai\t100\n", CandidateKind::Word),
    ] {
        for intent in [SelectionIntent::Passive, SelectionIntent::Explicit] {
            let dir = tempfile::tempdir().unwrap();
            let mut e = Engine::new(
                Base::from_tsv(tsv).unwrap(),
                EngineConfig::new(InputScheme::QuanPin),
            )
            .with_learner(Box::new(FileLearner::open(
                dir.path(),
                LearnerConfig::default(),
            )));
            e.set_selection_threshold(SelectionThreshold::try_from(2).unwrap());
            type_keys(&mut e, "woai");
            assert_eq!(e.frame().candidates[0].kind, kind);
            let frame = e.handle_with_selection_intent(KeyEvent::Select(0), intent);
            assert_eq!(frame.commit.as_deref(), Some("我爱"));
            assert_eq!(
                frame.confirmed_expression.unwrap().syllables,
                reading("wo ai")
            );
            e.persist().unwrap();
            let (rows, report) = learning::tsv::read::load(dir.path());
            assert_eq!(report, learning::LoadReport::default());
            assert_eq!(rows.tick, 1);
            assert!(!rows.counts.is_empty() && !rows.ngrams.is_empty());
            assert_eq!(
                rows.preferences.len(),
                usize::from(intent == SelectionIntent::Explicit)
            );
            assert!(rows.expressions.is_empty(), "{kind:?} {intent:?}");
        }
    }
}

#[test]
fn ordered_promotions_survive_reload() {
    fn open(dir: &Path) -> Engine {
        let dict = engine::Dictionary::parse_tsv(
            "好\thao\t1000\n号\thao\t500\n豪\thao\t200\n浩\thao\t100\n",
        )
        .unwrap();
        Engine::new(
            Base::from_dictionary(dict),
            EngineConfig::new(InputScheme::QuanPin),
        )
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())))
    }
    fn order(e: &mut Engine) -> Vec<usize> {
        type_keys(e, "hao");
        let result = e
            .candidates(0, 4)
            .iter()
            .map(|candidate| {
                ["好", "号", "豪", "浩"]
                    .iter()
                    .position(|&text| text == e.resolve(&candidate.text))
                    .unwrap()
            })
            .collect();
        e.reset();
        result
    }
    let dir = tempfile::tempdir().unwrap();
    let mut e = open(dir.path());
    assert_eq!(order(&mut e), [0, 1, 2, 3]);
    for text in ["豪", "浩", "豪"] {
        type_keys(&mut e, "hao");
        choose(&mut e, text);
    }
    assert_eq!(order(&mut e), [2, 0, 1, 3]);
    for text in ["浩", "豪"] {
        type_keys(&mut e, "hao");
        choose(&mut e, text);
        assert_eq!(order(&mut e), [2, 0, 1, 3]);
    }
    type_keys(&mut e, "hao");
    choose(&mut e, "浩");
    let indices = order(&mut e);
    assert_eq!(indices, [3, 2, 0, 1]);
    e.persist().unwrap();
    let reopened = order(&mut open(dir.path()));
    assert_eq!(reopened, indices);
    let mut learner = FileLearner::open(dir.path(), LearnerConfig::default());
    assert!(learner.clear_statistics().unwrap());
    assert_eq!(order(&mut open(dir.path())), [0, 1, 2, 3]);
}

#[test]
fn competing_readings_merge_in_commit_order_after_restart() {
    fn open(dir: &Path) -> Engine {
        let dict = engine::Dictionary::parse_tsv(
            "先\txian\t1000\n现\txian\t500\n西安\txi an\t200\n喜安\txi an\t100\n",
        )
        .unwrap();
        let mut e = Engine::new(
            Base::from_dictionary(dict),
            EngineConfig::new(InputScheme::QuanPin),
        )
        .with_learner(Box::new(FileLearner::open(dir, LearnerConfig::default())));
        e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
        e
    }
    let dir = tempfile::tempdir().unwrap();
    let mut e = open(dir.path());
    for (keys, text) in [
        ("xian", "现"),
        ("xi'an", "喜安"),
        ("xian", "先"),
        ("xi'an", "西安"),
    ] {
        type_keys(&mut e, keys);
        choose(&mut e, text);
    }
    e.persist().unwrap();
    for (keys, expected) in [
        ("xian", vec!["西安", "先", "喜安", "现"]),
        ("xi'an", vec!["西安", "喜安"]),
    ] {
        let mut reopened = open(dir.path());
        type_keys(&mut reopened, keys);
        let candidates = reopened.candidates(0, expected.len());
        let actual: Vec<_> = candidates
            .iter()
            .map(|c| reopened.resolve(&c.text))
            .collect();
        assert_eq!(actual, expected);
        assert_eq!(
            reopened.current_selection_preference().unwrap().target.text,
            expected[0]
        );
    }
}

#[test]
fn a_current_sentence_keeps_an_older_word_in_competition() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = Engine::new(
        Base::from_tsv("我爱\two ai\t1000\n我\two\t100\n哎\tai\t100\n").unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FileLearner::open(
        dir.path(),
        LearnerConfig::default(),
    )));
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    for text in ["我爱", "我哎", "我爱"] {
        type_keys(&mut e, "woai");
        choose(&mut e, text);
        type_keys(&mut e, "woai");
        assert_eq!(head(&e), text);
        assert_eq!(e.current_selection_preference().unwrap().target.text, text);
        e.reset();
    }
}

#[test]
fn explicit_same_reading_segments_never_promote_parts_before_or_after_reload() {
    let dir = tempfile::tempdir().unwrap();
    let mut e = engine(dir.path(), false);
    e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut e, "haohao");
    assert!(choose(&mut e, "好").commit.is_none());
    assert_eq!(choose(&mut e, "豪").commit.as_deref(), Some("好豪"));
    type_keys(&mut e, "hao");
    let before = (head(&e), e.current_selection_preference());
    e.persist().unwrap();
    let mut reopened = engine(dir.path(), false);
    reopened.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
    type_keys(&mut reopened, "hao");
    assert_eq!(
        before,
        (head(&reopened), reopened.current_selection_preference())
    );
    assert_eq!(before, ("好".into(), None));
    type_keys(&mut reopened, "hao");
    assert_eq!(head(&reopened), "好豪");
    let (rows, report) = learning::tsv::read::load(dir.path());
    assert_eq!(report.skipped_lines, 0);
    assert!(
        rows.preferences
            .iter()
            .all(|row| row.syllables != reading("hao"))
    );
    assert_eq!(rows.preferences.len(), 1);
    let whole = &rows.preferences[0];
    assert_eq!(whole.text, "好豪");
    assert_eq!(whole.syllables, reading("hao hao"));
    assert_eq!(
        whole.role,
        learning::preferences::PreferenceRole::Established
    );
}

#[test]
fn saturated_tick_preserves_successive_promotions_across_restarts() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("selection-preferences-v1.tsv"),
        "# learning v1 tick=4294967295\nhao\t好\tP\t0\t0\t4294967295\t4294967295\n",
    )
    .unwrap();
    for (current, next) in [("好", "豪"), ("豪", "好"), ("好", "豪")] {
        let mut e = engine(dir.path(), false);
        e.set_selection_threshold(SelectionThreshold::try_from(1).unwrap());
        type_keys(&mut e, "hao");
        assert_eq!(
            e.current_selection_preference().unwrap().target.text,
            current
        );
        assert_eq!(choose(&mut e, next).commit.as_deref(), Some(next));
        type_keys(&mut e, "hao");
        assert_eq!(head(&e), next);
        let before = e.current_selection_preference();
        e.persist().unwrap();
        let mut reopened = engine(dir.path(), false);
        type_keys(&mut reopened, "hao");
        assert_eq!(head(&reopened), next);
        assert_eq!(reopened.current_selection_preference(), before);
        let (rows, report) = learning::tsv::read::load(dir.path());
        assert_eq!(report.skipped_lines, 0);
        assert_eq!(rows.preferences.len(), 2);
    }
}
