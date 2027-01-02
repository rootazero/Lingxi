//! Verified independent outputs are ephemeral until an explicit span selection.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::learner::{Commit, Learner, PersonalExpression};
use engine::testkit::{FakeLearner, user_dictionary};
use engine::{
    Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, UserLexicon, syllable_id,
};

fn setup() -> Engine {
    Engine::new(
        Base::from_tsv(engine::testkit::EXPRESSION_RECALL_TSV).unwrap(),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(FakeLearner::default()))
}
fn type_keys(e: &mut Engine, keys: &str) {
    for b in keys.bytes() {
        e.handle(KeyEvent::Char(b));
    }
}
fn output(e: &mut Engine, keys: &str, text: &str, receipt: u64, field: u64, now: u64) {
    type_keys(e, keys);
    let at = e
        .frame()
        .candidates
        .iter()
        .position(|c| e.resolve(&c.text) == text)
        .unwrap();
    let frame = e.handle(KeyEvent::Select(at as u32));
    assert_eq!(frame.commit.as_deref(), Some(text));
    assert!(
        frame.confirmed_expression.is_some(),
        "single Han canonical transport fact"
    );
    e.observe_expression_output(receipt, field, now);
}
fn recalled(e: &Engine, text: &str) -> bool {
    e.frame().candidates.iter().any(|c| {
        e.resolve(&c.text) == text && matches!(c.kind, CandidateKind::PersonalExpression { .. })
    })
}

struct ExpressionLearner {
    expressions: Vec<PersonalExpression>,
}

impl engine::PersonalExpressionIndex for ExpressionLearner {
    fn count(&self, reading: &[u16]) -> usize {
        self.expressions
            .iter()
            .filter(|r| r.syllables == reading)
            .count()
    }
    fn position(&self, reading: &[u16], text: &str) -> Option<usize> {
        self.expressions
            .iter()
            .filter(|r| r.syllables == reading)
            .position(|r| r.text == text)
    }
    fn entry(&self, reading: &[u16], position: usize) -> Option<(u64, &PersonalExpression)> {
        self.expressions
            .iter()
            .enumerate()
            .filter(|(_, r)| r.syllables == reading)
            .nth(position)
            .map(|(i, r)| (i as u64, r))
    }
}

impl Learner for ExpressionLearner {
    fn personal_expression_index(&self) -> Option<&dyn engine::PersonalExpressionIndex> {
        Some(self)
    }

    fn user_words(&self) -> Option<&dyn UserLexicon> {
        None
    }

    fn user_words_epoch(&self) -> u32 {
        0
    }

    fn weight(&self, _text: &str) -> f32 {
        0.0
    }

    fn personal_log_prob(&self, _context: &[&str], _word: &str) -> Option<(f32, f32)> {
        None
    }

    fn on_commit(&mut self, _commit: &Commit) {}

    fn persist_hint(&self) -> bool {
        false
    }
}
#[test]
fn passive_expression_uses_do_not_override_stronger_static_score() {
    let mut engine = Engine::new(
        Base::from_dictionary(user_dictionary(&[("我", "wo"), ("我碍", "wo ai")])),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(ExpressionLearner {
        expressions: vec![PersonalExpression {
            text: "我爱".into(),
            syllables: vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()],
            uses: 1,
            last_tick: 1,
        }],
    }));
    type_keys(&mut engine, "woai");
    let personal = engine
        .frame()
        .candidates
        .iter()
        .position(|candidate| {
            engine.resolve(&candidate.text) == "我爱"
                && matches!(candidate.kind, CandidateKind::PersonalExpression { .. })
        })
        .unwrap();
    let static_word = engine
        .frame()
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == "我碍")
        .unwrap();
    assert!(static_word < personal);
    assert_eq!(engine.current_selection_preference(), None);
}

#[test]
fn personal_expression_matching_static_text_is_emitted_once() {
    let mut engine = Engine::new(
        Base::from_dictionary(user_dictionary(&[("我爱", "wo ai")])),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(ExpressionLearner {
        expressions: vec![PersonalExpression {
            text: "我爱".into(),
            syllables: vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()],
            uses: 1,
            last_tick: 1,
        }],
    }));
    type_keys(&mut engine, "woai");
    assert_eq!(
        engine
            .frame()
            .candidates
            .iter()
            .filter(|candidate| engine.resolve(&candidate.text) == "我爱")
            .count(),
        1
    );
}

#[test]
fn equal_personal_evidence_preserves_admission_order() {
    let mut engine = Engine::new(
        Base::from_dictionary(user_dictionary(&[("我", "wo"), ("艾", "ai")])),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(ExpressionLearner {
        expressions: vec![
            PersonalExpression {
                text: "我隘".into(),
                syllables: vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()],
                uses: 1,
                last_tick: 1,
            },
            PersonalExpression {
                text: "我爱".into(),
                syllables: vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()],
                uses: 1,
                last_tick: 1,
            },
        ],
    }));
    type_keys(&mut engine, "woai");
    let personal = engine
        .frame()
        .candidates
        .iter()
        .filter(|candidate| matches!(candidate.kind, CandidateKind::PersonalExpression { .. }))
        .map(|candidate| engine.resolve(&candidate.text).to_owned())
        .collect::<Vec<_>>();
    assert_eq!(personal, ["我隘", "我爱"]);
}

