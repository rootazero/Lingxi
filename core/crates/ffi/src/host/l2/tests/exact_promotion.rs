//! Complete Exact preference uses real Engine proofs in both input schemes.
use super::*;

const TARGET: &str = "你偎倚在我怀里";
const PINYIN: [&str; 7] = ["ni", "wei", "yi", "zai", "wo", "huai", "li"];
const DICTIONARY: &str = "你为一在我怀里\tni wei yi zai wo huai li\t1000\n你\tni\t100\n为\twei\t100\n偎\twei\t10\n一\tyi\t100\n倚\tyi\t10\n在\tzai\t100\n我\two\t100\n怀\thuai\t100\n里\tli\t100\n啊\ta\t100\n";

fn prepared(scheme: &str, keys: &str) -> (Host, L2RequestStamp, L2Result) {
    let host = Host::with_dictionary("", DICTIONARY);
    let inner = host.inner();
    inner
        .engine
        .set_scheme(pinyin::InputScheme::by_name(scheme).unwrap());
    for key in keys.bytes() {
        inner.engine.handle(engine::KeyEvent::Char(key));
    }
    inner.invalidate_candidates();
    // Model the target being outside the bounded L1 result, without adding its reading.
    let baseline = inner
        .engine
        .candidates(0, usize::MAX)
        .into_iter()
        .filter(|candidate| inner.engine.resolve(&candidate.text) != TARGET)
        .collect();
    inner.override_candidates_for_test(baseline);
    inner.ensure_candidates().unwrap();
    assert!(inner.engine.last_commit().is_none());
    let normalized = inner.engine.l2_request_pinyin().unwrap();
    assert_eq!(normalized, PINYIN.join(" "));
    let mut envelope = host.envelope();
    envelope.payload.normalized_pinyin = normalized.clone();
    let stamp = host.dispatch(envelope).stamp;
    host.inner()
        .set_first_row_count(host.inner().generation, 2)
        .unwrap();
    let mut claim = format::ai_contract::L2CandidateClaim {
        text: TARGET.into(),
        typed_syllables: PINYIN.map(String::from).to_vec(),
        normalized_syllables: PINYIN.map(String::from).to_vec(),
        continuation_syllables: vec![],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::Exact,
        source: format::ai_contract::CandidateSource::L2Candidate,
    };
    let registration = stamp.registration_stamp();
    claim.proof_digest = claim.digest_for(&registration);
    let proof = host
        .inner()
        .engine
        .prove_l2_candidate(&claim, &registration)
        .unwrap();
    let candidate =
        format::ValidatedL2Candidate::from_local_proof(claim, &registration, &proof).unwrap();
    let result = L2Result {
        schema_version: 1,
        request: stamp.clone(),
        replacement_candidates: vec![candidate],
        associations: vec![],
        sentence_candidate: None,
        decision: Some(promote_claim(&stamp, TARGET, &normalized, "")),
    };
    (host, stamp, result)
}

#[test]
fn complete_exact_oov_promotes_and_commits_in_quanpin_and_xiaohe() {
    for (scheme, keys) in [
        ("quanpin", "niweiyizaiwohuaili"),
        ("xiaohe", "niwwyizdwohkli"),
    ] {
        let (host, _, result) = prepared(scheme, keys);
        let baseline = baseline_texts(&host);
        assert!(!baseline.iter().any(|text| text == TARGET));
        use crate::ai_host::exports::L2_DIAGNOSTICS;
        L2_DIAGNOSTICS.with_borrow_mut(Vec::clear);
        assert_eq!(host.deliver(&result).0, LxStatus::Ok);
        let diagnostics = L2_DIAGNOSTICS.take();
        assert!(
            diagnostics.iter().any(|line| {
                line.contains("publication_ready")
                    && line.ends_with("response_count=1 accepted_count=1 rejected_count=0")
            }),
            "{diagnostics:?}"
        );
        assert!(
            host.inner()
                .l2_overlay
                .as_ref()
                .is_none_or(|view| view.result.replacement_candidates.is_empty()),
            "promotion uses no supplement slot"
        );
        let token = host.inner().promotion_token.as_ref().unwrap().0;
        apply_pending(&host);
        let mut expected = vec![TARGET.to_owned()];
        expected.extend(baseline);
        assert_eq!(projected_texts(&host), expected);
        let inner = host.inner();
        let target = inner.selection_target(0).unwrap();
        assert!(target.is_token_slot());
        let frame = inner
            .commit_target_with_intent(target, engine::SelectionIntent::Passive)
            .unwrap();
        let commit = unsafe {
            core::slice::from_raw_parts((*frame).commit.ptr, (*frame).commit.len as usize)
        };
        assert_eq!(std::str::from_utf8(commit).unwrap(), TARGET);
        assert!(inner.l2_projection.is_none());
        assert!(inner.promotion_token.is_none());
        assert!(inner.engine.select_l2_candidate(token).is_err());
    }
}

#[test]
fn complete_exact_promotion_preserves_the_completion_supplement() {
    let (host, stamp, mut result) = prepared("quanpin", "niweiyizaiwohuaili");
    let mut claim = (*result.replacement_candidates[0]).clone();
    claim.text.push('啊');
    claim.normalized_syllables.push("a".into());
    claim.continuation_syllables.push("a".into());
    claim.proof_kind = ProofKind::ExpressionCompletion;
    let registration = stamp.registration_stamp();
    claim.proof_digest = claim.digest_for(&registration);
    let proof = host
        .inner()
        .engine
        .prove_l2_candidate(&claim, &registration)
        .unwrap();
    result.replacement_candidates.push(
        format::ValidatedL2Candidate::from_local_proof(claim, &registration, &proof).unwrap(),
    );
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    apply_pending(&host);
    let inner = host.inner();
    assert_eq!(
        inner
            .l2_overlay
            .as_ref()
            .unwrap()
            .result
            .replacement_candidates
            .len(),
        1
    );
    assert_eq!(
        inner
            .l2_overlay
            .as_ref()
            .unwrap()
            .result
            .replacement_candidates[0]
            .text,
        format!("{TARGET}啊")
    );
    let token = inner.l2_overlay.as_ref().unwrap().token_ids[0];
    let generation = inner.generation;
    let frame = inner
        .select_l2_candidate_with_intent(token, generation, engine::SelectionIntent::Passive)
        .unwrap();
    let commit =
        unsafe { core::slice::from_raw_parts((*frame).commit.ptr, (*frame).commit.len as usize) };
    assert_eq!(std::str::from_utf8(commit).unwrap(), format!("{TARGET}啊"));
}

#[test]
fn complete_exact_pending_and_token_expire_after_input_changes() {
    let (host, _, result) = prepared("xiaohe", "niwwyizdwohkli");
    assert_eq!(host.deliver(&result).0, LxStatus::Ok);
    let inner = host.inner();
    let generation = inner.generation;
    let pending = inner.l2_promotion_readiness(generation).unwrap();
    let token = inner.promotion_token.as_ref().unwrap().0;
    inner
        .handle_key(engine::KeyEvent::Char(b'a'), false)
        .unwrap();
    assert!(
        inner
            .apply_l2_promotion(generation, pending.display_revision, pending.stable_id)
            .is_err()
    );
    assert!(inner.engine.select_l2_candidate(token).is_err());
    assert!(inner.l2_pending_promotion.is_none());
    assert!(inner.promotion_token.is_none());
}
