//! Task 1 ownership regressions: real reading proof, publication and receipt effects.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::testkit::{FakeLearner, LearnLog, user_dictionary};
use engine::{
    Base, CommitError, Engine, EngineConfig, InputScheme, KeyEvent, L2TokenError, PreparedCommit,
    SegmentSource,
};
use format::ai_contract::{
    AssociationIdentity, CandidateSource, CommitSource, L2CandidateClaim, ProofKind, digest,
};
use format::commit_contract::{AtomicCommitReceipt, CursorAnchor, DocumentAnchor, Utf16Range};
use format::{L2RegistrationStamp, ValidatedL2Candidate};

fn setup(keys: &[u8]) -> (Engine, LearnLog) {
    // Original, deliberately homophonic fixture; 你好 also has a per-character proof.
    setup_with(
        keys,
        &[
            ("你", "ni"),
            ("好", "hao"),
            ("你好", "ni hao"),
            ("拟好", "ni hao"),
            ("号", "hao"),
        ],
    )
}
fn setup_with(keys: &[u8], rows: &[(&str, &str)]) -> (Engine, LearnLog) {
    let dict = user_dictionary(rows);
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = Engine::new(
        Base::from_dictionary(dict),
        EngineConfig::new(InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner));
    target(&mut engine);
    type_keys(&mut engine, keys);
    (engine, log)
}
fn target(engine: &mut Engine) {
    engine.set_commit_target(
        DocumentAnchor {
            document_id: digest(b"document"),
            document_revision: 1,
            target_prefix_utf8_digest: digest(b"prefix"),
            target_suffix_utf8_digest: digest(b"suffix"),
        },
        CursorAnchor {
            document_id: digest(b"document"),
            utf16_offset: 7,
            selection_empty: true,
            surrounding_utf8_digest: digest(b"surrounding"),
        },
    );
}
fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}
fn candidate(text: &str, stamp: &L2RegistrationStamp) -> L2CandidateClaim {
    claim(
        text,
        &["ni", "hao"],
        &["ni", "hao"],
        ProofKind::Exact,
        stamp,
    )
}
fn claim(
    text: &str,
    typed: &[&str],
    normalized: &[&str],
    proof_kind: ProofKind,
    stamp: &L2RegistrationStamp,
) -> L2CandidateClaim {
    let mut claim = L2CandidateClaim {
        text: text.into(),
        typed_syllables: typed.iter().map(|s| (*s).into()).collect(),
        normalized_syllables: normalized.iter().map(|s| (*s).into()).collect(),
        continuation_syllables: Vec::new(),
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(stamp);
    claim
}
fn validated(engine: &Engine, text: &str, stamp: &L2RegistrationStamp) -> ValidatedL2Candidate {
    let claim = candidate(text, stamp);
    let proof = engine.prove_l2_candidate(&claim, stamp).unwrap();
    ValidatedL2Candidate::from_local_proof(claim, stamp, &proof).unwrap()
}
fn register(engine: &mut Engine, texts: &[&str]) -> (L2RegistrationStamp, Vec<u64>) {
    let stamp = engine.l2_registration_stamp();
    let candidates: Vec<_> = texts.iter().map(|t| validated(engine, t, &stamp)).collect();
    let ids = engine.register_l2_candidates(&candidates, &stamp).unwrap();
    (stamp, ids)
}
fn receipt(p: &PreparedCommit, sequence: u64) -> AtomicCommitReceipt {
    let start = p.cursor_anchor().utf16_offset;
    let end = start + p.selected_text().encode_utf16().count() as u64;
    let split = start + p.l1_utf16_length();
    AtomicCommitReceipt {
        prepared_id: p.id(),
        source: p.source(),
        preflight_digest: p.preflight_digest(),
        committed_text_digest: digest(p.selected_text().as_bytes()),
        committed_utf16_range: Utf16Range { start, end },
        l1_segment_range: Utf16Range { start, end: split },
        association_segment_range: (p.source() == CommitSource::Association)
            .then_some(Utf16Range { start: split, end }),
        document_anchor: p.document_anchor().clone(),
        cursor_anchor: p.cursor_anchor().clone(),
        commit_sequence: sequence,
        host_succeeded: true,
    }
}
fn default(engine: &Engine) -> PreparedCommit {
    engine
        .preview_default_commit(engine.composition_snapshot().unwrap())
        .unwrap()
}
fn association(engine: &Engine) -> AssociationIdentity {
    AssociationIdentity {
        frame_id: engine.l2_registration_stamp().composition_revision + 1,
        id: 91,
        source: CommitSource::Association,
        text: "继续".into(),
        anchor_digest: engine.association_anchor_digest(),
    }
}

#[test]
fn registration_replaces_subset_atomically_and_never_selects_removed_token() {
    let (mut e, log) = setup(b"nihao");
    let (stamp, ids) = register(&mut e, &["你好", "拟好"]);
    assert!(
        e.preview_l2_candidate(ids[0]).is_err(),
        "registration alone is not publication"
    );
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let removed_prepared = e.preview_l2_candidate(ids[1]).unwrap();
    let again = e
        .register_l2_candidates(&[validated(&e, "你好", &stamp)], &stamp)
        .unwrap();
    assert_eq!(again, vec![ids[0]], "retained identity is idempotent");
    assert!(e.preview_l2_candidate(ids[1]).is_err());
    assert!(
        e.confirm_commit(removed_prepared.clone(), receipt(&removed_prepared, 1))
            .is_err()
    );
    assert!(log.commits().is_empty());
    e.publish_l2_candidates(&stamp, &again).unwrap();
    assert!(e.preview_l2_candidate(ids[0]).is_ok());
    let mut invalid = candidate("你好", &stamp);
    invalid.source = CandidateSource::L1;
    invalid.proof_digest = invalid.digest_for(&stamp);
    assert!(invalid.validate().is_err());
    assert!(
        e.preview_l2_candidate(ids[0]).is_ok(),
        "failed validation leaves current batch intact"
    );
    e.discard_l2_candidates(&stamp).unwrap();
    assert!(e.preview_l2_candidate(ids[0]).is_err());
    let (_, fresh) = register(&mut e, &["你好"]);
    assert_ne!(fresh[0], ids[0], "discarded ids are never resurrected");
    e.publish_l2_candidates(&stamp, &fresh).unwrap();
    assert!(e.register_l2_candidates(&[], &stamp).unwrap().is_empty());
    assert!(
        e.preview_l2_candidate(fresh[0]).is_err(),
        "empty subset replaces the whole old batch too"
    );
}

#[test]
fn stale_discard_is_idempotent_and_cannot_erase_the_new_registration() {
    let (mut e, log) = setup(b"nihao");
    let (old, old_ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&old, &old_ids).unwrap();
    e.set_l2_context_revision(2);
    assert!(e.preview_l2_candidate(old_ids[0]).is_err());
    assert!(
        e.discard_l2_candidates(&old).is_ok(),
        "rollback must not mask the publication error"
    );
    let (current, ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&current, &ids).unwrap();
    e.discard_l2_candidates(&old).unwrap();
    assert!(e.preview_l2_candidate(ids[0]).is_ok());
    assert!(log.commits().is_empty());
}

#[test]
fn edits_and_scheme_change_reject_even_a_numerically_similar_registration() {
    let (mut e, _) = setup(b"nihao");
    let (stamp, ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    e.handle(KeyEvent::Backspace);
    e.handle(KeyEvent::Char(b'o'));
    assert_eq!(e.keys(), b"nihao");
    assert!(e.preview_l2_candidate(ids[0]).is_err());
    let stale_claim = candidate("你好", &stamp);
    assert!(e.prove_l2_candidate(&stale_claim, &stamp).is_err());
    let (stamp, ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    e.set_scheme(InputScheme::by_name("xiaohe").unwrap());
    assert!(e.preview_l2_candidate(ids[0]).is_err());
    let mut current = e.l2_registration_stamp();
    current.dictionary_epoch += 1;
    let stale_claim = candidate("你好", &current);
    assert!(e.prove_l2_candidate(&stale_claim, &current).is_err());
}

#[test]
fn reset_removes_target_and_association_as_well_as_tokens() {
    let (mut e, log) = setup(b"nihao");
    let (stamp, ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let a = association(&e);
    e.install_associations(std::slice::from_ref(&a)).unwrap();
    let p = default(&e);
    e.reset();
    type_keys(&mut e, b"nihao");
    assert!(
        e.composition_snapshot().is_err(),
        "reset must require a fresh host target"
    );
    assert!(e.preview_l2_candidate(ids[0]).is_err());
    assert!(e.confirm_commit(p.clone(), receipt(&p, 1)).is_err());
    target(&mut e);
    assert!(e.preview_association_commit(default(&e), a).is_err());
    assert!(log.commits().is_empty());
}

#[test]
fn key_fingerprints_distinguish_raw_audit_from_canonical_key_binding() {
    let (e, _) = setup(b"ni'hao");
    let s = e.l2_registration_stamp();
    assert_eq!(s.raw_key_digest, digest(b"ni'hao"));
    assert_ne!(s.raw_key_digest, s.normalized_key_digest);
    let canonical = format::ai_contract::canonical_key_digest;
    assert_eq!(canonical("quanpin", b"NI'HAO"), s.normalized_key_digest);
    assert_ne!(
        canonical("quanpin", b"nihao"),
        s.normalized_key_digest,
        "forced boundaries survive canonicalization"
    );
    assert_ne!(
        canonical("xiaohe", b"ni'hao"),
        s.normalized_key_digest,
        "schemes cannot share normalized proof"
    );
    let proof = e.prove_l2_candidate(&candidate("你好", &s), &s).unwrap();
    assert_eq!(proof.raw_digest, s.raw_key_digest);
    assert_eq!(proof.normalized_digest, s.normalized_key_digest);
    assert_eq!(
        proof.syllable_path[0].key_span.end, 3,
        "proof spans remain raw key coordinates"
    );
}

#[test]
fn exact_coverage_and_source_cannot_be_forged_by_provider_shape_validation() {
    let (e, log) = setup(b"nihao");
    let s = e.l2_registration_stamp();
    let mut oov = candidate("你号", &s);
    oov.proof_digest = oov.digest_for(&s);
    assert!(
        e.prove_l2_candidate(&oov, &s).is_ok(),
        "OOV text uses exact key coverage"
    );

    let mut wrong_oov = candidate("号你", &s);
    wrong_oov.proof_digest = wrong_oov.digest_for(&s);
    assert_eq!(
        e.prove_l2_candidate(&wrong_oov, &s).err(),
        Some(L2TokenError::Reading),
        "unknown whole-word text cannot override known per-character readings"
    );

    let (unknown, _) = setup_with(b"nida", &[("你", "ni"), ("大", "da")]);
    let unknown_stamp = unknown.l2_registration_stamp();
    let unknown_claim = claim(
        "你龘",
        &["ni", "da"],
        &["ni", "da"],
        ProofKind::Exact,
        &unknown_stamp,
    );
    assert!(
        unknown
            .prove_l2_candidate(&unknown_claim, &unknown_stamp)
            .is_ok(),
        "unknown Han characters remain admissible when the raw key path is exact"
    );

    let mut wrong_order = candidate("你好", &s);
    wrong_order.normalized_syllables = vec!["hao".into(), "ni".into()];
    wrong_order.proof_digest = wrong_order.digest_for(&s);
    assert_eq!(
        e.prove_l2_candidate(&wrong_order, &s).err(),
        Some(L2TokenError::Reading)
    );

    let mut wrong_source = candidate("你好", &s);
    wrong_source.source = CandidateSource::L1;
    wrong_source.proof_digest = wrong_source.digest_for(&s);
    assert!(wrong_source.validate().is_err());

    let mut noncanonical = candidate("你好", &s);
    noncanonical.normalized_syllables[0] = "ni1".into();
    noncanonical.proof_digest = noncanonical.digest_for(&s);
    assert!(noncanonical.validate().is_err());
    assert!(log.commits().is_empty());
}

#[test]
fn raw_l1_fallback_remains_usable_without_fabricating_pinyin() {
    let (mut e, log) = setup(b"zzz");
    let p = default(&e);
    assert_eq!(p.source(), CommitSource::L1);
    assert!(p.normalized_reading().is_empty());
    e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap();
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    assert!(
        commits[0]
            .segments
            .iter()
            .all(|s| s.source == SegmentSource::Raw && s.syllables.is_empty())
    );
}

#[test]
fn l1_preview_is_read_only_and_confirmation_learns_exactly_once() {
    let (mut e, log) = setup(b"nihao");
    let before = e.l2_registration_stamp();
    let p = default(&e);
    let p2 = default(&e);
    assert_ne!(p.id(), p2.id());
    assert_eq!(before, e.l2_registration_stamp());
    assert!(log.commits().is_empty());
    assert!(e.last_commit().is_none());
    let r = receipt(&p, 1);
    let outcome = e.confirm_commit(p.clone(), r.clone()).unwrap();
    assert_eq!(outcome.source, CommitSource::L1);
    assert!(outcome.learner_event.is_some());
    assert!(outcome.new_generation > before.generation);
    assert_eq!(log.commits().len(), 1);
    assert!(e.last_commit().is_some());
    assert!(e.confirm_commit(p, r).is_err());
    assert!(e.confirm_commit(p2.clone(), receipt(&p2, 2)).is_err());
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn atomic_sentence_receipt_returns_canonical_fact_without_selecting_internal_parts() {
    let (mut e, log) = setup_with(b"nihao", &[("你", "ni"), ("好", "hao")]);
    let p = default(&e);
    assert_eq!(p.selected_text(), "你好");
    let outcome = e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap();
    let event = outcome.learner_event.unwrap();
    assert_eq!(event, log.commits()[0]);
    let fact = event.confirmed.as_ref().unwrap();
    assert_eq!(fact.text, "你好");
    assert_eq!(
        fact.syllables,
        vec![
            engine::syllable_id("ni").unwrap(),
            engine::syllable_id("hao").unwrap()
        ]
    );
    assert!(
        event
            .segments
            .iter()
            .all(|s| s.source == SegmentSource::Sentence && !s.selected)
    );
    assert!(e.confirm_commit(p.clone(), receipt(&p, 2)).is_err());
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn usage_select_l2_candidate_is_same_event_and_no_leak() {
    let (mut engine, _) = setup(b"nihao");
    let (stamp, ids) = register(&mut engine, &["你好"]);
    engine.publish_l2_candidates(&stamp, &ids).unwrap();
    let frame = engine.select_l2_candidate(ids[0]).unwrap();
    assert_eq!(frame.commit.as_deref(), Some("你好"));
    assert_eq!(frame.usage.as_ref().unwrap().usage.commits, 1);
    assert_eq!(engine.handle(engine::KeyEvent::Escape).usage, None);
}
#[test]
fn l2_commit_is_bound_to_token_and_retains_local_reading_and_learning_source() {
    let (mut e, log) = setup(b"nihao");
    let (s, ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&s, &ids).unwrap();
    let p = e.preview_l2_candidate(ids[0]).unwrap();
    assert_eq!(p.source(), CommitSource::L2Candidate);
    assert_eq!(p.l2_token_id(), Some(ids[0]));
    assert_eq!(
        p.normalized_reading(),
        &[
            engine::syllable_id("ni").unwrap(),
            engine::syllable_id("hao").unwrap()
        ]
    );
    let outcome = e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap();
    let event = outcome.learner_event.unwrap();
    assert_eq!(event, log.commits()[0]);
    assert_eq!(
        event.segments.last().unwrap().source,
        SegmentSource::L2Candidate
    );
    assert!(event.segments.last().unwrap().selected);
    assert!(e.preview_l2_candidate(ids[0]).is_err());
}

#[test]
fn out_of_dictionary_l2_uses_character_readings_without_forging_a_word_id() {
    let (mut e, log) = setup(b"nihao");
    let (s, ids) = register(&mut e, &["你号"]);
    e.publish_l2_candidates(&s, &ids).unwrap();
    let p = e.preview_l2_candidate(ids[0]).unwrap();
    assert_eq!(p.selected_text(), "你号");
    e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap();
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    assert_eq!(commits[0].segments[0].text, "你号");
    assert_eq!(commits[0].segments[0].source, SegmentSource::L2Candidate);
    assert_eq!(commits[0].segments[0].syllables, p.normalized_reading());
    assert!(commits[0].segments[0].selected);
    assert!(
        e.last_commit().is_none(),
        "an OOV word must not acquire a dictionary-backed LastWord/WordId"
    );
    assert!(
        e.confirm_commit(p.clone(), receipt(&p, 2)).is_err(),
        "OOV confirmations are also one-shot"
    );
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn correction_proves_only_a_real_local_reading_and_binds_the_typed_path() {
    const IDIOM: &str = "血雨腥风";
    let rows = [
        ("血", "xue"),
        ("雨", "yu"),
        ("腥", "xing"),
        ("风", "feng"),
        (IDIOM, "xue yu xing feng"),
        ("血雨腥风啊", "xue yu xing feng a"),
    ];
    let canonical = ["xue", "yu", "xing", "feng"];
    let (mut e, log) = setup_with(b"xueyuxinfeng", &rows);
    e.set_fuzzy_mask(pinyin::FuzzyMask::NONE.with(pinyin::FuzzyRule::InIng, true));
    type_keys(&mut e, b"xueyuxinfeng");
    let stamp = e.l2_registration_stamp();
    // Typed xin is one syllable away from the idiom's real xing reading.
    let typo = ["xue", "yu", "xin", "feng"];
    let fixed = claim(IDIOM, &typo, &canonical, ProofKind::Correction, &stamp);
    let proof = e.prove_l2_candidate(&fixed, &stamp).unwrap();
    let validated = ValidatedL2Candidate::from_local_proof(fixed.clone(), &stamp, &proof).unwrap();
    let ids = e.register_l2_candidates(&[validated], &stamp).unwrap();
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let prepared = e.preview_l2_candidate(ids[0]).unwrap();
    assert_eq!(prepared.selected_text(), IDIOM);
    assert_eq!(prepared.source(), CommitSource::L2Candidate);
    assert_eq!(
        prepared.normalized_reading(),
        &[
            engine::syllable_id("xue").unwrap(),
            engine::syllable_id("yu").unwrap(),
            engine::syllable_id("xing").unwrap(),
            engine::syllable_id("feng").unwrap(),
        ]
    );
    // A wrong canonical sequence is no longer accepted just because the text is locally known.
    let wrong = claim(IDIOM, &canonical, &typo, ProofKind::Correction, &stamp);
    assert_eq!(
        e.prove_l2_candidate(&wrong, &stamp).unwrap_err(),
        L2TokenError::Reading
    );
    // Tampered typed path, kind, and proof digest are all rejected.
    let tampered_typed = claim(
        IDIOM,
        &["xue", "yu"],
        &canonical,
        ProofKind::Correction,
        &stamp,
    );
    assert!(e.prove_l2_candidate(&tampered_typed, &stamp).is_err());
    let tampered_kind = claim(IDIOM, &typo, &canonical, ProofKind::Exact, &stamp);
    assert!(e.prove_l2_candidate(&tampered_kind, &stamp).is_err());
    let mut tampered_proof = fixed;
    tampered_proof.proof_digest = [7; 32];
    assert!(e.prove_l2_candidate(&tampered_proof, &stamp).is_err());
    // The same canonical claim proves exactly when the user actually typed the right keys.
    let (exact_engine, _) = setup_with(b"xueyuxingfeng", &rows);
    let exact_stamp = exact_engine.l2_registration_stamp();
    assert!(
        exact_engine
            .prove_l2_candidate(
                &claim(
                    IDIOM,
                    &canonical,
                    &canonical,
                    ProofKind::Exact,
                    &exact_stamp
                ),
                &exact_stamp
            )
            .is_ok()
    );

    let outcome = e
        .confirm_commit(prepared.clone(), receipt(&prepared, 1))
        .unwrap();
    assert_eq!(outcome.source, CommitSource::L2Candidate);
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    assert_eq!(commits[0].segments.last().unwrap().text, IDIOM);
    assert_eq!(
        commits[0].segments.last().unwrap().syllables,
        prepared.normalized_reading()
    );
    assert!(commits[0].segments.last().unwrap().selected);
    // The committed composition retires the old stamp even for a previously valid claim.
    assert_eq!(
        e.prove_l2_candidate(
            &claim(IDIOM, &typo, &canonical, ProofKind::Correction, &stamp),
            &stamp
        )
        .unwrap_err(),
        L2TokenError::Stale
    );

    // A one-syllable input cannot prove a four-syllable pronunciation correction.
    let (short, _) = setup_with(b"xue", &rows);
    let short_stamp = short.l2_registration_stamp();
    assert!(
        short
            .prove_l2_candidate(
                &claim(
                    IDIOM,
                    &["xue"],
                    &canonical,
                    ProofKind::Correction,
                    &short_stamp
                ),
                &short_stamp
            )
            .is_err()
    );
    // Longer insertions also fail, even when the text and readings are local.
    assert!(
        short
            .prove_l2_candidate(
                &claim(
                    "血雨腥风啊",
                    &["xue"],
                    &["xue", "yu", "xing", "feng", "a"],
                    ProofKind::Correction,
                    &short_stamp
                ),
                &short_stamp
            )
            .is_err()
    );
}

#[test]
fn bounded_chapter_word_from_no_history_proves_registers_and_commits_exactly() {
    let (mut e, log) = setup_with(
        b"zhanghuiti",
        &[
            ("章回体", "zhang hui ti"),
            ("小说", "xiao shuo"),
            ("章回体小说", "zhang hui ti xiao shuo"),
        ],
    );
    // No ContextChanged/history was ever delivered to this engine.
    let stamp = e.l2_registration_stamp();
    assert_eq!(stamp.context_revision, 0);
    let mut chapter = claim(
        "章回体小说",
        &["zhang", "hui", "ti"],
        &["zhang", "hui", "ti", "xiao", "shuo"],
        ProofKind::BoundedContinuation,
        &stamp,
    );
    chapter.continuation_syllables = vec!["xiao".into(), "shuo".into()];
    chapter.proof_digest = chapter.digest_for(&stamp);
    let proof = e.prove_l2_candidate(&chapter, &stamp).unwrap();
    let validated = ValidatedL2Candidate::from_local_proof(chapter, &stamp, &proof).unwrap();
    let ids = e.register_l2_candidates(&[validated], &stamp).unwrap();
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let prepared = e.preview_l2_candidate(ids[0]).unwrap();
    assert_eq!(prepared.selected_text(), "章回体小说");
    assert_eq!(prepared.l2_token_id(), Some(ids[0]));
    e.confirm_commit(prepared.clone(), receipt(&prepared, 1))
        .unwrap();
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    let segment = commits[0].segments.last().unwrap();
    assert_eq!(segment.text, "章回体小说");
    assert_eq!(segment.source, SegmentSource::L2Candidate);
    assert_eq!(segment.syllables, prepared.normalized_reading());
    assert_eq!(segment.syllables.len(), 5);
}

#[test]
fn replacing_the_learner_dictionary_invalidates_tokens_even_at_the_same_epoch() {
    let (mut e, old_log) = setup(b"nihao");
    let (s, ids) = register(&mut e, &["你好"]);
    e.publish_l2_candidates(&s, &ids).unwrap();
    let p = e.preview_l2_candidate(ids[0]).unwrap();
    let next = FakeLearner::default();
    let next_log = next.log.clone();
    e = e.with_learner(Box::new(next));
    assert_eq!(
        e.l2_registration_stamp().dictionary_epoch,
        s.dictionary_epoch
    );
    assert!(e.preview_l2_candidate(ids[0]).is_err());
    assert!(e.confirm_commit(p.clone(), receipt(&p, 1)).is_err());
    assert!(old_log.commits().is_empty());
    assert!(next_log.commits().is_empty());
}

#[test]
fn association_uses_two_ranges_but_never_calls_the_candidate_learner() {
    let (mut e, log) = setup(b"nihao");
    let a = association(&e);
    e.install_associations(std::slice::from_ref(&a)).unwrap();
    let l1 = default(&e);
    let (p, proof) = e.preview_association_commit(l1.clone(), a).unwrap();
    assert_eq!(proof.l1_prepared_digest(), l1.preflight_digest());
    assert_eq!(p.selected_text(), format!("{}继续", l1.selected_text()));
    assert!(p.l2_token_id().is_none());
    let mut bad = receipt(&p, 1);
    bad.association_segment_range = None;
    let revision = e.l2_registration_stamp();
    assert!(e.confirm_commit(p.clone(), bad).is_err());
    assert_eq!(revision, e.l2_registration_stamp());
    let outcome = e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap();
    assert_eq!(outcome.source, CommitSource::Association);
    assert!(outcome.learner_event.is_none());
    assert!(log.commits().is_empty());
    assert!(e.keys().is_empty());
    assert!(!e.persist_hint());
    assert!(e.confirm_commit(p.clone(), receipt(&p, 2)).is_err());
    assert!(log.commits().is_empty());
}

#[test]
fn l2_lifecycle_never_changes_synchronous_l1_order_or_default_identity() {
    let (mut e, log) = setup(b"nihao");
    let frame = e.frame();
    let all = e.candidates(0, usize::MAX);
    let identities: Vec<_> = (0..all.len())
        .map(|index| e.l1_candidate_identity(index as u32).unwrap())
        .collect();
    let before = default(&e);
    let (stamp, ids) = register(&mut e, &["你号", "拟好"]);
    for publish in [false, true] {
        if publish {
            e.publish_l2_candidates(&stamp, &ids).unwrap();
        }
        assert_eq!(e.frame(), frame);
        assert_eq!(e.candidates(0, usize::MAX), all);
        let paged: Vec<_> = (0..all.len())
            .flat_map(|offset| e.candidates(offset, 1))
            .collect();
        assert_eq!(paged, all, "L2 cannot enter ordinary pagination");
        for (index, identity) in identities.iter().enumerate() {
            assert_eq!(
                e.l1_candidate_identity(index as u32).as_ref(),
                Some(identity)
            );
        }
        let current = default(&e);
        assert_eq!(current.selected_text(), before.selected_text());
        assert_eq!(current.normalized_reading(), before.normalized_reading());
        assert_eq!(current.source(), CommitSource::L1);
        assert!(current.l2_token_id().is_none());
        assert!(log.commits().is_empty(), "publication is not a selection");
    }
    e.discard_l2_candidates(&stamp).unwrap();
    assert_eq!(e.frame(), frame);
    let outcome = e
        .confirm_commit(before.clone(), receipt(&before, 1))
        .unwrap();
    assert_eq!(outcome.source, CommitSource::L1);
    assert!(log.commits()[0].segments.iter().all(|s| {
        !matches!(
            s.source,
            SegmentSource::L2Candidate | SegmentSource::Association
        )
    }));
}

#[test]
fn failed_l2_host_commit_retains_l1_and_does_not_consume_the_preview() {
    let (mut e, log) = setup(b"nihao");
    let (stamp, ids) = register(&mut e, &["你号"]);
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let frame = e.frame();
    let p = e.preview_l2_candidate(ids[0]).unwrap();
    let mut failed = receipt(&p, 1);
    failed.host_succeeded = false;
    assert_eq!(
        e.confirm_commit(p.clone(), failed),
        Err(CommitError::HostFailure)
    );
    assert_eq!(e.l2_registration_stamp(), stamp);
    assert_eq!(e.frame(), frame);
    assert!(e.last_commit().is_none());
    assert!(log.commits().is_empty());
    assert!(e.preview_l2_candidate(ids[0]).is_ok());
    let l1 = default(&e);
    e.confirm_commit(l1.clone(), receipt(&l1, 1)).unwrap();
    assert!(e.confirm_commit(p.clone(), receipt(&p, 2)).is_err());
    assert_eq!(log.commits().len(), 1);
    assert!(
        log.commits()[0]
            .segments
            .iter()
            .all(|s| s.source != SegmentSource::L2Candidate)
    );
}

#[test]
fn l2_learning_preserves_selected_prefix_context_and_verified_reading() {
    let (mut e, log) = setup(b"ni");
    let previous = default(&e);
    assert_eq!(previous.selected_text(), "你");
    e.confirm_commit(previous.clone(), receipt(&previous, 1))
        .unwrap();
    type_keys(&mut e, b"ninihao");
    let prefix = e
        .candidates(0, usize::MAX)
        .iter()
        .position(|c| c.key_span == 2 && e.resolve(&c.text) == "你")
        .unwrap();
    assert!(e.handle(KeyEvent::Select(prefix as u32)).commit.is_none());
    assert_eq!(e.keys(), b"nihao");
    let (stamp, ids) = register(&mut e, &["你号"]);
    assert_eq!(stamp.remaining_key_span.start, 2);
    assert_eq!(stamp.raw_key_digest, digest(b"nihao"));
    e.publish_l2_candidates(&stamp, &ids).unwrap();
    let p = e.preview_l2_candidate(ids[0]).unwrap();
    assert_eq!(p.selected_text(), "你你号");
    let outcome = e.confirm_commit(p.clone(), receipt(&p, 2)).unwrap();
    let event = outcome.learner_event.unwrap();
    assert_eq!(event, log.commits()[1]);
    assert_eq!(event.context.as_deref(), Some("你"));
    assert_eq!(event.segments.len(), 2);
    assert!(matches!(event.segments[0].source, SegmentSource::Static(_)));
    assert_eq!(event.segments[1].source, SegmentSource::L2Candidate);
    assert_eq!(event.segments[1].text, "你号");
    assert!(event.segments.iter().all(|s| s.selected));
    let syllables = ["ni", "ni", "hao"].map(|s| engine::syllable_id(s).unwrap());
    assert_eq!(p.normalized_reading(), syllables);
    let joined = event.joined.unwrap();
    assert_eq!(joined.text, "你你号");
    assert_eq!(joined.syllables, syllables);
    assert!(!joined.exists);
    assert!(e.last_commit().is_none(), "no invented OOV WordId");
}

#[test]
fn identical_static_text_keeps_l2_source_and_learning_disabled_is_respected() {
    for enabled in [false, true] {
        let (mut e, log) = setup(b"nihao");
        e.set_learning(enabled);
        let l1 = default(&e);
        let text = l1.selected_text().to_owned();
        let (stamp, ids) = register(&mut e, &[&text]);
        e.publish_l2_candidates(&stamp, &ids).unwrap();
        let p = e.preview_l2_candidate(ids[0]).unwrap();
        assert_eq!(p.selected_text(), l1.selected_text());
        assert_eq!(p.source(), CommitSource::L2Candidate);
        let outcome = e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap();
        assert_eq!(outcome.source, CommitSource::L2Candidate);
        assert_eq!(outcome.learner_event.is_some(), enabled);
        assert_eq!(log.commits().len(), usize::from(enabled));
        if enabled {
            assert_eq!(
                log.commits()[0].segments[0].source,
                SegmentSource::L2Candidate
            );
        }
        assert_eq!(e.last_commit().unwrap().text, text);
        assert!(e.confirm_commit(l1.clone(), receipt(&l1, 2)).is_err());
    }
}

#[test]
fn every_receipt_binding_failure_has_zero_engine_or_learning_effects() {
    let (mut e, log) = setup(b"nihao");
    let p = default(&e);
    let good = receipt(&p, 1);
    let before = e.l2_registration_stamp();
    for field in 0..11 {
        let mut r = good.clone();
        match field {
            0 => r.prepared_id += 1,
            1 => r.source = CommitSource::L2Candidate,
            2 => r.preflight_digest = [0; 32],
            3 => r.committed_text_digest = [0; 32],
            4 => r.committed_utf16_range.end += 1,
            5 => r.l1_segment_range.start += 1,
            6 => r.association_segment_range = Some(r.l1_segment_range),
            7 => r.document_anchor.document_id = [0; 32],
            8 => r.cursor_anchor.utf16_offset += 1,
            9 => r.commit_sequence = 0,
            _ => r.host_succeeded = false,
        }
        assert!(e.confirm_commit(p.clone(), r).is_err(), "field {field}");
        assert_eq!(before, e.l2_registration_stamp());
        assert_eq!(e.keys(), b"nihao");
        assert!(e.last_commit().is_none());
        assert!(log.commits().is_empty());
    }
    e.confirm_commit(p, good).unwrap();
    assert_eq!(
        log.commits().len(),
        1,
        "invalid receipts do not consume a valid retry"
    );
    type_keys(&mut e, b"nihao");
    let p = default(&e);
    let before = e.l2_registration_stamp();
    assert_eq!(
        e.confirm_commit(p.clone(), receipt(&p, 1)).unwrap_err(),
        CommitError::Receipt
    );
    assert_eq!(before, e.l2_registration_stamp());
    assert_eq!(log.commits().len(), 1);
}

#[test]
fn changed_target_and_foreign_prepared_have_no_confirmation_side_effects() {
    let (mut e, log) = setup(b"nihao");
    let (other, _) = setup(b"nihao");
    let foreign = default(&other);
    assert!(
        e.confirm_commit(foreign.clone(), receipt(&foreign, 1))
            .is_err()
    );
    let p = default(&e);
    e.set_l2_context_revision(1);
    let before = e.l2_registration_stamp();
    assert!(e.confirm_commit(p.clone(), receipt(&p, 1)).is_err());
    assert_eq!(before, e.l2_registration_stamp());
    assert!(log.commits().is_empty());
}

#[test]
fn zero_anchors_are_not_a_preflight_target() {
    let (mut e, _) = setup(b"nihao");
    let p = default(&e);
    let mut doc = p.document_anchor().clone();
    let mut cursor = p.cursor_anchor().clone();
    doc.document_id = [0; 32];
    cursor.document_id = [0; 32];
    e.set_commit_target(doc, cursor);
    assert!(e.composition_snapshot().is_err());
}

#[test]
fn shared_identities_and_parse_proofs_are_bounded_and_nonzero() {
    let (e, _) = setup(b"nihao");
    let identity = e.l1_candidate_identity(0).unwrap();
    assert!(identity.validate().is_ok());
    for text in ["".into(), "坏\n文本".into(), "长".repeat(4097)] {
        let mut invalid = identity.clone();
        invalid.text = text;
        assert!(invalid.validate().is_err());
    }
    let mut invalid = identity.clone();
    invalid.proof_digest = [0; 32];
    assert!(invalid.validate().is_err());
    let mut a = association(&e);
    a.anchor_digest = [0; 32];
    assert!(a.validate().is_err());
    let s = e.l2_registration_stamp();
    let mut proof = e.prove_l2_candidate(&candidate("你好", &s), &s).unwrap();
    proof.raw_digest = [0; 32];
    assert!(proof.validate().is_err());
}