#[test]
fn separate_commits_recall_short_span_without_persisting_join() {
    let mut e = setup();
    output(&mut e, "wo", "我", 1, 9, 10);
    output(&mut e, "ai", "爱", 2, 9, 20);
    type_keys(&mut e, "woai");
    assert!(recalled(&e, "我爱"));
    let candidate = e
        .frame()
        .candidates
        .into_iter()
        .find(|c| matches!(c.kind, CandidateKind::PersonalExpression { .. }))
        .unwrap();
    assert_eq!(e.resolve(&candidate.text), "我爱");
}
#[test]
fn auxiliary_filtering_rebuilds_personal_expression_tokens_for_the_current_revision() {
    let mut e = setup();
    e.configure_auxiliary(engine::AuxiliaryConfig {
        enabled: true,
        ..engine::AuxiliaryConfig::default()
    })
    .unwrap();
    e.set_auxiliary_index(Some(
        engine::AuxiliaryIndex::parse("我爱\ths\n", engine::AuxiliaryWordRule::None).unwrap(),
    ));
    output(&mut e, "wo", "我", 1, 9, 10);
    output(&mut e, "ai", "爱", 2, 9, 20);
    type_keys(&mut e, "woai;hs");
    assert!(recalled(&e, "我爱"));
    let at = e
        .frame()
        .candidates
        .iter()
        .position(|candidate| {
            matches!(candidate.kind, CandidateKind::PersonalExpression { .. })
                && e.resolve(&candidate.text) == "我爱"
        })
        .unwrap();
    let selected = e.handle(KeyEvent::Select(at as u32));
    assert_eq!(selected.commit.as_deref(), Some("我爱"));
    assert!(selected.confirmed_expression.is_some());
}

#[test]
fn selected_short_span_promotes_once() {
    let mut e = setup();
    output(&mut e, "wo", "我", 1, 9, 10);
    output(&mut e, "ai", "爱", 2, 9, 20);
    type_keys(&mut e, "woai");
    assert!(recalled(&e, "我爱"));
    let at = e
        .frame()
        .candidates
        .iter()
        .position(|c| matches!(c.kind, CandidateKind::PersonalExpression { .. }))
        .unwrap();
    let frame = e.handle(KeyEvent::Select(at as u32));
    assert_eq!(
        frame.confirmed_expression.unwrap().syllables,
        vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()]
    );
    assert!(e.handle(KeyEvent::Space).confirmed_expression.is_none());
}
#[test]
fn short_term_receipts_are_scoped_and_idempotent() {
    for boundary in 0..8 {
        let mut e = setup();
        output(&mut e, "wo", "我", 1, 9, 10);
        e.observe_expression_output(1, 9, 11); // replay cannot double append
        match boundary {
            0 => e.clear_expression_memory(),
            1 => {
                e.handle(KeyEvent::Backspace);
            }
            2 => {
                e.handle(KeyEvent::Escape);
            }
            3 => {
                e.handle(KeyEvent::Enter);
            }
            4 => {
                e.handle(KeyEvent::Space);
            }
            5 => e.reset(),
            6 => e.advance_expression_time(300_010),
            _ => {}
        }
        output(
            &mut e,
            "ai",
            "爱",
            2,
            if boundary == 7 { 10 } else { 9 },
            if boundary == 6 { 300_020 } else { 20 },
        );
        type_keys(&mut e, "woai");
        assert!(!recalled(&e, "我爱"), "boundary {boundary}");
    }
    let mut e = setup();
    output(&mut e, "wo", "我", 1, 9, 10);
    e.observe_expression_output(1, 9, 11);
    output(&mut e, "ai", "爱", 2, 9, 20);
    type_keys(&mut e, "wowoai");
    assert!(!recalled(&e, "我我爱"));
}
#[test]
fn ephemeral_recall_is_full_exact_only() {
    for keys in ["wa", "woa", "woaihao"] {
        let mut e = setup();
        output(&mut e, "wo", "我", 1, 9, 10);
        output(&mut e, "ai", "爱", 2, 9, 20);
        type_keys(&mut e, keys);
        assert!(!recalled(&e, "我爱"), "{keys}");
    }
}

#[test]
fn security_config_raw_and_unacknowledged_outputs_break_chain() {
    for boundary in 0..5 {
        let mut e = setup();
        output(&mut e, "wo", "我", 1, 9, 10);
        match boundary {
            0 => {
                e.set_learning(false);
                e.set_learning(true);
            }
            1 => {
                e.set_max_candidates(7);
            }
            2 => {
                type_keys(&mut e, "x");
                assert!(e.handle(KeyEvent::Enter).confirmed_expression.is_none());
            }
            3 => {
                type_keys(&mut e, "hao");
                e.handle(KeyEvent::Space);
            }
            _ => {
                e.set_jianpin_enabled(false);
            }
        }
        output(&mut e, "ai", "爱", 2, 9, 20);
        type_keys(&mut e, "woai");
        assert!(!recalled(&e, "我爱"), "boundary {boundary}");
    }
}

#[test]
fn clear_invalidates_pending_output_and_expiry_is_injected() {
    let mut e = setup();
    output(&mut e, "wo", "我", 1, 9, 10);
    type_keys(&mut e, "ai");
    e.handle(KeyEvent::Space);
    e.clear_expression_memory();
    e.observe_expression_output(2, 9, 20);
    type_keys(&mut e, "woai");
    assert!(!recalled(&e, "我爱"));
}
