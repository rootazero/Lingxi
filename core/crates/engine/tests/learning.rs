//! 学习接线的端到端用例（spec §7.4、§7.5、§8.1、§8.3，分期 4）：用 testkit 的 FakeLearner 观察
//! 引擎给学习层的回调、落盘提示与 epoch 重解析，以及用户词与个人 bigram 的排序黄金用例。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use std::{cell::RefCell, collections::HashMap, rc::Rc};

use engine::lexicon::user_id;
use engine::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary, user_dictionary};
use engine::{
    ActiveSelection, Base, CandidateKind, Commit, Engine, EngineConfig, Error, Frame, InputScheme,
    JoinedWord, KeyEvent, LearnError, Learner, NoLearner, SENTENCE_START, SegmentSource,
    SelectionIntent, TextRef, UserLexicon, syllable_id,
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
    engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()))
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

fn with_split_haode() -> FakeLearner {
    let mut learner = with_user(&[("豪的", "hao de")]);
    learner.bigrams = HashMap::from([
        ((SENTENCE_START.into(), "豪".into()), (0.0, 0.5)),
        (("豪".into(), "的".into()), (0.0, 0.5)),
    ]);
    learner
}

#[test]
fn same_text_sentence_commits_as_one_selected_user_word() {
    for (scheme, keys, preedit) in [
        (InputScheme::QuanPin, "haode", ["hao", "de"]),
        (
            InputScheme::by_name("xiaohe").unwrap(),
            "hcde",
            ["hc", "de"],
        ),
    ] {
        let learner = with_split_haode();
        let log = learner.log.clone();
        let mut engine = Engine::new(sample_base_with_lm(), EngineConfig::new(scheme.clone()))
            .with_learner(Box::new(learner));
        let frame = type_keys(&mut engine, keys);
        let index = frame
            .candidates
            .iter()
            .position(|c| engine.resolve(&c.text) == "豪的")
            .unwrap();
        let mut cold = Engine::new(sample_base_with_lm(), EngineConfig::new(scheme))
            .with_learner(Box::new(with_user(&[("豪的", "hao de")])));
        let cold_frame = type_keys(&mut cold, keys);
        assert_eq!(frame.candidates, cold_frame.candidates);
        let candidate = &frame.candidates[index];
        assert!(matches!(candidate.text, TextRef::Static { word_id } if word_id == user_id(0)));
        assert_eq!(candidate.kind, CandidateKind::Word);
        assert_eq!(usize::from(candidate.key_span), keys.len());
        assert_eq!(
            frame
                .preedit
                .iter()
                .map(|p| p.text.as_str())
                .collect::<Vec<_>>(),
            preedit
        );
        assert_eq!(
            frame
                .candidates
                .iter()
                .filter(|c| engine.resolve(&c.text) == "豪的")
                .count(),
            1
        );

        let selected = engine.handle(KeyEvent::Select(u32::try_from(index).unwrap()));
        assert_eq!(selected.commit.as_deref(), Some("豪的"));
        let commits = log.commits();
        assert_eq!(commits.len(), 1);
        assert_eq!(commits[0].context, None);
        assert_eq!(commits[0].joined, None);
        assert_eq!(shape(&commits[0]), [("豪的".into(), syl("hao de"), true)]);
        assert_eq!(
            commits[0].segments[0].source,
            SegmentSource::User(user_id(0))
        );
        assert_eq!(engine.last_commit().map(|w| w.id), Some(user_id(0)));

        type_keys(&mut engine, "wo");
        engine.handle(KeyEvent::Space);
        type_keys(&mut engine, keys);
        select_text(&mut engine, "豪的");
        assert_eq!(log.commits().last().unwrap().context.as_deref(), Some("我"));
        let count = log.commits().len();
        engine.set_learning(false);
        type_keys(&mut engine, keys);
        select_text(&mut engine, "豪的");
        assert_eq!(log.commits().len(), count);
    }
}

