//! Provider claims are checked against a real Engine, not a mirrored validator.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l2_contract::*;
use ai::{ContextRecord, TrackBCContextSegment};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use format::ai_contract::{
    ByteSpan, CandidateSource, CommitSource, L2CandidateClaim, L2SentenceCandidateClaim, ProofKind,
    SentenceContextAnchor, ValidatedL2Candidate, digest,
};
use format::constants::AI_CONTRACT_SCHEMA;
use format::parse_proof::{ParseProof, ReadingSpan, SyllableSpan};

fn local_context() -> ContextRecord {
    ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 1,
            text: "前文".into(),
        }],
    }
}
fn enable_associations(stamp: &mut L2RequestStamp) {
    stamp.association_mode = AssociationMode::Enabled;
    stamp.context_digest = context_digest(Some(&local_context())).unwrap();
}

#[test]
fn engine_initial_context_epoch_zero_and_same_revision_content_binding() {
    let (e, mut s) = setup();
    assert_eq!(s.context_revision, 0);
    s.validate().unwrap();
    enable_associations(&mut s);
    let r = response(vec![]);
    let mut changed = local_context();
    changed.segments[0].text = "另文".into();
    assert!(
        r.validate_locally(&s, &s, Some(&changed), &[], |_, _| None)
            .is_err()
    );
    changed = local_context();
    changed.segments[0].segment_id += 1;
    assert!(
        r.validate_locally(&s, &s, Some(&changed), &[], |_, _| None)
            .is_err()
    );
    let out = validate(&r, &e, &s);
    assert_eq!(
        out.associations()[0].anchor.context_digest,
        s.context_digest
    );
    let mut next = s.clone();
    next.context_digest = context_digest(Some(&changed)).unwrap();
    assert!(out.as_result().validate_against(&next).is_err());
}

#[test]
fn equal_candidate_and_association_text_keep_source_specific_identities() {
    let (mut e, mut s) = setup();
    enable_associations(&mut s);
    let mut r = response(vec![word("你好", "ni hao")]);
    r.associations[0].text = "你好".into();
    let out = validate(&r, &e, &s);
    let (candidates, stamp) = out.registration_input();
    assert_eq!(candidates.len(), 1);
    assert_eq!(out.associations().len(), 1);
    assert_eq!(candidates[0].text, out.associations()[0].identity.text);
    let ids = e.register_l2_candidates(candidates, &stamp).unwrap();
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let prepared = e.preview_l2_candidate(ids[0]).unwrap();
    assert_eq!(prepared.source(), CommitSource::L2Candidate);
    assert_eq!(
        out.associations()[0].identity.source,
        CommitSource::Association
    );
}

#[test]
fn model_confidence_survives_local_validation() {
    let (e, s) = setup();
    let mut r = response(vec![word("你好", "ni hao")]);
    r.words[0].model_confidence_bps = 4321;

    let out = validate(&r, &e, &s);

    assert_eq!(
        out.as_result().replacement_candidates[0].model_confidence_bps(),
        4321
    );
}

#[test]
fn exact_context_candidate_survives_provider_and_local_validation() {
    let dictionary = engine::testkit::user_dictionary(&[
        ("她", "ta"),
        ("发", "fa"),
        ("的", "de"),
        ("信", "xin"),
        ("息", "xi"),
    ]);
    let mut engine = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    );
    for key in b"tafadexinxi" {
        engine.handle(KeyEvent::Char(*key));
    }
    let registration = engine.l2_registration_stamp();
    let context = ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 1,
            text: "昨晚她把".into(),
        }],
    };
    let request = request_for_stamp(
        &registration,
        AssociationMode::Enabled,
        context_digest(Some(&context)).unwrap(),
    );
    let response = L2ProviderResponse {
        words: vec![word("她发的信息", "ta fa de xin xi")],
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    };

    let validated = response
        .validate_locally(&request, &request, Some(&context), &[], |claim, stamp| {
            engine.prove_l2_candidate(claim, stamp).ok()
        })
        .unwrap();

    assert_eq!(validated.as_result().replacement_candidates.len(), 1);
    assert_eq!(
        validated.as_result().replacement_candidates[0].text,
        "她发的信息"
    );
    assert!(validated.associations().is_empty());
}

