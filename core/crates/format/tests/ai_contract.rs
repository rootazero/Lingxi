#![allow(clippy::unwrap_used, clippy::expect_used)]
use format::ai_contract::*;
use format::parse_proof::*;

fn stamp() -> L2RegistrationStamp {
    L2RegistrationStamp {
        composition_revision: 1,
        generation: 1,
        engine_instance: 1,
        dictionary_epoch: 0,
        scheme: "quanpin".into(),
        raw_key_digest: digest(b"ni"),
        normalized_key_digest: canonical_key_digest("quanpin", b"ni"),
        remaining_key_span: ByteSpan { start: 0, end: 2 },
        context_revision: 1,
    }
}
fn candidate(s: &L2RegistrationStamp) -> L2CandidateClaim {
    let mut c = L2CandidateClaim {
        text: "你".into(),
        typed_syllables: vec!["ni".into()],
        normalized_syllables: vec!["ni".into()],
        continuation_syllables: Vec::new(),
        key_span: s.remaining_key_span,
        proof_digest: [1; 32],
        proof_kind: ProofKind::Exact,
        source: CandidateSource::L2Candidate,
    };
    c.proof_digest = c.digest_for(s);
    c
}
fn proof(s: &L2RegistrationStamp) -> ParseProof {
    ParseProof {
        scheme: s.scheme.clone(),
        raw_digest: s.raw_key_digest,
        normalized_digest: s.normalized_key_digest,
        syllable_path: vec![SyllableSpan {
            syllable: "ni".into(),
            key_span: s.remaining_key_span,
        }],
        candidate_readings: vec![ReadingSpan {
            text: "你".into(),
            typed_syllables: vec!["ni".into()],
            normalized_syllables: vec!["ni".into()],
            continuation_syllables: Vec::new(),
            key_span: s.remaining_key_span,
            proof_kind: ProofKind::Exact,
        }],
        remaining_key_span: s.remaining_key_span,
        engine_instance: s.engine_instance,
        dictionary_epoch: s.dictionary_epoch,
    }
}
#[test]
fn validated_constructor_requires_matching_reading_proof() {
    let s = stamp();
    let good = candidate(&s);
    let validated = ValidatedL2Candidate::from_local_proof(good.clone(), &s, &proof(&s)).unwrap();
    assert_eq!(validated.text, "你");
    let mut normalized = good;
    normalized.proof_kind = ProofKind::DeterministicNormalized;
    assert!(
        normalized.validate().is_err(),
        "normalized path is not implemented"
    );
    let mut c = candidate(&s);
    c.text = "好".into();
    c.proof_digest = c.digest_for(&s);
    assert!(
        c.validate().is_ok(),
        "a valid shape is not a local reading proof"
    );
    assert!(
        ValidatedL2Candidate::from_local_proof(c, &s, &proof(&s)).is_err(),
        "reading text is independently bound"
    );
}
#[test]
fn registration_nonzero_ids_and_span_bounds() {
    let s = stamp();
    s.validate().unwrap();
    let mutations: Vec<fn(&mut L2RegistrationStamp)> = vec![
        |s| s.generation = 0,
        |s| s.composition_revision = 0,
        |s| s.engine_instance = 0,
        |s| s.raw_key_digest = [0; 32],
        |s| s.normalized_key_digest = [0; 32],
        |s| {
            s.remaining_key_span = ByteSpan {
                start: u64::MAX,
                end: 2,
            }
        },
        |s| s.remaining_key_span.end = 4097,
        |s| s.scheme = "other".into(),
    ];
    for change in mutations {
        let mut bad = s.clone();
        change(&mut bad);
        assert!(bad.validate().is_err());
    }
}
#[test]
fn proof_binds_scheme_engine_dictionary_both_digests_and_full_remaining_span() {
    let s = stamp();
    let c = candidate(&s);
    let p = proof(&s);
    p.validate_candidate(&s, &c).unwrap();
    let changes: Vec<fn(&mut ParseProof)> = vec![
        |p| p.engine_instance += 1,
        |p| p.dictionary_epoch += 1,
        |p| p.scheme = "xiaohe".into(),
        |p| std::mem::swap(&mut p.raw_digest, &mut p.normalized_digest),
        |p| p.remaining_key_span.end += 1,
        |p| p.syllable_path[0].key_span.start += 1,
        |p| p.candidate_readings[0].text = "好".into(),
        |p| p.candidate_readings[0].normalized_syllables[0] = "hao".into(),
    ];
    for change in changes {
        let mut bad = p.clone();
        change(&mut bad);
        assert!(bad.validate_candidate(&s, &c).is_err());
    }
}
#[test]
fn sentence_candidate_claim_rejects_unbounded_spans_and_accepts_bounded_shape() {
    let valid = L2SentenceCandidateClaim {
        text: "她发的信息".into(),
        typed_syllables: vec!["ta".into(), "fa".into()],
        normalized_syllables: vec![
            "ta".into(),
            "fa".into(),
            "de".into(),
            "xin".into(),
            "xi".into(),
        ],
        source_span: ByteSpan { start: 0, end: 6 },
        completion_span: ByteSpan { start: 6, end: 15 },
        context_anchor: SentenceContextAnchor {
            revision: 1,
            digest: [1; 32],
        },
        terminal: true,
    };
    valid.validate().unwrap();

    let mutations: Vec<fn(&mut L2SentenceCandidateClaim)> = vec![
        |claim| claim.completion_span.start = 7,
        |claim| claim.completion_span.end = 16,
        |claim| claim.source_span.end = 5,
        |claim| claim.text = "她发的信息".repeat(20),
        |claim| claim.context_anchor.digest = [0; 32],
    ];
    for mutate in mutations {
        let mut invalid = valid.clone();
        mutate(&mut invalid);
        assert!(invalid.validate().is_err());
    }
}

