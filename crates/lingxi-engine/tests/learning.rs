//! 学习接线的端到端用例（spec §7.4、§7.5、§8.1、§8.3，分期 4）：用 testkit 的 FakeLearner 观察
//! 引擎给学习层的回调、落盘提示与 epoch 重解析，以及用户词与个人 bigram 的排序黄金用例。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use lingxi_engine::lexicon::user_id;
use lingxi_engine::testkit::{
    FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary,
};
use lingxi_engine::{
    Base, Commit, Engine, EngineConfig, Frame, InputScheme, JoinedWord, KeyEvent, NoLearner,
    SegmentSource, syllable_id,
};

fn quanpin() -> EngineConfig {
    EngineConfig::new(InputScheme::QuanPin)
}

fn engine_with(learner: FakeLearner, lm: bool) -> Engine {
    let base = if lm {
        sample_base_with_lm()
    } else {
        Base::from_dictionary(sample_dictionary())
    };
    Engine::new(base, quanpin()).with_learner(Box::new(learner))
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn select_text(engine: &mut Engine, text: &str) -> Frame {
    let frame = engine.frame();
    let index = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .unwrap_or_else(|| panic!("`{text}` not among candidates"));
    engine.handle(KeyEvent::Select(index as u16))
}

fn syl(names: &str) -> Vec<u16> {
    names.split(' ').map(|n| syllable_id(n).unwrap()).collect()
}

/// (文本, 规范音节, 是否显式点选)
fn shape(commit: &Commit) -> Vec<(String, Vec<u16>, bool)> {
    commit
        .segments
        .iter()
        .map(|s| (s.text.clone(), s.syllables.clone(), s.selected))
        .collect()
}

fn with_user(rows: &[(&str, &str)]) -> FakeLearner {
    FakeLearner {
        user: Some(user_dictionary(rows)),
        ..FakeLearner::default()
    }
}

#[test]
fn partial_then_full_commit_reports_segments_context_and_joined_word() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    type_keys(&mut engine, "nihao");
    select_text(&mut engine, "你");
    let frame = select_text(&mut engine, "好");
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    let commits = log.commits();
    assert_eq!(commits.len(), 2);
    assert_eq!(shape(&commits[0]), [("我".to_string(), syl("wo"), true)]);
    assert_eq!(
        (commits[0].context.as_deref(), &commits[0].joined),
        (None, &None)
    );
    assert_eq!(
        shape(&commits[1]),
        [
            ("你".to_string(), syl("ni"), true),
            ("好".to_string(), syl("hao"), true)
        ]
    );
    assert!(matches!(
        commits[1].segments[0].source,
        SegmentSource::Static(_)
    ));
    assert_eq!(commits[1].context.as_deref(), Some("我"));
    // 「你好」在 base 里：已存在只计数
    assert_eq!(
        commits[1].joined,
        Some(JoinedWord {
            text: "你好".into(),
            syllables: syl("ni hao"),
            exists: true,
        })
    );
    assert_eq!(engine.last_commit().map(|w| w.text.as_str()), Some("好"));
}

#[test]
fn sentence_commit_expands_into_unselected_segments_without_joined_word() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "woaibeijing");
    engine.handle(KeyEvent::Space);
    let commit = &log.commits()[0];
    assert_eq!(
        shape(commit),
        [
            ("我".to_string(), syl("wo"), false),
            ("爱".to_string(), syl("ai"), false),
            ("北京".to_string(), syl("bei jing"), false)
        ]
    );
    assert!(
        commit
            .segments
            .iter()
            .all(|s| s.source == SegmentSource::Sentence)
    );
    assert_eq!(commit.joined, None);
}

#[test]
fn a_new_word_is_offered_when_absent_from_both_books() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪");
    select_text(&mut engine, "的");
    assert_eq!(
        log.commits()[0].joined,
        Some(JoinedWord {
            text: "豪的".into(),
            syllables: syl("hao de"),
            exists: false,
        })
    );
}

#[test]
fn learning_off_skips_on_commit_and_enter_never_learns() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.set_learning(false);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    assert!(log.commits().is_empty());
    engine.set_learning(true);
    type_keys(&mut engine, "nihao");
    select_text(&mut engine, "你");
    for _ in 0..3 {
        engine.handle(KeyEvent::Backspace);
    }
    let frame = engine.handle(KeyEvent::Enter);
    assert_eq!(frame.commit.as_deref(), Some("你"));
    assert!(log.commits().is_empty());
    // Enter 上屏的末段仍记为上次上屏末词（上下文延续，但不学习）
    assert_eq!(engine.last_commit().map(|w| w.text.as_str()), Some("你"));
}

#[test]
fn user_words_are_candidates_and_commit_as_user_segments() {
    let learner = with_user(&[("豪的", "hao de")]);
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    let frame = type_keys(&mut engine, "haode");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| engine.resolve(&c.text) == "豪的")
    );
    select_text(&mut engine, "豪的");
    let commit = &log.commits()[0];
    assert_eq!(commit.segments[0].source, SegmentSource::User(user_id(0)));
    assert!(commit.segments[0].selected);
    assert_eq!(engine.last_commit().map(|w| w.id), Some(user_id(0)));
}

#[test]
fn no_op_learner_changes_nothing() {
    let script: &[&str] = &[
        "nihao", "#3", " ", "woxian", " ", "zhonghua", "#0", "iu", "\n",
    ];
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    let mut hosted =
        Engine::new(sample_base_with_lm(), quanpin()).with_learner(Box::new(NoLearner));
    for step in script {
        let (a, b) = match *step {
            " " => (
                plain.handle(KeyEvent::Space),
                hosted.handle(KeyEvent::Space),
            ),
            "\n" => (
                plain.handle(KeyEvent::Enter),
                hosted.handle(KeyEvent::Enter),
            ),
            s if s.starts_with('#') => {
                let i: u16 = s[1..].parse().unwrap();
                (
                    plain.handle(KeyEvent::Select(i)),
                    hosted.handle(KeyEvent::Select(i)),
                )
            }
            keys => (type_keys(&mut plain, keys), type_keys(&mut hosted, keys)),
        };
        assert_eq!(a, b, "diverged at {step:?}");
        assert_eq!(plain.predictions(5), hosted.predictions(5));
    }
}