fn setup() -> (Engine, L2RequestStamp) {
    let dictionary = engine::testkit::user_dictionary(&[
        ("你", "ni"),
        ("好", "hao"),
        ("拟", "ni"),
        ("你好", "ni hao"),
    ]);
    let mut e = Engine::new(
        Base::from_dictionary(dictionary),
        EngineConfig::new(InputScheme::QuanPin),
    );
    e.set_commit_target(
        format::commit_contract::DocumentAnchor {
            document_id: digest(b"document"),
            document_revision: 1,
            target_prefix_utf8_digest: digest(b"prefix"),
            target_suffix_utf8_digest: digest(b"suffix"),
        },
        format::commit_contract::CursorAnchor {
            document_id: digest(b"document"),
            utf16_offset: 0,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"cursor"),
        },
    );
    for key in b"nihao" {
        e.handle(KeyEvent::Char(*key));
    }
    let s = e.l2_registration_stamp();
    let request = L2RequestStamp {
        schema_version: 1,
        request_id: 1,
        session_id: 2,
        activation_id: 3,
        generation: s.generation,
        config_revision: 1,
        privacy_revision: 1,
        composition_revision: s.composition_revision,
        raw_key_digest: s.raw_key_digest,
        normalized_key_digest: s.normalized_key_digest,
        remaining_key_span: s.remaining_key_span,
        selected_prefix_digest: digest(b""),
        l1_revision: 1,
        l1_candidate_digest: digest(b"L1"),
        engine_instance: s.engine_instance,
        dictionary_epoch: s.dictionary_epoch,
        scheme: s.scheme,
        association_mode: AssociationMode::DisabledWithoutContext,
        context_revision: s.context_revision,
        context_digest: context_digest(None).unwrap(),
    };
    (e, request)
}
fn word(text: &str, pinyin: &str) -> L2ProviderWord {
    L2ProviderWord {
        text: text.into(),
        pinyin: pinyin.into(),
        model_confidence_bps: 0,
        evidence: None,
    }
}
fn word_with_confidence(text: &str, pinyin: &str, confidence: u16) -> L2ProviderWord {
    let mut word = word(text, pinyin);
    word.model_confidence_bps = confidence;
    word
}
fn response(words: Vec<L2ProviderWord>) -> L2ProviderResponse {
    L2ProviderResponse {
        words,
        sentence_candidate: None,
        decision: None,
        associations: vec![L2ProviderAssociation {
            text: "继续".into(),
            kind: AssociationKind::Association,
        }],
    }
}

fn request_for_stamp(
    s: &format::L2RegistrationStamp,
    association_mode: AssociationMode,
    context_digest: [u8; 32],
) -> L2RequestStamp {
    L2RequestStamp {
        schema_version: 1,
        request_id: 1,
        session_id: 2,
        activation_id: 3,
        generation: s.generation,
        config_revision: 1,
        privacy_revision: 1,
        composition_revision: s.composition_revision,
        raw_key_digest: s.raw_key_digest,
        normalized_key_digest: s.normalized_key_digest,
        remaining_key_span: s.remaining_key_span,
        selected_prefix_digest: digest(b""),
        l1_revision: 1,
        l1_candidate_digest: digest(b"L1"),
        engine_instance: s.engine_instance,
        dictionary_epoch: s.dictionary_epoch,
        scheme: s.scheme.clone(),
        association_mode,
        context_revision: s.context_revision,
        context_digest,
    }
}

fn example_engine(entries: &[(&str, &str)], keys: &[u8]) -> (Engine, format::L2RegistrationStamp) {
    let mut e = Engine::new(
        Base::from_dictionary(engine::testkit::user_dictionary(entries)),
        EngineConfig::new(InputScheme::QuanPin),
    );
    e.set_commit_target(
        format::commit_contract::DocumentAnchor {
            document_id: digest(b"document"),
            document_revision: 1,
            target_prefix_utf8_digest: digest(b"prefix"),
            target_suffix_utf8_digest: digest(b"suffix"),
        },
        format::commit_contract::CursorAnchor {
            document_id: digest(b"document"),
            utf16_offset: 0,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"cursor"),
        },
    );
    for key in keys {
        e.handle(KeyEvent::Char(*key));
    }
    let stamp = e.l2_registration_stamp();
    (e, stamp)
}

