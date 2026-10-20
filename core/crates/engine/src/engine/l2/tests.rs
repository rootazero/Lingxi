//! Inspect physical cleanup as well as the public stale-selection gate.
use super::*;
use crate::{KeyEvent, testkit::correction_engine};

fn registered() -> (Engine, L2RegistrationStamp, u64) {
    registered_engine(correction_engine("quanpin"))
}

fn registered_engine(mut engine: Engine) -> (Engine, L2RegistrationStamp, u64) {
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

/// L2 选择必须走与 L1 相同的 `finish_commit`：普通候选提交、一次性 token、
/// 默认不把 AI 词持久写进 L1 学习层。
#[test]
fn select_l2_candidate_commits_once_and_does_not_learn_by_default() {
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, stamp, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    assert!(engine.validate_l2_stamp(&stamp).is_ok());

    let frame = engine.select_l2_candidate(token).unwrap();
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert!(
        frame.preedit.is_empty(),
        "composition is consumed by commit"
    );
    assert!(frame.candidates.is_empty());
    assert!(engine.keys() == b"", "keys consumed");
    assert!(
        log.commits().is_empty(),
        "AI candidate is never written to the learning layer by default"
    );

    // 已消费：重复选择失败闭合，且不再产生第二次提交。
    assert_eq!(
        engine.select_l2_candidate(token).unwrap_err(),
        crate::L2TokenError::Unknown
    );
    assert!(log.commits().is_empty());
}

/// 只有显式用户学习开关（且全局 learning 仍开启）才允许把 AI 词写入学习层。
#[test]
fn select_l2_candidate_learns_only_on_explicit_opt_in() {
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, _, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    assert!(
        engine
            .select_l2_candidate_with_learning(token, true)
            .is_ok()
    );
    assert_eq!(log.commits().len(), 1, "explicit opt-in records one commit");
    assert_eq!(log.commits()[0].segments.len(), 1);
    assert_eq!(
        log.commits()[0].segments[0].source,
        crate::SegmentSource::L2Candidate
    );

    // 全局 learning 关闭时，显式开关也不得学习。
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, _, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    engine.set_learning(false);
    assert!(
        engine
            .select_l2_candidate_with_learning(token, true)
            .is_ok()
    );
    assert!(log.commits().is_empty());
}

/// 过期 stamp / 未知 token：无提交、无学习、不清注册表（token 仍可能被正确重试）。
#[test]
fn select_l2_candidate_fails_closed_without_commit_or_learning() {
    let learner = crate::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let (mut engine, _, token) =
        registered_engine(correction_engine("quanpin").with_learner(Box::new(learner)));
    assert_eq!(
        engine.select_l2_candidate(token + 1).unwrap_err(),
        crate::L2TokenError::Unknown
    );
    engine.handle(KeyEvent::Backspace);
    assert_eq!(
        engine.select_l2_candidate(token).unwrap_err(),
        crate::L2TokenError::Stale
    );
    assert!(log.commits().is_empty());
    assert_eq!(
        engine.ai_commits.entries.len(),
        1,
        "failed select keeps registry"
    );
}
