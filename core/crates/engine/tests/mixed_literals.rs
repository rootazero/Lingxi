//! Numeric panel characters remain literal within the engine-owned composition.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use dict::Dictionary;
use engine::testkit::FakeLearner;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent, SegmentSource};

fn engine(scheme: InputScheme) -> Engine {
    let dictionary = Dictionary::parse_tsv("米\tmi\t10000\n你\tni\t9000\n好\thao\t8000\n").unwrap();
    let mut config = EngineConfig::new(scheme);
    config.correction_enabled = false;
    Engine::new(Base::from_dictionary(dictionary), config)
}

#[test]
fn literal_digits_stay_marked_and_commit_with_the_candidate_in_every_scheme() {
    for name in [
        "quanpin",
        "xiaohe",
        "ziranma",
        "microsoft",
        "sogou",
        "abc",
        "jiajia",
        "ziguang",
        "ninekey",
    ] {
        let scheme = InputScheme::by_name(name).unwrap();
        let mut engine = engine(scheme.clone());
        if scheme == InputScheme::NineKey {
            for digit in b"64" {
                engine.handle(KeyEvent::Digit(*digit));
            }
            let mi = engine
                .frame()
                .pinyin_choices
                .iter()
                .position(|c| c.text == "mi")
                .unwrap();
            engine.handle(KeyEvent::SelectPinyin(mi as u32));
        } else {
            for key in b"mi" {
                engine.handle(KeyEvent::Char(*key));
            }
        }
        for digit in b"1029" {
            let frame = engine.handle(KeyEvent::Char(*digit));
            assert!(frame.commit.is_none(), "{scheme:?}");
        }
        assert!(engine.keys().ends_with(b"1029"), "{scheme:?}");
        assert!(
            engine
                .frame()
                .candidates
                .iter()
                .any(|c| engine.resolve(&c.text) == "米1029"),
            "{scheme:?}: {:?}",
            engine
                .frame()
                .candidates
                .iter()
                .map(|c| engine.resolve(&c.text).to_string())
                .collect::<Vec<_>>()
        );
        if scheme == InputScheme::NineKey {
            assert!(engine.frame().pinyin_choices.is_empty());
        }
        assert_eq!(
            engine.handle(KeyEvent::Space).commit.as_deref(),
            Some("米1029"),
            "{scheme:?}"
        );
        assert!(engine.keys().is_empty());
    }
}

#[test]
fn double_pinyin_display_restarts_after_a_literal_digit() {
    for name in [
        "quanpin",
        "xiaohe",
        "ziranma",
        "microsoft",
        "sogou",
        "abc",
        "jiajia",
        "ziguang",
    ] {
        let scheme = InputScheme::by_name(name).unwrap();
        let mut engine = engine(scheme.clone());
        for key in b"hc" {
            engine.handle(KeyEvent::Char(*key));
        }
        engine.handle(KeyEvent::Char(b'1'));
        for key in b"hca" {
            engine.handle(KeyEvent::Char(*key));
        }
        let expected = format!(
            "{}1{}",
            scheme.display_pinyin(b"hc"),
            scheme.display_pinyin(b"hca")
        );
        assert_eq!(engine.display_pinyin(), expected, "{name}");
    }
}

#[test]
fn literal_digits_preserve_full_span_fallback_and_do_not_become_learned_pinyin() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine(InputScheme::QuanPin).with_learner(Box::new(learner));
    for key in b"mi12" {
        engine.handle(KeyEvent::Char(*key));
    }
    assert_eq!(
        engine.handle(KeyEvent::Space).commit.as_deref(),
        Some("米12")
    );
    let commits = log.commits();
    let commit = commits.last().unwrap();
    assert!(commit.joined.is_none());
    assert!(commit.confirmed.is_none());
    let literals: Vec<_> = commit
        .segments
        .iter()
        .filter(|s| s.source == SegmentSource::Raw)
        .collect();
    assert_eq!(
        literals.iter().map(|s| s.text.as_str()).collect::<String>(),
        "12"
    );
    assert!(literals.iter().all(|s| s.syllables.is_empty()));
    for key in b"d0i" {
        engine.handle(KeyEvent::Char(*key));
    }
    let frame = engine.frame();
    assert_eq!(frame.candidates.first().unwrap().key_span, 3);
    assert_eq!(
        engine.handle(KeyEvent::Enter).commit.as_deref(),
        Some("d0i")
    );
}

#[test]
fn deleting_a_literal_tail_preserves_the_pin_and_enter_preserves_raw_digits() {
    let mut engine = engine(InputScheme::NineKey);
    for digit in b"64" {
        engine.handle(KeyEvent::Digit(*digit));
    }
    let mi = engine
        .frame()
        .pinyin_choices
        .iter()
        .position(|c| c.text == "mi")
        .unwrap();
    engine.handle(KeyEvent::SelectPinyin(mi as u32));
    engine.handle(KeyEvent::Char(b'1'));
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"mi'");
    engine.handle(KeyEvent::Char(b'6'));
    assert!(engine.frame().pinyin_choices.is_empty());
    assert_eq!(
        engine.handle(KeyEvent::Enter).commit.as_deref(),
        Some("mi'6")
    );
    engine.handle(KeyEvent::Digit(b'6'));
    assert!(!engine.frame().pinyin_choices.is_empty());
}

#[test]
fn numeric_literal_boundaries_survive_partial_selection_and_pin_undo() {
    let mut engine = engine(InputScheme::NineKey);
    for digit in b"64" {
        engine.handle(KeyEvent::Digit(*digit));
    }
    engine.handle(KeyEvent::Char(b'2'));
    let mi = engine
        .frame()
        .pinyin_choices
        .iter()
        .position(|c| c.text == "mi")
        .unwrap();
    engine.handle(KeyEvent::SelectPinyin(mi as u32));
    assert_eq!(engine.keys(), b"mi'2");
    assert!(engine.frame().pinyin_choices.is_empty());
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"mi'");
    engine.handle(KeyEvent::Backspace);
    assert_eq!(engine.keys(), b"64");
    engine.handle(KeyEvent::Char(b'3'));
    let frame = engine.frame();
    let prefix = frame
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == "米")
        .unwrap();
    assert!(
        engine
            .handle(KeyEvent::Select(prefix as u32))
            .commit
            .is_none()
    );
    assert_eq!(engine.keys(), b"3");
    assert!(engine.frame().pinyin_choices.is_empty());
    assert_eq!(
        engine.handle(KeyEvent::Space).commit.as_deref(),
        Some("米3")
    );
}