#[test]
fn promoted_word_reresolves_after_epoch_change() {
    let mut learner = with_split_haode();
    learner.on_commit_swap = Some(user_dictionary(&[("好哒", "hao da"), ("豪的", "hao de")]));
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪的");
    let last = engine.last_commit().unwrap();
    assert_eq!((last.id, last.text.as_str()), (user_id(1), "豪的"));
    assert_eq!(last.syllables, syl("hao de"));
    assert_eq!(
        engine.resolve(&TextRef::Static { word_id: last.id }),
        "豪的"
    );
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
fn learning_off_still_tracks_the_last_commit_and_scores_user_words() {
    let mut learner = with_user(&[("豪的", "hao de")]);
    learner
        .bigrams
        .insert((SENTENCE_START.into(), "豪的".into()), (0.0, 0.5));
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.set_learning(false);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    assert!(log.commits().is_empty());
    assert_eq!(engine.last_commit().map(|w| w.text.as_str()), Some("我"));
    // Pausing writes retains user words without bringing personal bigrams into search.
    engine.reset();
    let frame = type_keys(&mut engine, "haodeni");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| engine.resolve(&c.text) == "豪的")
    );
    assert_eq!(
        engine.resolve(&frame.candidates[0].text),
        "好的你",
        "paused learning must also retain the static head"
    );
    assert!(log.commits().is_empty());
}

#[test]
fn a_partial_commit_of_a_user_word_keeps_the_user_source() {
    let learner = with_user(&[("豪的", "hao de")]);
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haodeni");
    assert!(select_text(&mut engine, "豪的").commit.is_none(), "partial");
    let frame = select_text(&mut engine, "你");
    assert_eq!(frame.commit.as_deref(), Some("豪的你"));
    let commit = &log.commits()[0];
    assert_eq!(commit.segments[0].source, SegmentSource::User(user_id(0)));
    assert_eq!(commit.segments[0].syllables, syl("hao de"));
    assert!(matches!(
        commit.segments[1].source,
        SegmentSource::Static(_)
    ));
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
                let i: u32 = s[1..].parse().unwrap();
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

#[test]
fn a_no_op_learner_still_marks_commits_dirty_so_reset_raises_the_hint() {
    // 与 no_op_learner_changes_nothing 的唯一差异：挂 NoLearner 的上屏置脏，reset 后提示落盘；
    // 不挂 learner 时永不提示。persist 对 NoLearner 恒成功并清掉提示。
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    let mut hosted =
        Engine::new(sample_base_with_lm(), quanpin()).with_learner(Box::new(NoLearner));
    for engine in [&mut plain, &mut hosted] {
        type_keys(engine, "wo");
        engine.handle(KeyEvent::Space);
        engine.reset();
    }
    assert!(!plain.persist_hint() && !plain.frame().persist_hint);
    assert!(hosted.persist_hint() && hosted.frame().persist_hint);
    hosted.persist().unwrap();
    assert!(!hosted.persist_hint());
}

#[test]
fn reset_with_unsaved_learning_raises_the_hint_until_persist() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.reset();
    assert!(!engine.persist_hint(), "nothing learned yet");
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    assert!(
        !engine.persist_hint(),
        "dirty, but no reset and no learner hint"
    );
    engine.reset();
    assert!(engine.persist_hint());
    assert!(engine.frame().persist_hint);
    engine.persist().unwrap();
    assert_eq!(log.persists(), 1);
    assert!(!engine.persist_hint());
    engine.reset();
    assert!(!engine.persist_hint(), "a successful persist cleared dirty");
}

#[test]
fn failed_persist_returns_the_error_keeps_dirty_but_drops_the_reset_hint() {
    let learner = FakeLearner {
        fail_persist: true,
        ..FakeLearner::default()
    };
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    engine.reset();
    assert!(engine.persist_hint());
    assert!(matches!(
        engine.persist(),
        Err(Error::Learning(LearnError::Persist { .. }))
    ));
    assert!(!engine.persist_hint());
    engine.reset();
    assert!(engine.persist_hint(), "still dirty after a failed persist");
}