#[test]
fn tishici_accepts_multiple_oov_candidates_with_exact_coverage() {
    let (e, engine_stamp) =
        example_engine(&[("提", "ti"), ("示", "shi"), ("词", "ci")], b"tishici");
    let request = request_for_stamp(
        &engine_stamp,
        AssociationMode::DisabledWithoutContext,
        context_digest(None).unwrap(),
    );
    let response = L2ProviderResponse {
        words: vec![word("提示此", "ti shi ci"), word("提示词", "ti shi ci")],
        sentence_candidate: None,
        decision: None,
        associations: Vec::new(),
    };
    let validated = response
        .validate_locally(&request, &request, None, &[], |claim, stamp| {
            e.prove_l2_candidate(claim, stamp).ok()
        })
        .unwrap();
    assert_eq!(
        validated
            .registration_input()
            .0
            .iter()
            .map(|candidate| candidate.text.as_str())
            .collect::<Vec<_>>(),
        vec!["提示此", "提示词"]
    );
}

#[test]
fn bird_context_reaches_feixiang_request_and_keeps_candidates_proven() {
    let (e, engine_stamp) = example_engine(
        &[("飞", "fei"), ("向", "xiang"), ("翔", "xiang")],
        b"feixiang",
    );
    let context = ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 7,
            text: "鸟儿".into(),
        }],
    };
    let context_digest = context_digest(Some(&context)).unwrap();
    let request = request_for_stamp(&engine_stamp, AssociationMode::Enabled, context_digest);
    let provider = L2ProviderRequest {
        schema_version: 1,
        scheme: request.scheme.clone(),
        normalized_pinyin: "fei xiang".into(),
        selected_prefix: String::new(),
        remaining_key_digest: request.normalized_key_digest,
        association_mode: AssociationMode::Enabled,
        context: Some(context.clone()),
        l1_preview: Vec::new(),
        timing_eligible: false,
    };
    assert_eq!(context_digest, request.context_digest);
    let response = L2ProviderResponse {
        words: vec![word("飞向", "fei xiang"), word("飞翔", "fei xiang")],
        sentence_candidate: None,
        decision: None,
        associations: Vec::new(),
    };
    let validated = response
        .validate_locally(&request, &request, Some(&context), &[], |claim, stamp| {
            e.prove_l2_candidate(claim, stamp).ok()
        })
        .unwrap();
    assert_eq!(provider.context, Some(context));
    assert_eq!(validated.registration_input().0.len(), 2);
    assert_eq!(validated.registration_input().0[0].text, "飞向");
    assert_eq!(validated.registration_input().0[1].text, "飞翔");
}

#[test]
fn validates_later_valid_candidates_after_an_early_invalid_candidate() {
    let (e, stamp) = example_engine(
        &[
            ("你", "ni"),
            ("好", "hao"),
            ("拟", "ni"),
            ("号", "hao"),
            ("妮", "ni"),
        ],
        b"nihao",
    );
    let request = request_for_stamp(
        &stamp,
        AssociationMode::DisabledWithoutContext,
        context_digest(None).unwrap(),
    );
    let response = L2ProviderResponse {
        words: vec![
            word("坏坏", "ni hao"),
            word("你好", "ni hao"),
            word("拟好", "ni hao"),
            word("妮好", "ni hao"),
            word("你号", "ni hao"),
        ],
        sentence_candidate: None,
        decision: None,
        associations: Vec::new(),
    };

    let validated = response
        .validate_locally(&request, &request, None, &[], |claim, stamp| {
            if claim.text == "坏坏" {
                None
            } else {
                e.prove_l2_candidate(claim, stamp).ok()
            }
        })
        .unwrap();

    assert_eq!(validated.registration_input().0.len(), 4);
}

