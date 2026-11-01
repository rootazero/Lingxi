//! Verified independent outputs are ephemeral until an explicit span selection.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::testkit::{FakeLearner, user_dictionary};
use engine::{Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent, syllable_id};

fn setup() -> Engine {
    Engine::new(
        Base::from_dictionary(user_dictionary(&[
            ("我", "wo"),
            ("爱", "ai"),
            ("好", "hao"),
        ])),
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