#[test]
fn frames_carry_the_learner_hint_and_no_learner_persists_trivially() {
    let hinting = FakeLearner {
        hint: true,
        ..FakeLearner::default()
    };
    let mut engine = engine_with(hinting, true);
    assert!(type_keys(&mut engine, "wo").persist_hint);
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    assert!(!type_keys(&mut plain, "wo").persist_hint);
    assert!(plain.persist().is_ok());
    plain.reset();
    assert!(!plain.persist_hint());
}

#[test]
fn a_rebuild_during_commit_re_resolves_the_last_word() {
    let mut learner = with_user(&[("豪的", "hao de")]);
    // 上屏时重建：新词典里「好哒」(hao da) 排在「豪的」(hao de) 前面，豪的 的下标从 0 变成 1
    learner.on_commit_swap = Some(user_dictionary(&[("好哒", "hao da"), ("豪的", "hao de")]));
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪的");
    let last = engine.last_commit().unwrap().clone();
    assert_eq!((last.id, last.text.as_str()), (user_id(1), "豪的"));
    assert_eq!(
        engine.resolve(&TextRef::Static { word_id: last.id }),
        "豪的"
    );
}

#[test]
fn persist_mid_composition_defers_the_rebuild_until_the_composition_clears() {
    let learner = FakeLearner {
        staged: Some(user_dictionary(&[("好哒", "hao da")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    let before = log.rebuilds();
    type_keys(&mut engine, "hao");
    engine.persist().unwrap();
    assert_eq!(log.rebuilds(), before, "composition not empty: no rebuild");
    engine.handle(KeyEvent::Escape);
    assert_eq!(log.rebuilds(), before + 1);
    let frame = type_keys(&mut engine, "haoda");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| engine.resolve(&c.text) == "好哒")
    );
    // 合成为空时 persist 立即执行推迟的重建
    engine.handle(KeyEvent::Escape);
    let now = log.rebuilds();
    engine.persist().unwrap();
    assert_eq!(log.rebuilds(), now + 1);
}

#[test]
fn a_full_commit_runs_the_deferred_rebuild_even_with_learning_off() {
    let learner = FakeLearner {
        staged: Some(user_dictionary(&[("好哒", "hao da")])),
        ..FakeLearner::default()
    };
    let log = learner.log.clone();
    let mut engine = engine_with(learner, true);
    engine.set_learning(false);
    type_keys(&mut engine, "hao");
    engine.persist().unwrap();
    let before = log.rebuilds();
    // 学习关：不调 on_commit，但全覆盖上屏清空了合成，推迟的重建照样执行
    engine.handle(KeyEvent::Space);
    assert_eq!(log.rebuilds(), before + 1);
    assert!(log.commits().is_empty());
    let frame = type_keys(&mut engine, "haoda");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| engine.resolve(&c.text) == "好哒")
    );
}

fn staged(rows: &[(&str, &str)]) -> FakeLearner {
    FakeLearner {
        staged: Some(user_dictionary(rows)),
        ..FakeLearner::default()
    }
}

#[test]
fn enter_and_reset_run_a_deferred_rebuild_once_the_composition_clears() {
    for clear in ["enter", "reset"] {
        let learner = staged(&[("好哒", "hao da")]);
        let log = learner.log.clone();
        let mut engine = engine_with(learner, true);
        type_keys(&mut engine, "hao");
        engine.persist().unwrap();
        let before = log.rebuilds();
        type_keys(&mut engine, "da");
        assert_eq!(log.rebuilds(), before, "{clear}: typing does not rebuild");
        match clear {
            "enter" => {
                engine.handle(KeyEvent::Enter);
            }
            _ => engine.reset(),
        }
        assert_eq!(log.rebuilds(), before + 1, "{clear}");
        let frame = type_keys(&mut engine, "haoda");
        assert!(
            frame
                .candidates
                .iter()
                .any(|c| engine.resolve(&c.text) == "好哒"),
            "{clear}"
        );
    }
}

#[test]
fn an_evicted_user_word_drops_the_last_commit_after_the_rebuild() {
    let mut learner = with_user(&[("豪的", "hao de")]);
    learner.staged = Some(user_dictionary(&[("好哒", "hao da")]));
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪的");
    assert_eq!(engine.last_commit().map(|w| w.id), Some(user_id(0)));
    // 合成为空：persist 立即执行重建，新词典里没有「豪的」
    engine.persist().unwrap();
    assert_eq!(engine.last_commit(), None);
}

