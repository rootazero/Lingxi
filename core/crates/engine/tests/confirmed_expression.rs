//! Complete-expression acceptance is distinct from incidental sentence word selection.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::correction::{CorrectionProposal, KeyboardEdit};
use engine::testkit::{FakeLearner, LearnLog, user_dictionary};
use engine::{
    Base, CandidateKind, Engine, EngineConfig, EnglishIndex, Frame, InputScheme, KeyEvent,
    SegmentSource, syllable_id,
};
use format::ValidatedL2Candidate;
use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, digest};
use format::commit_contract::{CursorAnchor, DocumentAnchor};

fn setup(rows: &[(&str, &str)]) -> (Engine, LearnLog) {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let base = Base::from_dictionary(user_dictionary(rows));
    let mut config = EngineConfig::new(InputScheme::QuanPin);
    config.correction_enabled = false;
    (
        Engine::new(base, config).with_learner(Box::new(learner)),
        log,
    )
}

fn type_keys(engine: &mut Engine, keys: &str) {
    for key in keys.bytes() {
        let frame = engine.handle(KeyEvent::Char(key));
        assert!(frame.commit.is_none());
        assert!(frame.confirmed_expression.is_none());
        assert!(!frame.truncated, "fixture must fit the existing key limit");
    }
}

fn select(engine: &mut Engine, text: &str) -> Frame {
    let index = engine
        .frame()
        .candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .unwrap_or_else(|| {
            panic!(
                "missing candidate {text}: {:?}",
                engine
                    .frame()
                    .candidates
                    .iter()
                    .map(|c| engine.resolve(&c.text))
                    .collect::<Vec<_>>()
            )
        });
    engine.handle(KeyEvent::Select(index as u32))
}

fn canonical(names: &str) -> Vec<u16> {
    names
        .split_whitespace()
        .map(|s| syllable_id(s).unwrap())
        .collect()
}

fn assert_expression(frame: &Frame, log: &LearnLog, text: &str, names: &str) {
    assert_eq!(frame.commit.as_deref(), Some(text));
    let commits = log.commits();
    assert_eq!(commits.len(), 1, "exactly one learner event per selection");
    let expression = commits[0].confirmed.as_ref().unwrap();
    assert_eq!(expression.text, text);
    assert_eq!(expression.syllables, canonical(names));
    assert_eq!(
        expression.sources,
        commits[0]
            .segments
            .iter()
            .map(|s| s.source)
            .collect::<Vec<_>>()
    );
    assert_eq!(frame.confirmed_expression.as_ref(), Some(expression));
}

#[test]
fn whole_selection_has_one_confirmed_expression() {
    for (rows, keys, expected, names, partial) in [
        (vec![("我爱", "wo ai")], "woai", "我爱", "wo ai", false),
        (
            vec![("我", "wo"), ("爱", "ai"), ("你", "ni")],
            "woaini",
            "我爱你",
            "wo ai ni",
            false,
        ),
        (
            vec![("我", "wo"), ("爱", "ai"), ("你", "ni")],
            "woaini",
            "我爱你",
            "wo ai ni",
            true,
        ),
    ] {
        let (mut engine, log) = setup(&rows);
        type_keys(&mut engine, keys);
        if partial {
            let frame = select(&mut engine, "我");
            assert!(frame.commit.is_none());
            assert!(frame.confirmed_expression.is_none());
            assert!(log.commits().is_empty());
        }
        let frame = select(&mut engine, if partial { "爱你" } else { expected });
        assert_expression(&frame, &log, expected, names);
        let commits = log.commits();
        let sentence_segments: Vec<_> = commits[0]
            .segments
            .iter()
            .filter(|s| s.source == SegmentSource::Sentence)
            .collect();
        assert!(sentence_segments.iter().all(|s| !s.selected));
        if expected == "我爱你" {
            assert_eq!(
                commits[0]
                    .confirmed
                    .as_ref()
                    .unwrap()
                    .sources
                    .iter()
                    .filter(|s| **s == SegmentSource::Sentence)
                    .count(),
                if partial { 2 } else { 3 }
            );
            assert!(!sentence_segments.is_empty());
            assert!(
                commits[0].joined.is_none(),
                "legacy joined semantics stay unchanged"
            );
        }
        assert!(engine.frame().confirmed_expression.is_none());
        assert!(
            engine
                .handle(KeyEvent::Space)
                .confirmed_expression
                .is_none()
        );
        assert_eq!(log.commits().len(), 1);
    }
}

