//! Rust is the only owner of digit spelling, choices and pin undo.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use dict::Dictionary;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};

fn engine() -> Engine {
    let dictionary =
        Dictionary::parse_tsv("开发\tkai fa\t10000\n你\tni\t9000\n你好\tni hao\t8000\n").unwrap();
    let mut config = EngineConfig::new(InputScheme::NineKey);
    config.correction_enabled = false;
    Engine::new(Base::from_dictionary(dictionary), config)
}
fn digits(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Digit(key));
    }
}
#[test]
fn choices_pin_preserves_remainder_and_backspace_unpins_first() {
    let mut engine = engine();
    digits(&mut engine, b"643226");
    let choices = engine.frame().pinyin_choices;
    let index = choices.iter().position(|c| c.text == "ni").unwrap();
    engine.handle(KeyEvent::SelectPinyin(index as u32));
    assert_eq!(engine.keys(), b"ni'3226");
    assert!(engine.handle(KeyEvent::Enter).commit.is_none());
    digits(&mut engine, b"4");
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"6432264");
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"643226");
}
#[test]
fn unresolved_confirmation_and_invalid_events_preserve_state() {
    let mut engine = engine();
    digits(&mut engine, b"999999");
    let before = engine.keys().to_vec();
    assert!(engine.handle(KeyEvent::Space).commit.is_none());
    assert!(engine.handle(KeyEvent::Enter).commit.is_none());
    engine.handle(KeyEvent::Digit(b'0'));
    engine.handle(KeyEvent::Char(b'a'));
    engine.handle(KeyEvent::SelectPinyin(u32::MAX));
    assert_eq!(engine.keys(), before);
    engine.reset();
    assert!(engine.frame().pinyin_choices.is_empty());
}
#[test]
fn dictionary_candidates_use_numeric_segmentation() {
    let mut engine = engine();
    digits(&mut engine, b"52432");
    let frame = engine.frame();
    assert_eq!(engine.display_pinyin(), "kai'fa");
    let index = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "开发")
        .unwrap();
    assert_eq!(frame.candidates[index].key_span, 5);
    assert_eq!(
        engine
            .handle(KeyEvent::Select(index as u32))
            .commit
            .as_deref(),
        Some("开发")
    );
}
#[test]
fn separator_and_scheme_switch_clear_choices() {
    let mut engine = engine();
    digits(&mut engine, b"641426");
    assert_eq!(engine.keys(), b"64'426");
    engine.set_scheme(InputScheme::QuanPin);
    assert!(engine.keys().is_empty());
    assert!(engine.frame().pinyin_choices.is_empty());
    engine.handle(KeyEvent::Digit(b'6'));
    assert!(engine.keys().is_empty());
}

#[test]
fn space_commits_covering_candidate_and_reports_canonical_learning() {
    let learner = engine::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine().with_learner(Box::new(learner));
    digits(&mut engine, b"52432");
    assert_eq!(
        engine.handle(KeyEvent::Space).commit.as_deref(),
        Some("开发")
    );
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    assert_eq!(
        commits[0].segments[0].syllables,
        vec![
            pinyin::syllable_id("kai").unwrap(),
            pinyin::syllable_id("fa").unwrap()
        ]
    );
    assert!(engine.frame().pinyin_choices.is_empty());
}

#[test]
fn mixed_raw_sentence_does_not_confirm_and_multiple_pins_undo_in_order() {
    let mut engine = engine();
    digits(&mut engine, b"64999999");
    assert!(engine.handle(KeyEvent::Space).commit.is_none());
    engine.reset();
    digits(&mut engine, b"64426");
    for text in ["ni", "hao"] {
        let index = engine
            .frame()
            .pinyin_choices
            .iter()
            .position(|c| c.text == text)
            .unwrap();
        engine.handle(KeyEvent::SelectPinyin(index as u32));
    }
    assert_eq!(engine.keys(), b"ni'hao'");
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"ni'426");
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"64426");
}
