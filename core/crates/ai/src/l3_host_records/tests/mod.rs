//! Local authority fixtures stay inside the crate; public callers cannot build them.
use super::*;
use format::constants::AI_CONTRACT_SCHEMA;

fn document() -> DocumentAnchor {
    DocumentAnchor {
        document_id: digest(b"document"),
        document_revision: 1,
        target_prefix_utf8_digest: digest(b"prefix"),
        target_suffix_utf8_digest: digest(b"suffix"),
    }
}
fn cursor(offset: u64) -> CursorAnchor {
    CursorAnchor {
        document_id: document().document_id,
        utf16_offset: offset,
        selection_empty: true,
        surrounding_utf8_digest: digest(b"cursor"),
    }
}
fn range() -> Utf16Range {
    Utf16Range { start: 10, end: 15 }
}
fn original() -> &'static str {
    "我在这理。"
}
fn replacement() -> &'static str {
    "我在这里。"
}
fn host_proof(offset: u64) -> HostRangeProof {
    HostRangeProof {
        source_sentence_id: 1,
        utf16_range: range(),
        expected_text: original().into(),
        expected_utf8_digest: digest(original().as_bytes()),
        pre_write_cursor_anchor: cursor(offset),
        pre_write_document_anchor: document(),
        capability_revision: 1,
    }
}
fn produced_proof(offset: u64) -> ProducedSpanProof {
    ProducedSpanProof {
        sentence_id: 1,
        component_span_ids: vec![1, 2],
        session_id: 2,
        activation_id: 3,
        correction_generation: 4,
        expected_text: original().into(),
        expected_utf8_digest: digest(original().as_bytes()),
        utf16_range: range(),
        document_anchor: document(),
        cursor_anchor: cursor(15),
        host_range_proof: host_proof(offset),
    }
}
fn result() -> L3CorrectionResult {
    L3CorrectionResult {
        schema_version: AI_CONTRACT_SCHEMA,
        correction_kind: CorrectionKind::TypoOnly,
        source_sentence_id: 1,
        session_id: 2,
        activation_id: 3,
        correction_generation: 4,
        config_revision: 1,
        privacy_revision: 1,
        cursor_anchor: cursor(15),
        document_anchor: document(),
        expected_utf8_digest: digest(original().as_bytes()),
        expected_text: original().into(),
        replacement_text: replacement().into(),
        edits: vec![LocalEdit {
            relative_utf16_start: 3,
            relative_utf16_end: 4,
            expected_text: "理".into(),
            replacement_text: "里".into(),
        }],
    }
}
fn context(offset: u64) -> L3ValidationContext {
    L3ValidationContext {
        source_sentence_id: 1,
        ledger_state: L3TransactionState::Pending,
        transaction_id: None,
        session_id: 2,
        activation_id: 3,
        correction_generation: 4,
        config_revision: 1,
        privacy_revision: 1,
        host: L3HostSnapshot {
            range_proof: host_proof(offset),
            platform_atomic_replace_ready: true,
        },
    }
}
fn atomic() -> AtomicReplaceReceipt {
    AtomicReplaceReceipt {
        transaction_id: 7,
        source_sentence_id: 1,
        session_id: 2,
        activation_id: 3,
        correction_generation: 4,
        host_succeeded: true,
        pre_write_cursor_anchor: cursor(20),
        pre_write_document_anchor: document(),
        old_utf16_range: range(),
        new_utf16_range: range(),
        new_cursor_anchor: cursor(21),
        new_document_anchor: document(),
        old_text: original().into(),
        new_text: replacement().into(),
        old_utf8_digest: digest(original().as_bytes()),
        new_utf8_digest: digest(replacement().as_bytes()),
    }
}
fn transaction() -> L3TransactionReceipt {
    L3TransactionReceipt {
        transaction_id: 7,
        session_id: 2,
        activation_id: 3,
        component_span_ids: vec![1, 2],
        source_sentence_id: 1,
        expected_text: original().into(),
        replacement_text: replacement().into(),
        expected_utf8_digest: digest(original().as_bytes()),
        replacement_utf8_digest: digest(replacement().as_bytes()),
        expected_utf16_range: range(),
        replacement_utf16_range: range(),
        correction_generation: 4,
        document_anchor: document(),
        cursor_anchor: cursor(21),
        atomic_receipt: atomic(),
        state: L3TransactionState::Applied,
    }
}
fn undo_context() -> L3UndoContext {
    L3UndoContext {
        session_id: 2,
        activation_id: 3,
        source_sentence_id: 1,
        latest_transaction_id: Some(7),
        current_correction_generation: 4,
        original_text: original().into(),
        original_utf8_digest: digest(original().as_bytes()),
        original_utf16_range: range(),
        new_input_overlaps: false,
        current_text: replacement().into(),
        current_utf8_digest: digest(replacement().as_bytes()),
        current_utf16_range: range(),
        current_cursor: cursor(21),
        current_document: document(),
    }
}
fn undo() -> UndoReceipt {
    let forward = atomic();
    let mut inverse = forward.clone();
    inverse.pre_write_cursor_anchor = forward.new_cursor_anchor.clone();
    inverse.pre_write_document_anchor = forward.new_document_anchor.clone();
    inverse.old_text = forward.new_text.clone();
    inverse.old_utf8_digest = forward.new_utf8_digest;
    inverse.new_text = forward.old_text.clone();
    inverse.new_utf8_digest = forward.old_utf8_digest;
    UndoReceipt {
        transaction_id: 7,
        restored_text: original().into(),
        restored_utf8_digest: digest(original().as_bytes()),
        restored_utf16_range: range(),
        atomic_receipt: forward,
        undo_atomic_receipt: inverse,
        ledger_state: L3TransactionState::Undone,
        restored_correction_generation: 4,
    }
}
#[test]
fn undo_restores_the_forward_old_side_and_requires_a_successful_inverse_write() {
    let good = undo();
    good.validate().unwrap();
    let mut bad = good.clone();
    bad.restored_text = replacement().into();
    bad.restored_utf8_digest = digest(replacement().as_bytes());
    assert_eq!(bad.validate(), Err(L3UndoError::DigestMismatch));
    let mut bad = good.clone();
    bad.restored_utf16_range = Utf16Range { start: 11, end: 16 };
    assert_eq!(bad.validate(), Err(L3UndoError::DigestMismatch));
    let mut bad = good.clone();
    bad.restored_utf8_digest = digest(b"wrong");
    assert_eq!(bad.validate(), Err(L3UndoError::DigestMismatch));
    let mut bad = good.clone();
    bad.undo_atomic_receipt.host_succeeded = false;
    assert_eq!(bad.validate(), Err(L3UndoError::HostFailure));
    let mut bad = good;
    bad.transaction_id += 1;
    assert_eq!(bad.validate(), Err(L3UndoError::StaleAnchor));
}
#[test]
fn undo_context_checks_original_full_text_range_and_every_error_variant() {
    let receipt = transaction();
    let context = undo_context();
    context.validate_against(&receipt).unwrap();
    let mut bad = context.clone();
    bad.latest_transaction_id = None;
    assert_eq!(bad.validate_against(&receipt), Err(L3UndoError::NotLatest));
    let mut bad = context.clone();
    bad.new_input_overlaps = true;
    assert_eq!(
        bad.validate_against(&receipt),
        Err(L3UndoError::NewInputOverlaps)
    );
    let mut bad = context.clone();
    bad.current_cursor = cursor(22);
    assert_eq!(
        bad.validate_against(&receipt),
        Err(L3UndoError::StaleAnchor)
    );
    let mut bad = context.clone();
    bad.original_text = replacement().into();
    bad.original_utf8_digest = digest(replacement().as_bytes());
    assert_eq!(
        bad.validate_against(&receipt),
        Err(L3UndoError::DigestMismatch)
    );
    let mut bad = context.clone();
    bad.original_utf16_range = Utf16Range { start: 11, end: 16 };
    assert_eq!(
        bad.validate_against(&receipt),
        Err(L3UndoError::StaleAnchor)
    );
    let mut bad = context;
    bad.current_utf8_digest = digest(b"wrong");
    assert_eq!(
        bad.validate_against(&receipt),
        Err(L3UndoError::DigestMismatch)
    );
    let mut bad = receipt.clone();
    bad.state = L3TransactionState::Undone;
    assert_eq!(
        undo_context().validate_against(&bad),
        Err(L3UndoError::AlreadyUndone)
    );
    let mut bad = receipt;
    bad.atomic_receipt.host_succeeded = false;
    assert_eq!(
        undo_context().validate_against(&bad),
        Err(L3UndoError::HostFailure)
    );
}
#[test]
fn fresh_host_proof_allows_outside_motion_and_supplies_pre_write_anchors() {
    let mut proof = produced_proof(25);
    let mut current = context(25);
    proof
        .host_range_proof
        .pre_write_document_anchor
        .document_revision += 1;
    current.host.range_proof = proof.host_range_proof.clone();
    let validated = validate_l3_result(result(), &proof, &current).unwrap();
    let request = validated.atomic_request();
    assert_eq!(request.pre_write_cursor_anchor, cursor(25));
    assert_eq!(request.pre_write_document_anchor.document_revision, 2);
    request.validate().unwrap();
    // A host snapshot not frozen into the ledger proof cannot supply write anchors.
    current.host.range_proof.pre_write_cursor_anchor = cursor(26);
    assert!(validate_l3_result(result(), &proof, &current).is_err());
}
#[test]
fn cursor_inside_selection_or_crossing_target_is_not_compatible() {
    for offset in [11, 12, 14, 0, 9, 10] {
        assert!(
            validate_l3_result(result(), &produced_proof(offset), &context(offset)).is_err(),
            "accepted offset {offset}"
        );
    }
    for offset in [15, 16, 25] {
        validate_l3_result(result(), &produced_proof(offset), &context(offset)).unwrap();
    }
    let mut proof = produced_proof(25);
    proof
        .host_range_proof
        .pre_write_cursor_anchor
        .selection_empty = false;
    assert!(proof.validate().is_err());
    let mut host = host_proof(12);
    assert!(host.validate().is_err());
    host.pre_write_cursor_anchor = cursor(10);
    host.validate().unwrap();
}
#[test]
fn host_text_digest_range_and_private_ledger_state_all_gate_validation() {
    let mut proof = produced_proof(25);
    proof.host_range_proof.expected_text = replacement().into();
    proof.host_range_proof.expected_utf8_digest = digest(replacement().as_bytes());
    assert!(proof.validate().is_err());
    let mut proof = produced_proof(25);
    proof.host_range_proof.utf16_range = Utf16Range { start: 11, end: 16 };
    assert!(proof.validate().is_err());
    let proof = produced_proof(25);
    for state in [
        L3TransactionState::Applied,
        L3TransactionState::Undone,
        L3TransactionState::Invalid,
    ] {
        let mut current = context(25);
        current.ledger_state = state;
        assert!(validate_l3_result(result(), &proof, &current).is_err());
    }
    let mut current = context(25);
    current.transaction_id = Some(7);
    assert!(validate_l3_result(result(), &proof, &current).is_err());
}
#[test]
fn receipt_cursor_is_a_legal_boundary_not_forced_to_replacement_end() {
    let good = atomic();
    good.validate().unwrap();
    let request = validate_l3_result(result(), &produced_proof(20), &context(20))
        .unwrap()
        .atomic_request();
    good.validate_against(&request).unwrap();
    assert_ne!(
        good.new_cursor_anchor.utf16_offset,
        good.new_utf16_range.end
    );
    let mut inside = good.clone();
    inside.new_cursor_anchor = cursor(12);
    inside.validate().unwrap(); // Valid post-write scalar boundary, not a new L3 permit.
    let mut surrogate = good.clone();
    surrogate.old_text = "😀理。".into();
    surrogate.new_text = "😀里。".into();
    surrogate.old_utf8_digest = digest(surrogate.old_text.as_bytes());
    surrogate.new_utf8_digest = digest(surrogate.new_text.as_bytes());
    surrogate.old_utf16_range.end = 14;
    surrogate.new_utf16_range.end = 14;
    surrogate.new_cursor_anchor = cursor(11);
    assert!(
        surrogate.validate().is_err(),
        "post-write cursor splits a surrogate"
    );
    surrogate.new_cursor_anchor = cursor(12);
    surrogate.validate().unwrap();
    let mut bad = good;
    bad.new_utf16_range.start += 1;
    assert!(bad.validate().is_err());
}
#[test]
fn all_state_edges_are_explicit_and_terminal_states_never_retrigger() {
    use L3TransactionState::*;
    let states = [Pending, Applied, Undone, Invalid];
    // Independent truth table, including all forbidden self/back edges.
    let expected = [
        [false, true, false, true],
        [false, false, true, true],
        [false, false, false, true],
        [false, false, false, false],
    ];
    for (i, from) in states.iter().enumerate() {
        for (j, to) in states.iter().enumerate() {
            assert_eq!(
                from.can_transition_to(*to),
                expected[i][j],
                "{from:?} -> {to:?}"
            );
        }
    }
}