fn target(engine: &mut Engine) {
    let document = digest(b"task3-fixture");
    engine.set_commit_target(
        DocumentAnchor {
            document_id: document,
            document_revision: 1,
            target_prefix_utf8_digest: digest(b"prefix"),
            target_suffix_utf8_digest: digest(b"suffix"),
        },
        CursorAnchor {
            document_id: document,
            utf16_offset: 0,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"surrounding"),
        },
    );
}

fn register(
    engine: &mut Engine,
    kind: ProofKind,
    text: &str,
    typed: &str,
    reading: &str,
    suffix: &str,
) -> u64 {
    let stamp = engine.l2_registration_stamp();
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables: typed.split_whitespace().map(str::to_owned).collect(),
        normalized_syllables: reading.split_whitespace().map(str::to_owned).collect(),
        continuation_syllables: suffix.split_whitespace().map(str::to_owned).collect(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: kind,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let proof = engine.prove_l2_candidate(&claim, &stamp).unwrap();
    let candidate = ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).unwrap();
    let ids = engine.register_l2_candidates(&[candidate], &stamp).unwrap();
    engine.publish_l2_candidates(&stamp, &ids).unwrap();
    ids[0]
}

#[test]
fn whole_selection_has_one_confirmed_expression_for_proved_l2() {
    for (kind, keys, text, typed, reading, suffix) in [
        (ProofKind::Exact, "woai", "我爱", "wo ai", "wo ai", ""),
        (ProofKind::Correction, "woan", "我昂", "wo an", "wo ang", ""),
        (
            ProofKind::BoundedContinuation,
            "wo",
            "我爱",
            "wo",
            "wo ai",
            "ai",
        ),
    ] {
        let (mut engine, log) = setup(&[("我", "wo"), ("爱", "ai"), ("昂", "ang")]);
        engine.set_fuzzy_mask(pinyin::FuzzyMask::NONE.with(pinyin::FuzzyRule::AnAng, true));
        type_keys(&mut engine, keys);
        let token = register(&mut engine, kind, text, typed, reading, suffix);
        assert!(log.commits().is_empty());
        let frame = engine
            .select_l2_candidate_with_learning(token, true)
            .unwrap();
        assert_expression(&frame, &log, text, reading);
        assert_eq!(
            log.commits()[0].segments[0].source,
            SegmentSource::L2Candidate
        );
        assert!(
            engine
                .select_l2_candidate_with_learning(token, true)
                .is_err()
        );
        assert_eq!(log.commits().len(), 1);
        assert!(engine.frame().confirmed_expression.is_none());
    }
}

#[test]
fn keyboard_correction_uses_the_proved_reading_once() {
    let (mut engine, log) = setup(&[("你好", "ni hao")]);
    type_keys(&mut engine, "nihap");
    let proposal = CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: canonical("ni hao"),
        edits: vec![KeyboardEdit {
            at: 4,
            from: Some(b'p'),
            to: Some(b'o'),
        }],
    };
    let prepared = engine.prepare_correction(&proposal).unwrap();
    let token = engine.install_corrections(vec![prepared]).unwrap()[0];
    assert!(log.commits().is_empty());
    assert_expression(&engine.select_correction(token), &log, "你好", "ni hao");
    assert!(
        engine
            .select_correction(token)
            .confirmed_expression
            .is_none()
    );
    assert!(engine.frame().confirmed_expression.is_none());
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn expression_length_boundaries_use_real_engine_and_preserve_word_events() {
    for length in [1, 2, 8, 9, 16, 17] {
        let (mut engine, log) = setup(&[("啊", "a")]);
        let text = "啊".repeat(length);
        type_keys(&mut engine, &"a".repeat(length));
        let frame = select(&mut engine, &text);
        let commits = log.commits();
        assert_eq!(commits.len(), 1);
        assert_eq!(commits[0].segments.len(), length);
        assert_eq!(frame.commit.as_deref(), Some(text.as_str()));
        if (1..=16).contains(&length) {
            assert_expression(&frame, &log, &text, &vec!["a"; length].join(" "));
        } else {
            assert!(commits[0].confirmed.is_none());
            assert!(frame.confirmed_expression.is_none());
        }
    }
}

#[test]
fn same_text_keeps_each_selected_canonical_reading() {
    for (keys, names) in [("xingle", "xing le"), ("hangle", "hang le")] {
        let (mut engine, log) = setup(&[("行乐", "xing le"), ("行乐", "hang le")]);
        type_keys(&mut engine, keys);
        assert_expression(&select(&mut engine, "行乐"), &log, "行乐", names);
    }
}

