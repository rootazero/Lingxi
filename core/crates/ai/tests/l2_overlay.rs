//! Pure first-page L2 overlay core: deterministic tail projection, no clock/threads.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l2_contract::*;
use ai::{
    CandidateId, CandidateItem, CandidateKind, CandidateSnapshot, CompositionRevision,
    ContextRecord, ContextRevision, Generation, L2Overlay, L2OverlayAnchor, L2OverlayConfig,
    L2OverlayError, L2OverlayHighlight, TrackBCContextSegment,
};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use format::ai_contract::{CandidateSource, CommitSource, digest};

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
        evidence: None,
    }
}

fn response(words: Vec<L2ProviderWord>) -> L2ProviderResponse {
    L2ProviderResponse {
        words,
        associations: vec![L2ProviderAssociation {
            text: "继续".into(),
            kind: AssociationKind::Association,
        }],
    }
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

/// Build a snapshot whose identity matches `stamp`, with the given L1 candidate
/// texts (CandidateId 1..=n in order).
fn snapshot_for(stamp: &L2RequestStamp, texts: &[&str]) -> CandidateSnapshot {
    let items = texts
        .iter()
        .enumerate()
        .map(|(i, t)| {
            CandidateItem::new(
                CandidateId::new((i + 1) as u64),
                (*t).to_string(),
                5,
                CandidateKind::Sentence,
                i as u16,
            )
        })
        .collect();
    CandidateSnapshot::new(
        Generation::new(stamp.generation),
        CompositionRevision::new(stamp.composition_revision),
        ContextRevision::new(stamp.context_revision),
        "nihao".into(),
        items,
    )
    .unwrap()
}

fn texts_of(items: &[CandidateItem]) -> Vec<&str> {
    items.iter().map(|c| c.text()).collect()
}

#[test]
fn config_slots_default_one_two_and_invalid() {
    assert_eq!(L2OverlayConfig::default().replacement_slots(), 2);
    assert_eq!(L2OverlayConfig::new(1).unwrap().replacement_slots(), 1);
    assert_eq!(L2OverlayConfig::new(2).unwrap().replacement_slots(), 2);
    assert_eq!(
        L2OverlayConfig::new(0).unwrap_err(),
        L2OverlayError::InvalidSlots(0)
    );
    assert_eq!(
        L2OverlayConfig::new(3).unwrap_err(),
        L2OverlayError::InvalidSlots(3)
    );
}

#[test]
fn l1_order_unchanged_and_l2_appends_at_tail() {
    let (e, stamp) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙"]);
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        5,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(texts_of(overlay.l1_prefix()), vec!["甲", "乙", "丙"]);
    assert_eq!(
        overlay
            .l2_candidates()
            .iter()
            .map(|c| c.text())
            .collect::<Vec<_>>(),
        vec!["你好", "拟好"]
    );
    assert_eq!(overlay.append_index(), 3);
    assert_eq!(overlay.first_page_len(), 5);
    assert!(overlay.displaced_l1().is_empty());
}

#[test]
fn non_first_page_fails_closed() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);
    let snapshot = snapshot_for(&stamp, &["甲"]);
    for page in [1, 2] {
        assert_eq!(
            L2Overlay::install(
                &snapshot,
                &out,
                L2OverlayAnchor::new(stamp.clone()),
                5,
                page,
                L2OverlayHighlight::None,
                L2OverlayConfig::default(),
            )
            .unwrap_err(),
            L2OverlayError::NotFirstPage
        );
    }
}

#[test]
fn first_page_same_text_is_dropped() {
    let (e, stamp) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    // "你好" already on the visible first page → dropped; "拟好" survives.
    let snapshot = snapshot_for(&stamp, &["你好", "甲", "乙"]);
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        5,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(
        overlay
            .l2_candidates()
            .iter()
            .map(|c| c.text())
            .collect::<Vec<_>>(),
        vec!["拟好"]
    );
}

