#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::correction::{CorrectionProposal, KeyboardEdit};
use engine::testkit::{FakeLearner, correction_engine, user_dictionary};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use format::ValidatedL2Candidate;
use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, digest};
use format::commit_contract::{CursorAnchor, DocumentAnchor};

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

fn l2_candidate(engine: &Engine, text: &str) -> ValidatedL2Candidate {
    let stamp = engine.l2_registration_stamp();
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables: vec!["ni".into(), "hao".into()],
        normalized_syllables: vec!["ni".into(), "hao".into()],
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::Exact,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let proof = engine.prove_l2_candidate(&claim, &stamp).expect("proof");
    ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).expect("validated candidate")
}

fn correction_proposal() -> CorrectionProposal {
    CorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![
            engine::syllable_id("ni").unwrap(),
            engine::syllable_id("hao").unwrap(),
        ],
        edits: vec![KeyboardEdit {
            at: 4,
            from: Some(b'p'),
            to: Some(b'o'),
        }],
    }
}

#[test]
fn reload_base_invalidates_pending_composition_and_l2_registration() {
    let mut engine = Engine::new(
        Base::from_dictionary(user_dictionary(&[
            ("你", "ni"),
            ("好", "hao"),
            ("你好", "ni hao"),
        ])),
        EngineConfig::new(InputScheme::QuanPin),
    );
    type_keys(&mut engine, b"nihao");
    engine.set_commit_target(
        DocumentAnchor {
            document_id: digest(b"document"),
            document_revision: 1,
            target_prefix_utf8_digest: digest(b"prefix"),
            target_suffix_utf8_digest: digest(b"suffix"),
        },
        CursorAnchor {
            document_id: digest(b"document"),
            utf16_offset: 0,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"surrounding"),
        },
    );
    let stamp = engine.l2_registration_stamp();
    let candidate = l2_candidate(&engine, "你好");
    let ids = engine
        .register_l2_candidates(&[candidate], &stamp)
        .expect("registration");
    engine
        .publish_l2_candidates(&stamp, &ids)
        .expect("publication");
    assert!(engine.preview_l2_candidate(ids[0]).is_ok());

    engine.reload_base(Base::from_dictionary(user_dictionary(&[
        ("你", "ni"),
        ("好", "hao"),
        ("你好", "ni hao"),
    ])));

    assert!(engine.composition_snapshot().is_err());
    assert!(engine.last_commit().is_none());
    assert!(engine.preview_l2_candidate(ids[0]).is_err());

    type_keys(&mut engine, b"nihao");
    assert!(matches!(
        engine.composition_snapshot(),
        Err(engine::commit_preview::CommitPreviewError::InvalidParseProof)
    ));
    engine.set_commit_target(
        DocumentAnchor {
            document_id: digest(b"document"),
            document_revision: 1,
            target_prefix_utf8_digest: digest(b"prefix"),
            target_suffix_utf8_digest: digest(b"suffix"),
        },
        CursorAnchor {
            document_id: digest(b"document"),
            utf16_offset: 0,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"surrounding"),
        },
    );
    assert!(engine.composition_snapshot().is_ok());
}

#[test]
fn reload_base_invalidates_pending_correction_and_preserves_learner_attachment() {
    let learner = FakeLearner::default();
    let mut engine = correction_engine("quanpin").with_learner(Box::new(learner));
    type_keys(&mut engine, b"ni");
    select_text(&mut engine, "你");
    type_keys(&mut engine, b"nihap");
    let prepared = engine
        .prepare_correction(&correction_proposal())
        .expect("prepare correction");
    let token = engine.install_corrections(vec![prepared]).expect("install")[0];
    assert!(engine.prepare_correction(&correction_proposal()).is_ok());

    engine.reload_base(Base::from_dictionary(user_dictionary(&[
        ("你", "ni"),
        ("好", "hao"),
        ("你好", "ni hao"),
    ])));

    assert!(engine.last_commit().is_none());
    assert!(engine.select_correction(token).commit.is_none());
    assert!(engine.config().scheme.same_behavior(&InputScheme::QuanPin));
    assert!(engine.prepare_correction(&correction_proposal()).is_err());
}