#[test]
fn ranks_valid_candidates_by_model_confidence() {
    let (e, stamp) = example_engine(&[("你", "ni"), ("好", "hao"), ("拟", "ni")], b"nihao");
    let request = request_for_stamp(
        &stamp,
        AssociationMode::DisabledWithoutContext,
        context_digest(None).unwrap(),
    );
    let response = L2ProviderResponse {
        words: vec![
            word_with_confidence("拟好", "ni hao", 1_000),
            word_with_confidence("你好", "ni hao", 9_000),
        ],
        sentence_candidate: None,
        decision: None,
        associations: Vec::new(),
    };

    let validated = response
        .validate_locally(&request, &request, None, &[], |claim, stamp| {
            e.prove_l2_candidate(claim, stamp).ok()
        })
        .unwrap();

    assert_eq!(validated.registration_input().0[0].text, "你好");
}

fn validate(
    r: &L2ProviderResponse,
    e: &Engine,
    stamp: &L2RequestStamp,
) -> LocallyValidatedL2Result {
    let context = local_context();
    r.validate_locally(
        stamp,
        stamp,
        (stamp.association_mode == AssociationMode::Enabled).then_some(&context),
        &[],
        |c, s| e.prove_l2_candidate(c, s).ok(),
    )
    .unwrap()
}
#[test]
fn exact_coverage_accepts_oov_text_without_making_registration_selectable() {
    let (mut e, s) = setup();
    // Both Han candidates cover the complete current pinyin. The local lexicon
    // must not decide which one exists: L2 fills that gap.
    let out = validate(
        &response(vec![word("你号", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &s,
    );
    let (candidates, registration) = out.registration_input();
    assert_eq!(candidates.len(), 2);
    assert_eq!(candidates[0].text, "你号");
    assert_eq!(candidates[1].text, "拟好");
    let ids = e.register_l2_candidates(candidates, &registration).unwrap();
    assert!(
        e.preview_l2_candidate(ids[0]).is_err(),
        "registration is not publication"
    );
    assert!(
        out.associations().is_empty(),
        "disabled mode drops unsolicited associations"
    );
}
#[test]
fn cleanup_precedes_provider_limit_and_invalid_item_does_not_poison_sibling() {
    let (e, s) = setup();
    let out = validate(
        &response(vec![
            word("bad!", "ni hao"),
            word(" \n你好\r ", "ni hao"),
            word("拟好", "ni hao"),
        ]),
        &e,
        &s,
    );
    assert_eq!(
        out.as_result()
            .replacement_candidates
            .iter()
            .map(|c| c.text.as_str())
            .collect::<Vec<_>>(),
        vec!["你好", "拟好"]
    );
    let out = validate(
        &response(vec![
            word("bad!", "ni hao"),
            word("", ""),
            word("拟好", "ni hao"),
        ]),
        &e,
        &s,
    );
    assert_eq!(
        out.as_result()
            .replacement_candidates
            .iter()
            .map(|c| c.text.as_str())
            .collect::<Vec<_>>(),
        vec!["拟好"]
    );
}
#[test]
fn dedupe_local_page_filter_and_missing_or_noncanonical_pinyin() {
    let (e, s) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word(" 你好 ", "ni hao")]),
        &e,
        &s,
    );
    assert_eq!(out.as_result().replacement_candidates.len(), 1);
    let r = response(vec![word("你好", "ni hao"), word("拟好", "NI HAO")]);
    let out = r
        .validate_locally(&s, &s, None, &["你好".into()], |c, s| {
            e.prove_l2_candidate(c, s).ok()
        })
        .unwrap();
    assert!(out.as_result().replacement_candidates.is_empty());
    assert!(
        validate(&response(vec![word("你好", "")]), &e, &s)
            .as_result()
            .replacement_candidates
            .is_empty()
    );
}
#[test]
fn enabled_association_only_requires_bounded_context_and_keeps_distinct_identity() {
    let (e, mut s) = setup();
    enable_associations(&mut s);
    let r = response(vec![]);
    assert!(r.validate_locally(&s, &s, None, &[], |_, _| None).is_err());
    let out = validate(&r, &e, &s);
    assert!(out.registration_input().0.is_empty());
    let a = &out.associations()[0];
    assert_eq!(a.kind.wire_value(), "association");
    assert_eq!(a.identity.source, CommitSource::Association);
    a.identity.validate().unwrap();
    assert_eq!(a.anchor.remaining_key_digest, s.normalized_key_digest);
    assert_ne!(a.anchor.remaining_key_digest, s.raw_key_digest);
    assert_eq!(a.accept_token.request_id, s.request_id);
    let mut next = s.clone();
    next.request_id += 1;
    assert_ne!(
        a.accept_token,
        validate(&r, &e, &next).associations()[0].accept_token
    );
    let context = ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 1,
            text: "a".repeat(4097),
        }],
    };
    assert!(
        r.validate_locally(&s, &s, Some(&context), &[], |_, _| None)
            .is_err()
    );
}
#[test]
fn stale_or_forged_evidence_and_locally_mismatched_proofs_are_not_trusted() {
    let (e, s) = setup();
    let mut r = response(vec![word("你好", "ni hao")]);
    r.words[0].evidence = Some(ProviderL2Evidence {
        raw_key_digest: s.normalized_key_digest,
        normalized_key_digest: s.raw_key_digest,
    });
    assert!(validate(&r, &e, &s).registration_input().0.is_empty());
    r.words[0].evidence = None;
    let out = r
        .validate_locally(&s, &s, None, &[], |c, stamp| {
            let mut proof = e.prove_l2_candidate(c, stamp).ok()?;
            proof.dictionary_epoch += 1;
            Some(proof)
        })
        .unwrap();
    assert!(out.registration_input().0.is_empty());
    let mut current = s.clone();
    current.generation += 1;
    assert!(
        r.validate_locally(&s, &current, None, &[], |_, _| None)
            .is_err()
    );
}
#[test]
fn request_zero_fields_and_owned_budgets_fail_closed() {
    let (_, s) = setup();
    let mutations: Vec<fn(&mut L2RequestStamp)> = vec![
        |s| s.generation = 0,
        |s| s.composition_revision = 0,
        |s| s.engine_instance = 0,
        |s| s.request_id = 0,
        |s| s.session_id = 0,
        |s| s.context_digest = [0; 32],
        |s| s.selected_prefix_digest = [0; 32],
        |s| s.l1_candidate_digest = [0; 32],
        |s| s.raw_key_digest = [0; 32],
        |s| s.normalized_key_digest = [0; 32],
        |s| s.remaining_key_span.end = s.remaining_key_span.start,
        |s| s.scheme = "unknown".into(),
    ];
    for mutate in mutations {
        let mut bad = s.clone();
        mutate(&mut bad);
        assert!(bad.validate().is_err());
    }
    let huge = response(vec![word(&"你".repeat(30000), "ni")]);
    assert!(
        huge.validate_locally(&s, &s, None, &[], |_, _| None)
            .is_err()
    );
}
#[test]
fn association_dedupe_is_source_scoped_and_stops_at_three() {
    let (e, mut s) = setup();
    enable_associations(&mut s);
    let mut r = response(vec![word("你好", "ni hao")]);
    r.associations = ["你好", "继续", "继续", "再来", "前进", "最后"]
        .iter()
        .map(|t| L2ProviderAssociation {
            text: (*t).into(),
            kind: AssociationKind::Association,
        })
        .collect();
    let out = validate(&r, &e, &s);
    assert_eq!(
        out.associations()
            .iter()
            .map(|a| a.identity.text.as_str())
            .collect::<Vec<_>>(),
        vec!["你好", "继续", "再来"]
    );
}