#[test]
fn unconfirmed_or_unreadable_input_has_no_expression() {
    let (mut engine, log) = setup(&[("我", "wo"), ("爱", "ai")]);
    target(&mut engine);
    type_keys(&mut engine, "woai");
    let preview = engine
        .preview_default_commit(engine.composition_snapshot().unwrap())
        .unwrap();
    assert_eq!(preview.selected_text(), "我爱");
    assert!(engine.frame().confirmed_expression.is_none());
    assert!(log.commits().is_empty());
    let cancelled = engine.handle(KeyEvent::Escape);
    assert!(cancelled.commit.is_none() && cancelled.confirmed_expression.is_none());
    assert!(log.commits().is_empty());
    for keys in ["woi", "woai"] {
        type_keys(&mut engine, keys);
        let raw = engine.handle(KeyEvent::Enter);
        assert_eq!(raw.commit.as_deref(), Some(keys));
        assert!(raw.confirmed_expression.is_none());
        assert!(log.commits().is_empty());
    }
    type_keys(&mut engine, "woiai");
    let partial = select(&mut engine, "我");
    assert!(partial.commit.is_none() && partial.confirmed_expression.is_none());
    let raw = select(&mut engine, "iai");
    assert_eq!(raw.commit.as_deref(), Some("我iai"));
    assert!(raw.confirmed_expression.is_none());
    assert!(log.commits().last().unwrap().confirmed.is_none());

    let (mut engine, log) = setup(&[("我爱", "wo ai")]);
    engine.set_learning(false);
    type_keys(&mut engine, "woai");
    let disabled = select(&mut engine, "我爱");
    assert_eq!(disabled.commit.as_deref(), Some("我爱"));
    assert!(disabled.confirmed_expression.is_none());
    assert!(log.commits().is_empty());
}

#[test]
fn reset_then_fresh_preview_does_not_repeat_confirmed_expression() {
    let (mut engine, log) = setup(&[("我爱", "wo ai")]);
    target(&mut engine);
    type_keys(&mut engine, "woai");
    assert_expression(&select(&mut engine, "我爱"), &log, "我爱", "wo ai");
    engine.reset();
    target(&mut engine);
    type_keys(&mut engine, "woai");
    let preview = engine
        .preview_default_commit(engine.composition_snapshot().unwrap())
        .unwrap();
    assert_eq!(preview.selected_text(), "我爱");
    assert!(engine.frame().confirmed_expression.is_none());
    assert_eq!(log.commits().len(), 1, "preview must not learn again");
}

#[test]
fn incomplete_dictionary_reading_does_not_create_expression() {
    let (mut engine, log) = setup(&[("阿啊", "a")]);
    type_keys(&mut engine, "a");
    let frame = select(&mut engine, "阿啊");
    assert_eq!(frame.commit.as_deref(), Some("阿啊"));
    assert!(frame.confirmed_expression.is_none());
    assert_eq!(log.commits().len(), 1);
    assert!(log.commits()[0].confirmed.is_none());
}

#[test]
fn english_and_non_han_words_have_no_expression() {
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let base = Base::from_dictionary(user_dictionary(&[("我", "wo")])).with_english(
        EnglishIndex::from_bytes(
            format!(
                "{}\napp\tapp\t9000\tmeasured\ttest\tenglish",
                engine::ENGLISH_RESOURCE_HEADER
            )
            .as_bytes(),
        )
        .unwrap(),
    );
    let mut engine =
        Engine::new(base, EngineConfig::new(InputScheme::QuanPin)).with_learner(Box::new(learner));
    type_keys(&mut engine, "app");
    assert!(
        engine
            .frame()
            .candidates
            .iter()
            .any(|c| c.kind == CandidateKind::English)
    );
    let frame = select(&mut engine, "app");
    assert_eq!(frame.commit.as_deref(), Some("app"));
    assert!(frame.confirmed_expression.is_none());
    assert!(log.commits()[0].confirmed.is_none());

    let (mut engine, log) = setup(&[("阿A", "a a")]);
    type_keys(&mut engine, "aa");
    assert!(select(&mut engine, "阿A").confirmed_expression.is_none());
    assert!(log.commits()[0].confirmed.is_none());
}

#[test]
fn l2_learning_permission_is_required_for_expression_fact() {
    for global_learning in [true, false] {
        for allow in [true, false] {
            let (mut engine, log) = setup(&[("我", "wo"), ("爱", "ai")]);
            engine.set_learning(global_learning);
            type_keys(&mut engine, "woai");
            let token = register(&mut engine, ProofKind::Exact, "我爱", "wo ai", "wo ai", "");
            let frame = engine
                .select_l2_candidate_with_learning(token, allow)
                .unwrap();
            assert_eq!(frame.commit.as_deref(), Some("我爱"));
            assert_eq!(
                frame.confirmed_expression.is_some(),
                global_learning && allow
            );
            assert_eq!(log.commits().len(), usize::from(global_learning && allow));
        }
    }
}