#[test]
fn provider_order_preserved_and_invalid_sibling_dropped() {
    let (e, stamp) = setup();
    // Provider order is preserved for valid candidates.
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    assert_eq!(
        out.as_result()
            .replacement_candidates
            .iter()
            .map(|c| c.text.as_str())
            .collect::<Vec<_>>(),
        vec!["你好", "拟好"]
    );
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙"]);
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        5,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(
        overlay
            .l2_candidates()
            .iter()
            .map(|c| c.text())
            .collect::<Vec<_>>(),
        vec!["你好", "拟好"]
    );

    // A proof-invalid sibling ("好你" is unprovable for "ni hao") is dropped
    // without poisoning its valid sibling.
    let out = validate(
        &response(vec![word("好你", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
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
fn highlight_displaced_l1_fails_and_safe_preserves() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);
    // Regime B: 5 L1, capacity 3, slots 1 → published 1, displaced L1[2], prefix L1[0..2].
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙", "丁", "戊"]);
    let config = L2OverlayConfig::new(1).unwrap();
    let anchor = || L2OverlayAnchor::new(stamp.clone());

    // Highlight on displaced index 2 (CandidateId 3) → fail closed.
    assert_eq!(
        L2Overlay::install(
            &snapshot,
            &out,
            anchor(),
            3,
            0,
            L2OverlayHighlight::L1(CandidateId::new(3)),
            config,
        )
        .unwrap_err(),
        L2OverlayError::HighlightAffected
    );
    // Highlight on prefix index 0 (CandidateId 1) → safe.
    let ok = L2Overlay::install(
        &snapshot,
        &out,
        anchor(),
        3,
        0,
        L2OverlayHighlight::L1(CandidateId::new(1)),
        config,
    )
    .unwrap();
    assert_eq!(texts_of(ok.l1_prefix()), vec!["甲", "乙"]);
    assert_eq!(texts_of(ok.displaced_l1()), vec!["丙"]);
    // No highlight → safe too.
    assert!(
        L2Overlay::install(
            &snapshot,
            &out,
            anchor(),
            3,
            0,
            L2OverlayHighlight::None,
            config,
        )
        .is_ok()
    );
}

#[test]
fn highlight_on_appended_l2_fails_closed() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙"]);
    let l2_id = out.registration_input().0[0].clone();
    assert_eq!(
        L2Overlay::install(
            &snapshot,
            &out,
            L2OverlayAnchor::new(stamp.clone()),
            5,
            0,
            L2OverlayHighlight::L2(l2_id),
            L2OverlayConfig::default(),
        )
        .unwrap_err(),
        L2OverlayError::HighlightAffected
    );
}

#[test]
fn association_only_result_is_valid_and_separate() {
    let (e, mut stamp) = setup();
    enable_associations(&mut stamp);
    let out = validate(&response(vec![]), &e, &stamp);
    assert!(out.registration_input().0.is_empty());
    let snapshot = snapshot_for(&stamp, &["甲", "乙"]);
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        5,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert!(!overlay.has_l2());
    assert!(overlay.has_associations());
    assert_eq!(overlay.associations().len(), 1);
    assert_eq!(
        overlay.associations()[0].association().identity.source,
        CommitSource::Association
    );
    assert_eq!(overlay.associations()[0].text(), "继续");
}

#[test]
fn stale_generation_context_and_l1_digest_fail_closed() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);
    let snapshot = snapshot_for(&stamp, &["甲", "乙"]);

    // Stale generation: anchor stamp bumped; snapshot still old.
    let mut anchor_stamp = stamp.clone();
    anchor_stamp.generation += 1;
    assert_eq!(
        L2Overlay::install(
            &snapshot,
            &out,
            L2OverlayAnchor::new(anchor_stamp),
            5,
            0,
            L2OverlayHighlight::None,
            L2OverlayConfig::default(),
        )
        .unwrap_err(),
        L2OverlayError::SnapshotMismatch
    );

    // Stale context revision: anchor stamp bumped; snapshot still old.
    let mut anchor_stamp = stamp.clone();
    anchor_stamp.context_revision += 1;
    assert_eq!(
        L2Overlay::install(
            &snapshot,
            &out,
            L2OverlayAnchor::new(anchor_stamp),
            5,
            0,
            L2OverlayHighlight::None,
            L2OverlayConfig::default(),
        )
        .unwrap_err(),
        L2OverlayError::SnapshotMismatch
    );

    // Stale l1_candidate_digest: snapshot identity still matches the anchor, but
    // the validated result was produced against the original stamp.
    let mut anchor_stamp = stamp.clone();
    anchor_stamp.l1_candidate_digest = digest(b"other-L1");
    assert_eq!(
        L2Overlay::install(
            &snapshot,
            &out,
            L2OverlayAnchor::new(anchor_stamp),
            5,
            0,
            L2OverlayHighlight::None,
            L2OverlayConfig::default(),
        )
        .unwrap_err(),
        L2OverlayError::AnchorMismatch
    );
}

#[test]
fn no_empty_placeholders_and_available_tail_bound() {
    let (e, stamp) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    // Regime A with one empty slot: 4 L1, capacity 5, slots 2 → available 1 → published 1.
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙", "丁"]);
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        5,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(overlay.l2_candidates().len(), 1);
    assert_eq!(overlay.append_index(), 4);
    assert_eq!(overlay.first_page_len(), 5); // 4 L1 + 1 L2, no placeholder gap
    assert!(overlay.displaced_l1().is_empty());
    assert_eq!(texts_of(overlay.l1_prefix()), vec!["甲", "乙", "丙", "丁"]);
}

#[test]
fn source_identity_preserved_for_l2_and_registration_input() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);
    let snapshot = snapshot_for(&stamp, &["甲"]);
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        5,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(
        overlay.l2_candidates()[0].source(),
        CandidateSource::L2Candidate
    );
    let (cands, reg) = overlay.registration_input();
    assert_eq!(cands.len(), 1);
    assert_eq!(cands[0].source, CandidateSource::L2Candidate);
    assert_eq!(reg.composition_revision, stamp.composition_revision);
    assert_eq!(reg.generation, stamp.generation);
    assert_eq!(reg.engine_instance, stamp.engine_instance);
    assert_eq!(reg.dictionary_epoch, stamp.dictionary_epoch);
    assert_eq!(reg.scheme, stamp.scheme);
    assert_eq!(reg.raw_key_digest, stamp.raw_key_digest);
    assert_eq!(reg.normalized_key_digest, stamp.normalized_key_digest);
    assert_eq!(reg.remaining_key_span, stamp.remaining_key_span);
    assert_eq!(reg.context_revision, stamp.context_revision);
}