#[test]
fn a_base_last_word_keeps_its_id_across_an_epoch_change() {
    let mut engine = engine_with(staged(&[("好哒", "hao da")]), true);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    let before = engine.last_commit().unwrap().clone();
    engine.persist().unwrap();
    let frame = type_keys(&mut engine, "haoda");
    assert!(
        frame
            .candidates
            .iter()
            .any(|c| engine.resolve(&c.text) == "好哒"),
        "the rebuild ran"
    );
    assert_eq!(engine.last_commit(), Some(&before));
}

#[test]
fn user_word_without_active_preference_competes_by_score_in_prefix_tier() {
    let mut engine = engine_with(with_user(&[("豪的", "hao de")]), true);
    let frame = type_keys(&mut engine, "haodeni");
    let first_word = frame
        .candidates
        .iter()
        .position(|c| !matches!(c.kind, CandidateKind::Sentence | CandidateKind::Raw))
        .unwrap();
    assert_eq!(engine.resolve(&frame.candidates[first_word].text), "好的");
    assert_eq!(frame.candidates[first_word].key_span, 5);
    let user_word = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "豪的")
        .unwrap();
    assert!(first_word < user_word);
    assert_eq!(
        engine.current_selection_preference(),
        None,
        "short user words do not force a longer input"
    );
}

#[test]
fn a_personal_bigram_changes_neither_sentence_nor_explain() {
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    let frame = type_keys(&mut plain, "woxian");
    assert_eq!(plain.resolve(&frame.candidates[0].text), "我线");
    let learner = FakeLearner {
        bigrams: HashMap::from([
            (("我".to_string(), "先".to_string()), (-0.1, 0.5)),
            (("我".to_string(), "线".to_string()), (-5.0, 0.5)),
        ]),
        ..FakeLearner::default()
    };
    let mut engine = engine_with(learner, true);
    let frame = type_keys(&mut engine, "woxian");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "我线");
    assert_eq!(
        engine.candidates(0, usize::MAX),
        plain.candidates(0, usize::MAX)
    );
    assert_eq!(engine.explain().chosen, plain.explain().chosen);
}

#[test]
fn a_sentence_start_personal_bigram_leaves_all_positions_unchanged() {
    let mut plain = Engine::new(sample_base_with_lm(), quanpin());
    let frame = type_keys(&mut plain, "hao");
    let head = plain.resolve(&frame.candidates[0].text).to_string();
    let position = |engine: &Engine, frame: &Frame| {
        frame
            .candidates
            .iter()
            .position(|c| engine.resolve(&c.text) == "豪")
            .unwrap()
    };
    let unlearned = position(&plain, &frame);
    assert_ne!(head, "豪");
    let learner = FakeLearner {
        bigrams: HashMap::from([((SENTENCE_START.to_string(), "豪".to_string()), (-0.1, 0.5))]),
        ..FakeLearner::default()
    };
    let mut engine = engine_with(learner, true);
    type_keys(&mut engine, "wo");
    engine.handle(KeyEvent::Space);
    // Compare both after an independent commit and after reset.
    let frame = type_keys(&mut engine, "hao");
    assert_ne!(engine.resolve(&frame.candidates[0].text), "豪");
    engine.handle(KeyEvent::Escape);
    engine.reset();
    let frame = type_keys(&mut engine, "hao");
    assert_eq!(
        engine.candidates(0, usize::MAX),
        plain.candidates(0, usize::MAX)
    );
    assert_eq!(engine.resolve(&frame.candidates[0].text), head);
    assert_eq!(position(&engine, &frame), unlearned);
}

#[test]
fn predictions_after_a_user_word_are_empty_not_a_panic() {
    let mut engine = engine_with(with_user(&[("豪的", "hao de")]), true);
    type_keys(&mut engine, "haode");
    select_text(&mut engine, "豪的");
    assert!(engine.predictions(5).is_empty());
    // 下一次独立合成从句首起算。
    let frame = type_keys(&mut engine, "ni");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "你");
}