/// `L2_MAX_CANDIDATES` bounds the *proposal* pipeline only. The published slot
/// count stays 1-2 and is decided later by the overlay, so the contract must
/// accept one full row of replacement candidates and reject one more.
fn result_with_candidates(texts: &[&str], stamp: &L2RequestStamp) -> ai::L2Result {
    let registration = stamp.registration_stamp();
    let candidates = texts
        .iter()
        .map(|text| {
            let mut claim = format::ai_contract::L2CandidateClaim {
                text: (*text).into(),
                typed_syllables: vec!["ni".into(), "hao".into()],
                normalized_syllables: vec!["ni".into(), "hao".into()],
                continuation_syllables: Vec::new(),
                key_span: stamp.remaining_key_span,
                proof_digest: [0; 32],
                proof_kind: format::ai_contract::ProofKind::Exact,
                source: format::ai_contract::CandidateSource::L2Candidate,
            };
            claim.proof_digest = claim.digest_for(&registration);
            format::ValidatedL2Candidate::from_wire(claim).unwrap()
        })
        .collect();
    ai::L2Result {
        schema_version: 1,
        request: stamp.clone(),
        replacement_candidates: candidates,
        associations: Vec::new(),
        sentence_candidate: None,
        decision: None,
    }
}

#[test]
fn l2_result_accepts_cap_replacement_candidates_and_rejects_one_more() {
    let (_e, s) = setup();
    let pool = [
        "你好", "拟好", "你号", "拟号", "泥好", "泥号", "妮好", "妮号", "倪好",
    ];
    let cap = format::constants::L2_MAX_CANDIDATES;
    assert_eq!(cap, 8, "one full candidate row");
    let full = result_with_candidates(&pool[..cap], &s);
    assert_eq!(full.validate_against(&s), Ok(()));
    let over = result_with_candidates(&pool[..cap + 1], &s);
    assert_eq!(over.validate_against(&s), Err(ai::TrackBCError::Budget));
}

