//! Inspect physical cleanup as well as the public stale-selection gate.
use super::*;
use crate::{KeyEvent, testkit::correction_engine};

fn registered() -> (Engine, L2RegistrationStamp, u64) {
    let mut engine = correction_engine("quanpin");
    for key in b"nihao" {
        engine.handle(KeyEvent::Char(*key));
    }
    let stamp = engine.l2_registration_stamp();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: "你好".into(),
        normalized_syllables: vec!["ni".into(), "hao".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: format::ai_contract::ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let proof = engine.prove_l2_candidate(&claim, &stamp).unwrap();
    let candidate = format::ValidatedL2Candidate::from_local_proof(claim, &stamp, &proof).unwrap();
    let ids = engine.register_l2_candidates(&[candidate], &stamp).unwrap();
    engine.publish_l2_candidates(&stamp, &ids).unwrap();
    (engine, stamp, ids[0])
}

#[test]
fn stale_rollback_reclaims_entries_instead_of_only_hiding_them() {
    let (mut engine, stamp, token) = registered();
    engine.handle(KeyEvent::Backspace);
    assert!(engine.validate_l2_stamp(&stamp).is_err());
    assert_eq!(
        engine.ai_commits.entries.len(),
        1,
        "stale memory is lazily reclaimed off Track A"
    );
    engine.discard_l2_candidates(&stamp).unwrap();
    assert!(engine.ai_commits.entries.is_empty());
    assert!(engine.preview_l2_candidate(token).is_err());
}

#[test]
fn reset_eagerly_reclaims_the_registration_not_just_its_revision() {
    let (mut engine, _, _) = registered();
    engine.reset();
    assert!(engine.ai_commits.entries.is_empty());
    assert!(engine.ai_commits.associations.is_empty());
    assert!(engine.ai_commits.target.is_none());
}
