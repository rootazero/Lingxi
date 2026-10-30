#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::HashMap;

use engine::testkit::{FakeLearner, sample_base_with_lm, sample_dictionary};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

fn select_text(engine: &mut Engine, text: &str) {
    let frame = engine.frame();
    let index = frame
        .candidates
        .iter()
        .position(|candidate| engine.resolve(&candidate.text) == text)
        .expect("candidate exists");
    engine.handle(KeyEvent::Select(
        u32::try_from(index).expect("candidate index fits"),
    ));
}

#[test]
fn predictions_are_empty_without_lm_or_context() {
    let without_lm = Engine::new(
        Base::from_dictionary(sample_dictionary()),
        EngineConfig::new(InputScheme::QuanPin),
    );
    assert!(without_lm.predictions(8).is_empty());

    let with_lm = Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    assert!(with_lm.predictions(8).is_empty());
}

#[test]
fn predictions_are_bounded_static_successors() {
    let mut engine = Engine::new(
        sample_base_with_lm(),
        EngineConfig::new(InputScheme::QuanPin),
    );
    let learner = FakeLearner {
        bigrams: HashMap::from([(("我".into(), "个人词".into()), (0.0, 1.0))]),
        ..FakeLearner::default()
    };
    engine = engine.with_learner(Box::new(learner));

    type_keys(&mut engine, b"wo");
    select_text(&mut engine, "我");

    let predictions = engine.predictions(2);
    assert_eq!(
        predictions
            .iter()
            .map(|candidate| engine.resolve(&candidate.text))
            .collect::<Vec<_>>(),
        ["线", "是"]
    );
    assert!(
        predictions
            .iter()
            .all(|candidate| engine.resolve(&candidate.text) != "个人词")
    );
    assert_eq!(engine.predictions(0), Vec::new());
}