fn ranking_claim(
    stamp: &format::L2RegistrationStamp,
    text: &str,
    typed: &[&str],
    continuation: &[&str],
    proof_kind: ProofKind,
) -> L2CandidateClaim {
    let typed_syllables: Vec<String> = typed.iter().map(|s| (*s).into()).collect();
    let normalized_syllables = typed_syllables
        .iter()
        .cloned()
        .chain(continuation.iter().map(|s| (*s).into()))
        .collect();
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables,
        normalized_syllables,
        continuation_syllables: continuation.iter().map(|s| (*s).into()).collect(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(stamp);
    claim
}

fn ranking_proof(claim: &L2CandidateClaim, stamp: &format::L2RegistrationStamp) -> ParseProof {
    let mut position = stamp.remaining_key_span.start;
    let syllable_path = claim
        .typed_syllables
        .iter()
        .map(|syllable| {
            let end = position + syllable.len() as u64;
            let key_span = ByteSpan {
                start: position,
                end,
            };
            position = end;
            SyllableSpan {
                syllable: syllable.clone(),
                key_span,
            }
        })
        .collect();
    assert_eq!(position, stamp.remaining_key_span.end);
    ParseProof {
        scheme: stamp.scheme.clone(),
        raw_digest: stamp.raw_key_digest,
        normalized_digest: stamp.normalized_key_digest,
        syllable_path,
        candidate_readings: vec![ReadingSpan {
            text: claim.text.clone(),
            typed_syllables: claim.typed_syllables.clone(),
            normalized_syllables: claim.normalized_syllables.clone(),
            continuation_syllables: claim.continuation_syllables.clone(),
            key_span: claim.key_span,
            proof_kind: claim.proof_kind,
        }],
        remaining_key_span: stamp.remaining_key_span,
        engine_instance: stamp.engine_instance,
        dictionary_epoch: stamp.dictionary_epoch,
    }
}

#[test]
fn ranks_expression_completion_last_despite_high_confidence() {
    let (_engine, engine_stamp) = example_engine(&[("床", "chuang")], b"chuangqianmingyue");
    let request = request_for_stamp(
        &engine_stamp,
        AssociationMode::DisabledWithoutContext,
        context_digest(None).unwrap(),
    );
    let stamp = request.registration_stamp();
    let exact_claim = ranking_claim(
        &stamp,
        "床前明月",
        &["chuang", "qian", "ming", "yue"],
        &[],
        ProofKind::Exact,
    );
    let completion_claim = ranking_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guang"],
        ProofKind::ExpressionCompletion,
    );
    let exact = ValidatedL2Candidate::from_local_proof_with_confidence(
        exact_claim.clone(),
        &stamp,
        &ranking_proof(&exact_claim, &stamp),
        5000,
    )
    .unwrap();
    let completion = ValidatedL2Candidate::from_local_proof_with_confidence(
        completion_claim.clone(),
        &stamp,
        &ranking_proof(&completion_claim, &stamp),
        9500,
    )
    .unwrap();
    let result = L2Result {
        schema_version: AI_CONTRACT_SCHEMA,
        request: request.clone(),
        replacement_candidates: vec![completion, exact],
        associations: Vec::new(),
        sentence_candidate: None,
        decision: None,
    };

    let revalidated = result
        .revalidate_locally(&request, None, None, |claim, stamp| {
            Some(ranking_proof(claim, stamp))
        })
        .unwrap();

    assert_eq!(
        revalidated
            .as_result()
            .replacement_candidates
            .iter()
            .map(|candidate| (candidate.proof_kind, candidate.text.as_str()))
            .collect::<Vec<_>>(),
        vec![
            (ProofKind::Exact, "床前明月"),
            (ProofKind::ExpressionCompletion, "床前明月光"),
        ],
        "a 95% completion must still rank after a 50% existing kind"
    );
}

