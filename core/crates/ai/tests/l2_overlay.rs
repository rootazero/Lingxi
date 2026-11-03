//! Pure first-page L2 overlay core: deterministic tail projection, no clock/threads.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l2_contract::*;
use ai::{
    CandidateId, CandidateItem, CandidateKind, CandidateSnapshot, CompositionRevision,
    ContextRecord, ContextRevision, Generation, L2Overlay, L2OverlayAnchor, L2OverlayConfig,
    L2OverlayError, L2OverlayHighlight, TrackBCContextSegment,
};
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, digest};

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
    setup_for(b"nihao")
}

fn setup_for(keys: &[u8]) -> (Engine, L2RequestStamp) {
    let dictionary = engine::testkit::user_dictionary(&[
        ("你", "ni"),
        ("好", "hao"),
        ("拟", "ni"),
        ("啊", "a"),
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
    for key in keys {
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

fn completion_fixture() -> (Engine, L2RequestStamp, LocallyValidatedL2Result) {
    let (engine, stamp) = setup_for(b"nihaonihao");
    let mut claim = L2CandidateClaim {
        text: "你好你好啊".into(),
        typed_syllables: ["ni", "hao", "ni", "hao"].map(str::to_owned).into(),
        normalized_syllables: ["ni", "hao", "ni", "hao", "a"].map(str::to_owned).into(),
        continuation_syllables: vec!["a".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::ExpressionCompletion,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
    let out = response(vec![
        word("你好你好", "ni hao ni hao"),
        word("拟好你好", "ni hao ni hao"),
    ])
    .validate_locally_with_extra_candidate(
        &stamp,
        &stamp,
        None,
        &[],
        Some(claim),
        |candidate, registration| engine.prove_l2_candidate(candidate, registration).ok(),
    )
    .unwrap();
    assert_eq!(out.registration_input().0.len(), 3);
    (engine, stamp, out)
}

#[test]
fn supplement_categories_are_selected_after_visible_l1_dedup() {
    let (_, stamp, out) = completion_fixture();
    for (slots, l1, expected) in [
        (2, vec!["甲"], vec!["你好你好", "你好你好啊"]),
        (2, vec!["你好你好"], vec!["拟好你好", "你好你好啊"]),
        (1, vec!["你好你好"], vec!["拟好你好"]),
        (1, vec!["你好你好", "拟好你好"], vec!["你好你好啊"]),
        (2, vec!["你好你好啊"], vec!["你好你好", "拟好你好"]),
    ] {
        let snapshot = snapshot_for(&stamp, &l1);
        let overlay = L2Overlay::install_with_first_row(
            &snapshot,
            &out,
            L2OverlayAnchor::new(stamp.clone()),
            ai::L2OverlayWindow {
                page_capacity: 5,
                first_row_count: l1.len(),
                page_index: 0,
            },
            L2OverlayHighlight::None,
            L2OverlayConfig::new(slots).unwrap(),
        )
        .unwrap();
        assert_eq!(
            overlay
                .l2_candidates()
                .iter()
                .map(|candidate| candidate.text())
                .collect::<Vec<_>>(),
            expected,
            "{slots} slots with {l1:?}",
        );
        assert_eq!(overlay.l1_prefix(), snapshot.candidates());
        assert!(overlay.displaced_l1().is_empty());
    }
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
        L2OverlayConfig::new(7).unwrap_err(),
        L2OverlayError::InvalidSlots(7)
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

    // A structurally invalid sibling is dropped without poisoning its valid sibling.
    let out = validate(
        &response(vec![word("bad!", "ni hao"), word("拟好", "ni hao")]),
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
    // Append-only: 5 L1 with capacity 3 and slots 1 keeps every L1 candidate.
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙", "丁", "戊"]);
    let config = L2OverlayConfig::new(1).unwrap();
    let anchor = || L2OverlayAnchor::new(stamp.clone());

    // Highlight on L1 index 2 (CandidateId 3) is safe: nothing is displaced.
    let highlighted = L2Overlay::install(
        &snapshot,
        &out,
        anchor(),
        3,
        0,
        L2OverlayHighlight::L1(CandidateId::new(3)),
        config,
    )
    .unwrap();
    assert_eq!(
        texts_of(highlighted.l1_prefix()),
        vec!["甲", "乙", "丙", "丁", "戊"]
    );
    assert!(highlighted.displaced_l1().is_empty());
    assert_eq!(highlighted.append_index(), 5);
    assert_eq!(highlighted.first_page_len(), 6);

    // No highlight → safe too.
    let ok = L2Overlay::install(
        &snapshot,
        &out,
        anchor(),
        3,
        0,
        L2OverlayHighlight::None,
        config,
    )
    .unwrap();
    assert_eq!(texts_of(ok.l1_prefix()), vec!["甲", "乙", "丙", "丁", "戊"]);
    assert!(ok.displaced_l1().is_empty());
    assert_eq!(ok.first_page_len(), 6);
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
fn association_only_result_never_publishes_associations() {
    let (e, mut stamp) = setup();
    enable_associations(&mut stamp);
    let out = validate(&response(vec![]), &e, &stamp);
    assert!(out.registration_input().0.is_empty());
    assert_eq!(
        out.associations().len(),
        1,
        "validator still sees the raw association"
    );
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
    assert!(
        !overlay.has_associations(),
        "association publication is detached"
    );
    assert!(overlay.associations().is_empty());
    assert_eq!(texts_of(overlay.l1_prefix()), vec!["甲", "乙"]);
    assert!(overlay.displaced_l1().is_empty());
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
fn l2_tail_cap_is_config_bound_and_independent_of_page_capacity() {
    let (e, stamp) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    // 4 L1, capacity 5, slots 2 → both candidates append after the full L1.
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
    assert_eq!(overlay.l2_candidates().len(), 2);
    assert_eq!(overlay.append_index(), 4);
    assert_eq!(overlay.first_page_len(), 6);
    assert!(overlay.displaced_l1().is_empty());
    assert_eq!(texts_of(overlay.l1_prefix()), vec!["甲", "乙", "丙", "丁"]);
}

/// 补充（supplement）契约：去重只限当前 L1 首行，不是全表。首行之外的 L1 同文词
/// 允许作为 L2 补充追加，L1 baseline 不截断、不挤出。
#[test]
fn same_text_dedup_is_limited_to_the_first_row_not_the_whole_l1() {
    let (e, stamp) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    // 首行按显式条数 2 上报：「你好」只出现在第 4 位（后页），因此允许补充。
    let snapshot = snapshot_for(&stamp, &["甲", "乙", "丙", "你好"]);
    let overlay = L2Overlay::install_with_first_row(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        ai::L2OverlayWindow {
            page_capacity: 2,
            first_row_count: 2,
            page_index: 0,
        },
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
    assert_eq!(overlay.l1_prefix().len(), 4);
    assert_eq!(overlay.append_index(), 4);

    // 同一份 L1，但首行上报 4 条（含「你好」）→ 首行内同文词被去重。
    let overlay = L2Overlay::install_with_first_row(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp),
        ai::L2OverlayWindow {
            page_capacity: 2,
            first_row_count: 4,
            page_index: 0,
        },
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
fn page_capacity_is_a_validation_gate_never_a_truncation_bound() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);
    let snapshot = snapshot_for(&stamp, &["甲", "乙"]);
    for capacity in [0, ai::MAX_CANDIDATE_ITEMS + 1] {
        assert_eq!(
            L2Overlay::install(
                &snapshot,
                &out,
                L2OverlayAnchor::new(stamp.clone()),
                capacity,
                0,
                L2OverlayHighlight::None,
                L2OverlayConfig::default(),
            )
            .unwrap_err(),
            L2OverlayError::Capacity
        );
    }
    // A tiny but valid capacity truncates nothing: page 0 still carries the full
    // L1 base plus the tail, so its length exceeds `page_capacity` —
    // `first_page_len()` is a length, never a capacity.
    let overlay = L2Overlay::install(
        &snapshot,
        &out,
        L2OverlayAnchor::new(stamp),
        1,
        0,
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(overlay.l1_prefix().len(), 2);
    assert_eq!(overlay.published_l2_count(), 1);
    assert_eq!(overlay.first_page_len(), 3);
    assert_eq!(
        overlay.first_page_len(),
        overlay.l1_prefix().len() + overlay.published_l2_count()
    );
    assert!(overlay.first_page_len() > 1);
}

#[test]
fn first_page_len_is_bounded_by_items_plus_slots_not_by_page_capacity() {
    let (e, stamp) = setup();
    let out = validate(
        &response(vec![word("你好", "ni hao"), word("拟好", "ni hao")]),
        &e,
        &stamp,
    );
    // A full L1 base, each text distinct from the L2 tail so nothing is deduped.
    let texts: Vec<String> = (0..ai::MAX_CANDIDATE_ITEMS)
        .map(|i| format!("候选{i}"))
        .collect();
    let l1: Vec<&str> = texts.iter().map(String::as_str).collect();
    let snapshot = snapshot_for(&stamp, &l1);
    assert_eq!(snapshot.candidates().len(), ai::MAX_CANDIDATE_ITEMS);
    for capacity in [1, ai::MAX_CANDIDATE_ITEMS] {
        let overlay = L2Overlay::install(
            &snapshot,
            &out,
            L2OverlayAnchor::new(stamp.clone()),
            capacity,
            0,
            L2OverlayHighlight::None,
            L2OverlayConfig::default(),
        )
        .unwrap();
        assert_eq!(overlay.l1_prefix().len(), ai::MAX_CANDIDATE_ITEMS);
        assert_eq!(overlay.published_l2_count(), 2);
        assert_eq!(overlay.append_index(), ai::MAX_CANDIDATE_ITEMS);
        assert_eq!(overlay.first_page_len(), ai::MAX_CANDIDATE_ITEMS + 2);
        assert!(overlay.first_page_len() >= capacity);
        assert!(overlay.displaced_l1().is_empty());
    }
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

/// 去重范围只限显式上报的 L1 首行：首行同文词不再重复补充，首行之外的 L1 词允许由 L2
/// 在后页补充（不是全表去重），且 L1 baseline 始终完整保留。
#[test]
fn dedupe_is_scoped_to_the_reported_first_row_only() {
    let (e, stamp) = setup();
    let out = validate(&response(vec![word("你好", "ni hao")]), &e, &stamp);

    // 首行（第 1 个）就是「你好」→ 去重，不追加。
    let first_row_has_it = snapshot_for(&stamp, &["你好", "乙", "丙", "丁"]);
    let overlay = L2Overlay::install_with_first_row(
        &first_row_has_it,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        ai::L2OverlayWindow {
            page_capacity: 5,
            first_row_count: 1,
            page_index: 0,
        },
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert!(!overlay.has_l2());
    assert!(overlay.displaced_l1().is_empty());

    // 「你好」只出现在首行之后 → 允许补充，L1 三条完整保留在尾部追加。
    let later_page_has_it = snapshot_for(&stamp, &["甲", "你好", "丙"]);
    let overlay = L2Overlay::install_with_first_row(
        &later_page_has_it,
        &out,
        L2OverlayAnchor::new(stamp.clone()),
        ai::L2OverlayWindow {
            page_capacity: 5,
            first_row_count: 1,
            page_index: 0,
        },
        L2OverlayHighlight::None,
        L2OverlayConfig::default(),
    )
    .unwrap();
    assert_eq!(texts_of(overlay.l1_prefix()), vec!["甲", "你好", "丙"]);
    assert_eq!(overlay.append_index(), 3);
    assert_eq!(
        overlay
            .l2_candidates()
            .iter()
            .map(|c| c.text())
            .collect::<Vec<_>>(),
        vec!["你好"]
    );

    // 显式首行条数为 0 是无效输入，失败闭合。
    assert_eq!(
        L2Overlay::install_with_first_row(
            &later_page_has_it,
            &out,
            L2OverlayAnchor::new(stamp),
            ai::L2OverlayWindow {
                page_capacity: 5,
                first_row_count: 0,
                page_index: 0,
            },
            L2OverlayHighlight::None,
            L2OverlayConfig::default(),
        )
        .unwrap_err(),
        L2OverlayError::Capacity
    );
}
