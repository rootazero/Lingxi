#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::lexicon::is_user;
use engine::testkit::{FakeLearner, user_dictionary};
use engine::{
    Base, CandidateKind, Dictionary, ENGLISH_RESOURCE_HEADER, Engine, EngineConfig, EnglishIndex,
    Frame, InputScheme, KeyEvent, TextRef,
};

fn engine_from(base: Base, scheme: InputScheme) -> Engine {
    Engine::new(base, EngineConfig::new(scheme))
}

fn type_keys(engine: &mut Engine, keys: &str) -> Frame {
    let mut frame = Frame::default();
    for key in keys.bytes() {
        frame = engine.handle(KeyEvent::Char(key));
    }
    frame
}

fn texts(engine: &Engine, frame: &Frame) -> Vec<String> {
    frame
        .candidates
        .iter()
        .map(|candidate| engine.resolve(&candidate.text).to_string())
        .collect()
}

fn english(rows: &[(&str, &str)]) -> EnglishIndex {
    let mut resource = String::from(ENGLISH_RESOURCE_HEADER);
    for (key, display) in rows {
        resource.push_str(&format!(
            "\n{key}\t{display}\t9000\tfixture\tfixture\tfixture"
        ));
    }
    EnglishIndex::from_bytes(resource.as_bytes()).unwrap()
}

#[test]
fn full_exact_word_outranks_segmented_sentence_through_engine() {
    let mut engine = engine_from(
        Base::from_dictionary(user_dictionary(&[
            ("是以", "shi yi"),
            ("是", "shi"),
            ("一", "yi"),
        ])),
        InputScheme::QuanPin,
    );

    let frame = type_keys(&mut engine, "shiyi");
    assert_eq!(&texts(&engine, &frame)[..2], ["是以", "是一"]);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert_eq!(frame.candidates[1].kind, CandidateKind::Sentence);
    assert_eq!(frame.candidates[0].key_span, 5);
    assert_eq!(frame.candidates[1].key_span, 5);
}

#[test]
fn weak_full_span_correction_stays_after_exact_sentence() {
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.set("correction_enabled", "1").unwrap();
    let mut engine = Engine::new(
        Base::from_dictionary(user_dictionary(&[
            ("你高", "ni gao"),
            ("你好", "ni hao"),
            ("你", "ni"),
            ("高", "gao"),
            ("好", "hao"),
        ])),
        config,
    );

    let frame = type_keys(&mut engine, "nigao");
    let candidates = texts(&engine, &frame);
    let exact = candidates.iter().position(|text| text == "你高").unwrap();
    let corrected = candidates.iter().position(|text| text == "你好").unwrap();
    assert!(exact < corrected, "{candidates:?}");
    assert_eq!(frame.candidates[exact].key_span, 5);
    assert_eq!(frame.candidates[corrected].key_span, 5);
}

#[test]
fn completion_is_eligible_but_cannot_pass_complete_candidate() {
    let mut engine = engine_from(
        Base::from_dictionary(user_dictionary(&[
            ("组合", "zu he"),
            ("组合词", "zu he ci"),
            ("组", "zu"),
        ])),
        InputScheme::QuanPin,
    );

    let frame = type_keys(&mut engine, "zuhe");
    let candidates = texts(&engine, &frame);
    let complete = candidates.iter().position(|text| text == "组合").unwrap();
    let completion = candidates.iter().position(|text| text == "组合词").unwrap();
    assert!(complete < completion, "{candidates:?}");
    assert_eq!(frame.candidates[complete].kind, CandidateKind::Word);
    assert_eq!(frame.candidates[completion].kind, CandidateKind::Completion);
    assert_eq!(frame.candidates[complete].key_span, 4);
    assert_eq!(frame.candidates[completion].key_span, 4);
}

fn modeled_primary_sentence(domain_weight: u32, transition: f32) -> Base {
    let dict = user_dictionary(&[("是", "shi"), ("一", "yi")]);
    let shi = dict.entries().find(|e| e.text == "是").unwrap().id;
    let yi = dict.entries().find(|e| e.text == "一").unwrap().id;
    let mut successors = vec![Vec::new(); dict.len()];
    successors[shi as usize].push((yi, transition));
    let model = lm::LanguageModel::from_tables(
        lm::LmTables::from_rows(successors, vec![(shi, transition)]).unwrap(),
    );
    let mut base = Base::from_dictionary(dict)
        .with_domain(
            Dictionary::parse_tsv(&format!(
                "是以\tshi yi\t{domain_weight}\n旁边\tpang bian\t1000\n"
            ))
            .unwrap(),
        )
        .with_english(english(&[("shiyi", "shiyi")]));
    base.lm = Some(model);
    base
}

#[test]
fn modeled_domain_whole_word_can_beat_primary_composition() {
    let mut engine = engine_from(modeled_primary_sentence(1000, -3.0), InputScheme::QuanPin);
    let frame = type_keys(&mut engine, "shiyi");
    let candidates = texts(&engine, &frame);
    assert_eq!(&candidates[..3], ["是以", "shiyi", "是一"]);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    // Existing English placement remains after the last full-span exact dictionary word.
    assert_eq!(frame.candidates[1].kind, CandidateKind::English);
    assert_eq!(frame.candidates[2].kind, CandidateKind::Sentence);
}