#[test]
fn candidate_cap_keeps_best_exacts_and_unique_completion() {
    let (_engine, engine_stamp) = example_engine(&[("床", "chuang")], b"chuangqianmingyue");
    let request = request_for_stamp(
        &engine_stamp,
        AssociationMode::DisabledWithoutContext,
        context_digest(None).unwrap(),
    );
    let stamp = request.registration_stamp();
    // One more exact than the cap: the lowest-confidence exact must yield its slot.
    let texts = [
        "床前明月",
        "床前名月",
        "窗前明月",
        "窗前名月",
        "床钱明月",
        "床钱名月",
        "窗钱明月",
        "窗钱名月",
        "床浅明月",
    ];
    assert!(texts.len() > format::constants::L2_MAX_CANDIDATES);
    let exacts: Vec<_> = texts[..format::constants::L2_MAX_CANDIDATES]
        .iter()
        .map(|text| {
            ranking_claim(
                &stamp,
                text,
                &["chuang", "qian", "ming", "yue"],
                &[],
                ProofKind::Exact,
            )
        })
        .collect();
    let completion = ranking_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guang"],
        ProofKind::ExpressionCompletion,
    );
    let result = L2Result {
        schema_version: AI_CONTRACT_SCHEMA,
        request: request.clone(),
        replacement_candidates: exacts
            .iter()
            .enumerate()
            .map(|(index, claim)| {
                ValidatedL2Candidate::from_wire_with_confidence(claim.clone(), 9000 - index as u16)
                    .unwrap()
            })
            .collect(),
        associations: Vec::new(),
        sentence_candidate: None,
        decision: None,
    };
    let revalidated = result
        .revalidate_locally(&request, None, Some(completion), |claim, stamp| {
            Some(ranking_proof(claim, stamp))
        })
        .unwrap();

    assert_eq!(
        revalidated
            .as_result()
            .replacement_candidates
            .iter()
            .map(|candidate| (candidate.proof_kind, candidate.text.as_str()))
            .collect::<Vec<_>>(),
        texts[..format::constants::L2_MAX_CANDIDATES - 1]
            .iter()
            .map(|text| (ProofKind::Exact, *text))
            .chain([(ProofKind::ExpressionCompletion, "床前明月光")])
            .collect::<Vec<_>>()
    );
}

fn ranking_sentence(
    request: &L2RequestStamp,
    text: &str,
    typed: &[&str],
    continuation: &[&str],
) -> L2SentenceCandidateClaim {
    let typed_syllables: Vec<String> = typed.iter().map(|s| (*s).into()).collect();
    let normalized_syllables = typed_syllables
        .iter()
        .cloned()
        .chain(continuation.iter().map(|s| (*s).into()))
        .collect();
    let source_end = text
        .char_indices()
        .nth(typed.len())
        .map_or(text.len() as u64, |(index, _)| index as u64);
    L2SentenceCandidateClaim {
        text: text.into(),
        typed_syllables,
        normalized_syllables,
        source_span: ByteSpan {
            start: 0,
            end: source_end,
        },
        completion_span: ByteSpan {
            start: source_end,
            end: text.len() as u64,
        },
        context_anchor: SentenceContextAnchor {
            revision: request.context_revision,
            digest: request.context_digest,
        },
        terminal: true,
    }
}

