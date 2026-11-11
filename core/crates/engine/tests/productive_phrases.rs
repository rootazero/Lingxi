#![allow(clippy::expect_used, clippy::unwrap_used)]

use engine::testkit::user_dictionary;
use engine::{Base, CandidateKind, Engine, EngineConfig, InputScheme};

fn type_keys(engine: &mut Engine, keys: &str) -> engine::Frame {
    let mut frame = engine::Frame::default();
    for key in keys.bytes() {
        frame = engine.handle(engine::KeyEvent::Char(key));
    }
    frame
}

fn candidate_texts(engine: &Engine, frame: &engine::Frame) -> Vec<String> {
    frame
        .candidates
        .iter()
        .map(|candidate| engine.resolve(&candidate.text).to_string())
        .collect()
}

#[test]
fn productive_compositions_with_shared_terminal_word_reach_the_first_page() {
    let dictionary = user_dictionary(&[
        ("是", "shi"),
        ("以", "yi"),
        ("一", "yi"),
        ("输入", "shu ru"),
    ]);
    let mut engine = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    );

    let frame = type_keys(&mut engine, "shiyishuru");
    let texts = candidate_texts(&engine, &frame);
    let first_page = texts.iter().take(5).collect::<Vec<_>>();

    for expected in ["是以输入", "是一输入"] {
        assert!(
            first_page.iter().any(|text| text == &expected),
            "{expected} missing from first page: {texts:?}"
        );
    }
    assert!(
        frame
            .candidates
            .iter()
            .filter(|candidate| candidate.kind == CandidateKind::Sentence)
            .count()
            >= 2
    );
}

#[test]
fn rebuilding_and_retyping_preserves_the_same_composition_order() {
    let make_engine = || {
        Engine::new(
            Base::from_dictionary(user_dictionary(&[
                ("是", "shi"),
                ("以", "yi"),
                ("一", "yi"),
                ("输入", "shu ru"),
            ])),
            EngineConfig::new(InputScheme::QuanPin),
        )
    };

    let mut first = make_engine();
    let first_frame = type_keys(&mut first, "shiyishuru");
    let expected = candidate_texts(&first, &first_frame);

    let mut second = make_engine();
    let mut frame = engine::Frame::default();
    for key in "shiyishuru".bytes() {
        frame = second.handle(engine::KeyEvent::Char(key));
    }
    assert_eq!(candidate_texts(&second, &frame), expected);
}