#[test]
fn natural_primary_sentence_can_beat_a_rare_domain_word() {
    let mut engine = engine_from(modeled_primary_sentence(1, -0.2), InputScheme::QuanPin);
    let frame = type_keys(&mut engine, "shiyi");
    assert_eq!(&texts(&engine, &frame)[..3], ["是一", "是以", "shiyi"]);
    assert_eq!(frame.candidates[0].kind, CandidateKind::Sentence);
}

#[test]
fn whole_word_bonus_rejects_invalid_values_without_mutating_configuration() {
    let mut config = EngineConfig::default();
    for value in ["-0.1", "NaN", "inf", "-inf"] {
        let before = config.clone();
        assert!(config.set("whole_word_bonus", value).is_err());
        assert_eq!(config, before);
    }
    for value in ["0", "0.5", "1", "2", "3", "4"] {
        config.set("whole_word_bonus", value).unwrap();
    }
}

#[test]
fn invalid_whole_expression_heat_does_not_destroy_a_valid_sentence_score() {
    for invalid in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
        // A rare domain word keeps competing with the sentence by score, so a broken heat
        // value would show up as the sentence losing first place.
        let dictionary = Dictionary::parse_tsv("是\tshi\t1000\n一\tyi\t1000\n").unwrap();
        let domain = Dictionary::parse_tsv("是以\tshi yi\t1\n旁边\tpang bian\t100000\n").unwrap();
        let learner = FakeLearner {
            weights: std::collections::HashMap::from([("是一".into(), invalid)]),
            ..FakeLearner::default()
        };
        let mut engine = Engine::new(
            Base::from_dictionary(dictionary).with_domain(domain),
            EngineConfig::default(),
        )
        .with_learner(Box::new(learner));
        let frame = type_keys(&mut engine, "shiyi");
        assert_eq!(
            engine.resolve(&frame.candidates[0].text),
            "是一",
            "{invalid}"
        );
    }
}

#[test]
fn repeated_public_frames_have_stable_candidate_order_and_identity() {
    let expected = {
        let mut engine = engine_from(
            Base::from_dictionary(user_dictionary(&[
                ("是以", "shi yi"),
                ("是", "shi"),
                ("一", "yi"),
            ])),
            InputScheme::QuanPin,
        );
        let frame = type_keys(&mut engine, "shiyi");
        frame
            .candidates
            .iter()
            .map(|candidate| {
                (
                    engine.resolve(&candidate.text).to_string(),
                    candidate.kind,
                    candidate.key_span,
                    candidate.text.clone(),
                )
            })
            .collect::<Vec<_>>()
    };

    for _ in 0..16 {
        let mut engine = engine_from(
            Base::from_dictionary(user_dictionary(&[
                ("是以", "shi yi"),
                ("是", "shi"),
                ("一", "yi"),
            ])),
            InputScheme::QuanPin,
        );
        let frame = type_keys(&mut engine, "shiyi");
        let actual = frame
            .candidates
            .iter()
            .map(|candidate| {
                (
                    engine.resolve(&candidate.text).to_string(),
                    candidate.kind,
                    candidate.key_span,
                    candidate.text.clone(),
                )
            })
            .collect::<Vec<_>>();
        assert_eq!(actual, expected);
    }
}

#[test]
fn same_reading_legacy_user_duplicate_keeps_static_owner() {
    let learner = FakeLearner {
        user: Some(user_dictionary(&[("是以", "shi yi")])),
        ..FakeLearner::default()
    };
    let mut engine = Engine::new(
        Base::from_dictionary(user_dictionary(&[
            ("是以", "shi yi"),
            ("是", "shi"),
            ("一", "yi"),
        ])),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner));

    let frame = type_keys(&mut engine, "shiyi");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "是以");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert!(matches!(frame.candidates[0].text, TextRef::Static { word_id } if !is_user(word_id)));
    assert_eq!(
        texts(&engine, &frame)
            .iter()
            .filter(|t| t.as_str() == "是以")
            .count(),
        1
    );
}

#[test]
fn shuangpin_fallback_is_a_serializable_word_candidate() {
    let mut engine = engine_from(
        Base::from_dictionary(
            Dictionary::parse_tsv(
                "阿婆\ta po\t9000\n阿潘\ta pan\t8000\n阿片\ta pian\t7000\n啊\ta\t6000",
            )
            .unwrap(),
        ),
        InputScheme::by_name("xiaohe").unwrap(),
    );
    engine.set_jianpin_enabled(false);

    let frame = type_keys(&mut engine, "ap");
    assert_eq!(engine.resolve(&frame.candidates[0].text), "阿婆");
    assert_eq!(frame.candidates[0].kind, CandidateKind::Word);
    assert_eq!(frame.candidates[0].key_span, 2);
}