#[test]
fn candidate_identity_requires_bound_text_proof_and_source_specific_token() {
    let s = stamp();
    let c = candidate(&s);
    let id = CandidateIdentity {
        frame_id: 1,
        id: 1,
        source: CandidateSource::L2Candidate,
        text: c.text,
        key_span: c.key_span,
        l1_base_id: None,
        l2_token_id: Some(9),
        proof_digest: c.proof_digest,
    };
    id.validate().unwrap();
    let mutations: Vec<fn(&mut CandidateIdentity)> = vec![
        |c| c.frame_id = 0,
        |c| c.id = 0,
        |c| c.proof_digest = [0; 32],
        |c| c.l2_token_id = Some(0),
        |c| c.l2_token_id = None,
        |c| c.l1_base_id = Some(1),
        |c| c.text = "你".repeat(17),
        |c| c.text = "你\t".into(),
        |c| c.source = CandidateSource::L1,
    ];
    for change in mutations {
        let mut bad = id.clone();
        change(&mut bad);
        assert!(bad.validate().is_err());
    }
    let association = AssociationIdentity {
        frame_id: 1,
        id: 1,
        source: CommitSource::Association,
        text: "继续".into(),
        anchor_digest: [0; 32],
    };
    assert!(association.validate().is_err());
}
#[test]
fn fingerprints_distinguish_key_domains_but_do_not_claim_authentication() {
    assert_ne!(digest(b"ni"), canonical_key_digest("quanpin", b"ni"));
    assert_ne!(
        canonical_key_digest("quanpin", b"ni"),
        canonical_key_digest("xiaohe", b"ni")
    );
    assert_eq!(
        canonical_key_digest("quanpin", b"NI"),
        canonical_key_digest("quanpin", b"ni")
    );
}

#[test]
fn expression_completion_proof_kind_exists() {
    let _kind = ProofKind::ExpressionCompletion;
}

fn expression_completion_claim() -> L2CandidateClaim {
    L2CandidateClaim {
        text: "千里之行始于足下".into(),
        typed_syllables: vec!["qian".into(), "li".into(), "zhi".into(), "xing".into()],
        normalized_syllables: vec![
            "qian".into(),
            "li".into(),
            "zhi".into(),
            "xing".into(),
            "shi".into(),
            "yu".into(),
            "zu".into(),
            "xia".into(),
        ],
        continuation_syllables: vec!["shi".into(), "yu".into(), "zu".into(), "xia".into()],
        key_span: ByteSpan { start: 0, end: 100 },
        proof_digest: [1; 32],
        proof_kind: ProofKind::ExpressionCompletion,
        source: CandidateSource::L2Candidate,
    }
}

#[test]
fn expression_completion_validates_with_sentence_caps() {
    assert!(expression_completion_claim().validate().is_ok());

    let text = "千里之行始于足下不积跬步无以至千里";
    let syllables = [
        "qian", "li", "zhi", "xing", "shi", "yu", "zu", "xia", "bu", "ji", "kui", "bu", "wu", "yi",
        "zhi", "qian", "li",
    ];
    let mut long = expression_completion_claim();
    long.text = text.into();
    long.typed_syllables = syllables[..4].iter().map(|s| s.to_string()).collect();
    long.normalized_syllables = syllables.iter().map(|s| s.to_string()).collect();
    long.continuation_syllables = syllables[4..].iter().map(|s| s.to_string()).collect();
    assert!(
        long.validate().is_ok(),
        "17 Han characters must use sentence caps"
    );
}

#[test]
fn expression_completion_rejects_mismatched_prefix_or_suffix() {
    let mut short_typed = expression_completion_claim();
    short_typed.typed_syllables.truncate(3);
    short_typed.normalized_syllables.truncate(7);
    short_typed.continuation_syllables = short_typed.normalized_syllables[3..].to_vec();
    short_typed.text = "千里之行始于足".into();
    assert!(short_typed.validate().is_err(), "typed syllables < 4");

    let mut empty_continuation = expression_completion_claim();
    empty_continuation.typed_syllables = empty_continuation.normalized_syllables.clone();
    empty_continuation.continuation_syllables.clear();
    assert!(empty_continuation.validate().is_err(), "empty continuation");

    let mut mismatched_prefix = expression_completion_claim();
    mismatched_prefix.typed_syllables[3] = "hang".into();
    assert!(
        mismatched_prefix.validate().is_err(),
        "typed/normalized prefix mismatch"
    );

    let mut mismatched_suffix = expression_completion_claim();
    mismatched_suffix.continuation_syllables[0] = "si".into();
    assert!(
        mismatched_suffix.validate().is_err(),
        "continuation/normalized suffix mismatch"
    );
}

#[test]
fn expression_completion_rejects_non_han_and_oversized_text() {
    let mut non_han = expression_completion_claim();
    non_han.text = "千里之行始于足下abc".into();
    assert!(non_han.validate().is_err());

    let mut oversized = expression_completion_claim();
    oversized.text = "千".repeat(65);
    oversized.normalized_syllables = vec!["qian".into(); 65];
    oversized.typed_syllables = vec!["qian".into(); 4];
    oversized.continuation_syllables = vec!["qian".into(); 61];
    assert!(
        oversized.validate().is_err(),
        "sentence cap is 64 characters"
    );
}