#[derive(Default)]
struct ChoiceRecorder {
    active: Rc<RefCell<Vec<ActiveSelection>>>,
    hot: bool,
}
impl Learner for ChoiceRecorder {
    fn user_words(&self) -> Option<&dyn UserLexicon> {
        None
    }
    fn user_words_epoch(&self) -> u32 {
        0
    }
    fn weight(&self, text: &str) -> f32 {
        if self.hot && text == "先" {
            3.0_f32.ln()
        } else {
            0.0
        }
    }
    fn personal_log_prob(&self, _: &[&str], _: &str) -> Option<(f32, f32)> {
        None
    }
    fn on_commit(&mut self, commit: &Commit) {
        self.hot |= commit.segments.iter().any(|s| s.text == "先");
    }
    fn on_active_selections(&mut self, selections: &[ActiveSelection]) {
        self.active.borrow_mut().extend_from_slice(selections);
    }
    fn persist_hint(&self) -> bool {
        false
    }
}

#[test]
fn local_heat_is_not_full_reading_preference() {
    let learner = ChoiceRecorder::default();
    let active = learner.active.clone();
    let mut engine = Engine::new(sample_base_with_lm(), quanpin()).with_learner(Box::new(learner));
    let frame = type_keys(&mut engine, "xian");
    let index = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "先")
        .unwrap();
    let selected = engine
        .handle_with_selection_intent(KeyEvent::Select(index as u32), SelectionIntent::Explicit);
    assert_eq!(selected.commit.as_deref(), Some("先"));
    engine.reset();
    type_keys(&mut engine, "woxian");
    assert!(engine.current_selection_preference().is_none());
    assert!(engine.handle(KeyEvent::Space).commit.is_some());
    let votes = active.borrow();
    let full_reading_votes = votes
        .iter()
        .filter(|v| v.target.syllables == syl("wo xian"))
        .count();
    assert_eq!(full_reading_votes, 0);
    assert_eq!(votes.len(), 1);
    assert_eq!(votes[0].target.syllables, syl("xian"));
    assert_eq!(votes[0].target.text, "先");
}

#[test]
fn local_user_word_heat_preserves_the_static_transition() {
    let trace = |weight| {
        let mut learner = with_user(&[("豪匠", "hao jiang")]);
        learner.weights.insert("豪匠".into(), weight);
        let mut engine = engine_with(learner, true);
        type_keys(&mut engine, "wohaojiang");
        engine.explain().chosen
    };
    let cold = trace(0.0);
    let heat = 3.0_f32.ln();
    let warm = trace(heat);
    for arcs in [&cold, &warm] {
        assert_eq!(
            arcs.iter().map(|a| a.text.as_str()).collect::<Vec<_>>(),
            ["我", "豪匠"]
        );
        assert_eq!(arcs[1].key_range, (2, 10));
    }
    assert_eq!(cold[0], warm[0]);
    assert_eq!(warm[1], cold[1]);
}

#[test]
fn explicit_prefix_and_default_tail_emit_only_a_complete_canonical_choice() {
    let learner = ChoiceRecorder::default();
    let active = learner.active.clone();
    let mut engine = Engine::new(Base::from_dictionary(sample_dictionary()), quanpin())
        .with_learner(Box::new(learner));
    engine.set_selection_threshold(engine::SelectionThreshold::try_from(4).unwrap());
    let frame = type_keys(&mut engine, "nihao");
    let at = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "你")
        .unwrap();
    engine.handle_with_selection_intent(KeyEvent::Select(at as u32), SelectionIntent::Explicit);
    assert!(active.borrow().is_empty());
    assert_eq!(
        engine.handle(KeyEvent::Space).commit.as_deref(),
        Some("你好")
    );
    let votes = active.borrow();
    assert_eq!(votes.len(), 1);
    assert_eq!(votes[0].target.text, "你好");
    assert_eq!(votes[0].target.syllables, syl("ni hao"));
    assert_eq!(votes[0].threshold.get(), 1);
}