#[test]
fn context_sentence_stays_ahead_of_expression_completions() {
    let (_engine, engine_stamp) = example_engine(&[("床", "chuang")], b"chuangqianmingyue");
    let context = local_context();
    let mut request = request_for_stamp(
        &engine_stamp,
        AssociationMode::Enabled,
        context_digest(Some(&context)).unwrap(),
    );
    request.context_revision = 1;
    let stamp = request.registration_stamp();
    let exact_claim = ranking_claim(
        &stamp,
        "床前明月",
        &["chuang", "qian", "ming", "yue"],
        &[],
        ProofKind::Exact,
    );
    let completion_claim = ranking_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guang"],
        ProofKind::ExpressionCompletion,
    );
    let exact = ValidatedL2Candidate::from_local_proof_with_confidence(
        exact_claim.clone(),
        &stamp,
        &ranking_proof(&exact_claim, &stamp),
        5000,
    )
    .unwrap();
    let completion = ValidatedL2Candidate::from_local_proof_with_confidence(
        completion_claim.clone(),
        &stamp,
        &ranking_proof(&completion_claim, &stamp),
        9500,
    )
    .unwrap();
    let result = L2Result {
        schema_version: AI_CONTRACT_SCHEMA,
        request: request.clone(),
        // The completion arrives first: only the hard last tier can move it.
        replacement_candidates: vec![completion, exact],
        associations: Vec::new(),
        sentence_candidate: Some(ranking_sentence(
            &request,
            "窗前明月光",
            &["chuang", "qian", "ming", "yue"],
            &["guang"],
        )),
        decision: None,
    };

    let revalidated = result
        .revalidate_locally(&request, Some(&context), None, |claim, stamp| {
            Some(ranking_proof(claim, stamp))
        })
        .unwrap();

    assert_eq!(
        revalidated
            .as_result()
            .replacement_candidates
            .iter()
            .map(|candidate| (candidate.proof_kind, candidate.text.as_str()))
            .collect::<Vec<_>>(),
        vec![
            (ProofKind::Exact, "床前明月"),
            (ProofKind::ContextSentence, "窗前明月光"),
            (ProofKind::ExpressionCompletion, "床前明月光"),
        ],
        "the appended context sentence must stay ahead of the completion tier"
    );
}

#[test]
fn a_same_text_non_completion_keeps_the_slot_from_a_completion() {
    let (_engine, engine_stamp) = example_engine(&[("床", "chuang")], b"chuangqianmingyue");
    let request = request_for_stamp(
        &engine_stamp,
        AssociationMode::DisabledWithoutContext,
        context_digest(None).unwrap(),
    );
    let stamp = request.registration_stamp();
    let completion_claim = ranking_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guang"],
        ProofKind::ExpressionCompletion,
    );
    let completion = ValidatedL2Candidate::from_local_proof_with_confidence(
        completion_claim.clone(),
        &stamp,
        &ranking_proof(&completion_claim, &stamp),
        9500,
    )
    .unwrap();
    // The host-built continuation covers the same text with a stronger kind.
    let continuation_claim = ranking_claim(
        &stamp,
        "床前明月光",
        &["chuang", "qian", "ming", "yue"],
        &["guang"],
        ProofKind::BoundedContinuation,
    );
    let result = L2Result {
        schema_version: AI_CONTRACT_SCHEMA,
        request: request.clone(),
        replacement_candidates: vec![completion],
        associations: Vec::new(),
        sentence_candidate: None,
        decision: None,
    };

    let revalidated = result
        .revalidate_locally(&request, None, Some(continuation_claim), |claim, stamp| {
            Some(ranking_proof(claim, stamp))
        })
        .unwrap();

    assert_eq!(
        revalidated
            .as_result()
            .replacement_candidates
            .iter()
            .map(|candidate| (candidate.proof_kind, candidate.text.as_str()))
            .collect::<Vec<_>>(),
        vec![(ProofKind::BoundedContinuation, "床前明月光")],
        "an identical text keeps its non-completion kind"
    );
}
