#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l3_host_records::*;
use ai::produced_span_ledger::*;
use format::ai_contract::{CommitSource, digest};
use format::commit_contract::*;

#[path = "produced_span_ledger/auto_route.rs"]
mod auto_route;
#[path = "produced_span_ledger/observations.rs"]
mod observations;
#[path = "produced_span_ledger/regressions.rs"]
mod regressions;

fn document(text: &str, revision: u64) -> DocumentAnchor {
    DocumentAnchor {
        document_id: digest(b"document"),
        document_revision: revision,
        target_prefix_utf8_digest: digest(text.as_bytes()),
        target_suffix_utf8_digest: digest(text.as_bytes()),
    }
}
fn cursor(offset: u64) -> CursorAnchor {
    CursorAnchor {
        document_id: digest(b"document"),
        utf16_offset: offset,
        selection_empty: true,
        surrounding_utf8_digest: digest(b"cursor"),
    }
}
fn commit(text: &str, start: u64, sequence: u64) -> SuccessfulCommitReceipt {
    let range = Utf16Range {
        start,
        end: start + text.encode_utf16().count() as u64,
    };
    SuccessfulCommitReceipt {
        session_id: 1,
        activation_id: 1,
        generation: sequence,
        text: text.into(),
        receipt: AtomicCommitReceipt {
            prepared_id: sequence,
            source: CommitSource::L1,
            preflight_digest: digest(b"preflight"),
            committed_text_digest: digest(text.as_bytes()),
            committed_utf16_range: range,
            l1_segment_range: range,
            association_segment_range: None,
            document_anchor: document(text, sequence),
            cursor_anchor: cursor(range.start),
            commit_sequence: sequence,
            host_succeeded: true,
        },
        post_write: CommitPostWriteSnapshot {
            document_anchor: document(text, sequence + 1),
            cursor_anchor: cursor(range.end),
        },
    }
}
fn window(text: &str, start: u64) -> HostReadbackWindow {
    let end = start + text.encode_utf16().count() as u64;
    HostReadbackWindow {
        session_id: 1,
        activation_id: 1,
        document_anchor: document(text, 99),
        cursor_anchor: cursor(end),
        window_range: Utf16Range { start, end },
        window_text: text.into(),
        window_utf8_digest: digest(text.as_bytes()),
        capability_revision: 1,
    }
}
fn boundary(
    ledger: &mut ProducedSpanLedger,
    w: &HostReadbackWindow,
    sequence: u64,
) -> ProducedSentence {
    let event = SentenceBoundary {
        boundary_id: sequence,
        kind: SentenceBoundaryKind::Period,
        source: SentenceBoundarySource::CommittedCharacter('。'),
        commit_id: sequence,
        session_id: 1,
        activation_id: 1,
        generation: sequence,
        document_anchor: w.document_anchor.clone(),
        cursor_anchor: w.cursor_anchor.clone(),
        raw_ascii_context: String::new(),
    };
    ledger.on_sentence_boundary(&event, w).unwrap()
}
fn host(s: &ProducedSentence) -> L3HostSnapshot {
    L3HostSnapshot {
        platform_atomic_replace_ready: true,
        range_proof: HostRangeProof {
            source_sentence_id: s.sentence_id,
            utf16_range: s.utf16_range,
            expected_text: s.expected_text.clone(),
            expected_utf8_digest: s.expected_utf8_digest,
            pre_write_cursor_anchor: s.cursor_anchor.clone(),
            pre_write_document_anchor: s.document_anchor.clone(),
            capability_revision: 1,
        },
    }
}
#[test]
fn successful_receipts_only_and_contiguous_sentence_uses_current_not_old_revisions() {
    let mut ledger = ProducedSpanLedger::default();
    let mut bad = commit("鸟儿", 0, 1);
    bad.receipt.host_succeeded = false;
    assert!(ledger.record_success(bad).is_err());
    ledger.record_success(commit("鸟儿", 0, 1)).unwrap();
    ledger.record_success(commit("飞祥。", 2, 2)).unwrap();
    let s = boundary(&mut ledger, &window("鸟儿飞祥。", 0), 2);
    assert_eq!(s.expected_text, "鸟儿飞祥。");
    assert_eq!(s.component_span_ids.len(), 2);
    assert_eq!(s.document_anchor.document_revision, 99);
    assert!(
        ledger
            .prove_exact(s.sentence_id, s.expected_utf8_digest, &host(&s).range_proof)
            .is_ok()
    );
    assert!(ledger.record_success(commit("鸟儿", 0, 1)).is_err());
}
#[test]
fn missing_boundary_and_failed_exact_readback_never_grant_proof() {
    let mut ledger = ProducedSpanLedger::default();
    ledger.record_success(commit("飞祥。", 0, 1)).unwrap();
    let w = window("飞祥。", 0);
    assert!(
        ledger
            .find_contiguous_sentence(1, 1, &w.cursor_anchor, &w)
            .is_none()
    );
    let s = boundary(&mut ledger, &w, 1);
    let mut h = host(&s);
    h.range_proof.utf16_range.start += 1;
    assert!(
        ledger
            .prove_exact(s.sentence_id, s.expected_utf8_digest, &h.range_proof)
            .is_err()
    );
    ledger.invalidate_sentence(s.sentence_id);
    assert!(
        ledger
            .prove_exact(s.sentence_id, s.expected_utf8_digest, &host(&s).range_proof)
            .is_err()
    );
}
fn admission() -> L3Admission {
    L3Admission {
        ai_master_enabled: true,
        l3_auto_enabled: true,
        independent_consent: true,
        provider_scope_matches: true,
        safe_target: true,
        privacy_allows_exact_text: true,
        macos_atomic_ready: true,
        ios_keyboard_v1: false,
        config_revision: 1,
        privacy_revision: 1,
        capability_revision: 1,
    }
}
fn ready(text: &str) -> (ProducedSpanLedger, ProducedSentence) {
    let mut ledger = ProducedSpanLedger::default();
    ledger.update_admission(admission());
    ledger.record_success(commit(text, 0, 1)).unwrap();
    let s = boundary(&mut ledger, &window(text, 0), 1);
    (ledger, s)
}
fn result(s: &ProducedSentence) -> L3CorrectionResult {
    use ai::l3_contract::*;
    let edit = LocalEdit {
        relative_utf16_start: 1,
        relative_utf16_end: 2,
        expected_text: "祥".into(),
        replacement_text: "翔".into(),
    };
    L3CorrectionResult::bind(
        L3ProviderResponse {
            schema_version: 1,
            correction_kind: CorrectionKind::TypoOnly,
            expected_utf8_digest: s.expected_utf8_digest,
            replacement_text: s.expected_text.replace('祥', "翔"),
            edits: vec![edit],
        },
        &L3RequestBinding {
            source_sentence_id: s.sentence_id,
            session_id: s.session_id,
            activation_id: s.activation_id,
            correction_generation: s.correction_generation,
            config_revision: 1,
            privacy_revision: 1,
            utf16_range: s.utf16_range,
            expected_text: s.expected_text.clone(),
            expected_utf8_digest: s.expected_utf8_digest,
            cursor_anchor: s.cursor_anchor.clone(),
            document_anchor: s.document_anchor.clone(),
        },
    )
    .unwrap()
}
fn replaced(r: &AtomicReplaceRequest, id: u64) -> AtomicReplaceReceipt {
    AtomicReplaceReceipt {
        transaction_id: id,
        source_sentence_id: r.source_sentence_id,
        session_id: r.session_id,
        activation_id: r.activation_id,
        correction_generation: r.correction_generation,
        host_succeeded: true,
        pre_write_cursor_anchor: r.pre_write_cursor_anchor.clone(),
        pre_write_document_anchor: r.pre_write_document_anchor.clone(),
        old_utf16_range: r.utf16_range,
        new_utf16_range: r.utf16_range,
        new_cursor_anchor: r.pre_write_cursor_anchor.clone(),
        new_document_anchor: document(&r.replacement_text, 100),
        old_text: r.expected_text.clone(),
        new_text: r.replacement_text.clone(),
        old_utf8_digest: r.expected_utf8_digest,
        new_utf8_digest: digest(r.replacement_text.as_bytes()),
    }
}
fn mark(
    ledger: &mut ProducedSpanLedger,
    r: &AtomicReplaceRequest,
    receipt: &AtomicReplaceReceipt,
) -> Result<L3TransactionReceipt, LedgerError> {
    ledger.mark_replaced(
        r.source_sentence_id,
        r.correction_generation,
        r.expected_utf8_digest,
        r.replacement_text.clone(),
        r.pre_write_cursor_anchor.clone(),
        r.pre_write_document_anchor.clone(),
        receipt,
    )
}
#[test]
fn validated_atomic_receipt_is_single_use_and_safe_native_undo_is_two_phase() {
    let (mut ledger, s) = ready("飞祥。");
    let request = ledger
        .validate_result(result(&s), host(&s))
        .unwrap()
        .atomic_request();
    let receipt = replaced(&request, 9);
    let transaction = mark(&mut ledger, &request, &receipt).unwrap();
    transaction.validate().unwrap();
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Applied);
    assert!(mark(&mut ledger, &request, &receipt).is_err());
    assert!(
        ledger
            .prove_exact(s.sentence_id, s.expected_utf8_digest, &host(&s).range_proof)
            .is_err()
    );
    let post = L3HostSnapshot {
        platform_atomic_replace_ready: true,
        range_proof: HostRangeProof {
            source_sentence_id: s.sentence_id,
            utf16_range: request.utf16_range,
            expected_text: receipt.new_text.clone(),
            expected_utf8_digest: receipt.new_utf8_digest,
            pre_write_cursor_anchor: receipt.new_cursor_anchor.clone(),
            pre_write_document_anchor: receipt.new_document_anchor.clone(),
            capability_revision: 1,
        },
    };
    let mut wrong = post.clone();
    wrong.range_proof.pre_write_cursor_anchor.utf16_offset += 1;
    assert_eq!(ledger.undo(9, &wrong), Err(L3UndoError::StaleAnchor));
    let inverse = ledger.undo(9, &post).unwrap();
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Applied);
    let undo_receipt = replaced(&inverse, 9);
    ledger
        .confirm_undo(9, &undo_receipt)
        .unwrap()
        .validate()
        .unwrap();
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Undone);
    assert_eq!(ledger.correction_generation_for(s.sentence_id), Some(1));
    assert_eq!(ledger.undo(9, &post), Err(L3UndoError::AlreadyUndone));
}
#[test]
fn all_result_stamps_and_exact_host_evidence_are_rechecked() {
    for field in 0..13 {
        let (mut ledger, s) = ready("飞祥。");
        let mut r = result(&s);
        let mut h = host(&s);
        match field {
            0 => r.source_sentence_id += 1,
            1 => r.session_id += 1,
            2 => r.activation_id += 1,
            3 => r.correction_generation += 1,
            4 => r.config_revision += 1,
            5 => r.privacy_revision += 1,
            6 => r.expected_utf8_digest = digest(b"wrong"),
            7 => r.expected_text = "飞翔。".into(),
            8 => r.document_anchor.document_id = digest(b"other"),
            9 => r.cursor_anchor.utf16_offset = 1,
            10 => h.range_proof.utf16_range.end += 1,
            11 => h.range_proof.capability_revision += 1,
            _ => h.platform_atomic_replace_ready = false,
        }
        assert_eq!(
            ledger.validate_result(r, h),
            Err(LedgerError::StaleDropped),
            "field {field}"
        );
        assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Pending);
        assert_eq!(ledger.correction_generation_for(s.sentence_id), Some(1));
        let valid = ledger
            .validate_result(result(&s), host(&s))
            .unwrap()
            .atomic_request();
        assert!(
            mark(&mut ledger, &valid, &replaced(&valid, 9)).is_ok(),
            "field {field}"
        );
    }
}
#[test]
fn validator_reconstructs_all_non_edit_scalars_and_rejects_non_typo_changes() {
    for field in 0..10 {
        let (mut ledger, s) = ready("飞祥。");
        let mut r = result(&s);
        match field {
            0 => r.edits.clear(),
            1 => r.edits = vec![r.edits[0].clone(); 3],
            2 => r.edits[0].replacement_text = "a".into(),
            3 => r.edits[0].replacement_text = "翔啊".into(),
            4 => r.replacement_text = "飞翔！".into(),
            5 => r.replacement_text = "飞 翔。".into(),
            6 => r.edits[0].relative_utf16_start = 99,
            7 => r.edits.push(r.edits[0].clone()),
            8 => r.edits[0].expected_text = "飞".into(),
            _ => r.replacement_text = "翔飞。".into(),
        }
        assert!(
            ledger.validate_result(r, host(&s)).is_err(),
            "field {field}"
        );
    }
    let (mut ledger, s) = ready("飞祥汽。");
    let mut r = result(&s);
    r.edits.push(ai::l3_contract::LocalEdit {
        relative_utf16_start: 2,
        relative_utf16_end: 3,
        expected_text: "汽".into(),
        replacement_text: "气".into(),
    });
    r.replacement_text = "飞翔气。".into();
    assert_eq!(
        ledger.validate_result(r, host(&s)).unwrap().edits().len(),
        2
    );
}
#[test]
fn arbitrary_provider_text_or_forged_receipt_cannot_register_replacement() {
    for field in 0..12 {
        let (mut ledger, s) = ready("飞祥。");
        let r = ledger
            .validate_result(result(&s), host(&s))
            .unwrap()
            .atomic_request();
        let mut receipt = replaced(&r, 9);
        match field {
            0 => receipt.host_succeeded = false,
            1 => receipt.source_sentence_id += 1,
            2 => receipt.session_id += 1,
            3 => receipt.activation_id += 1,
            4 => receipt.correction_generation += 1,
            5 => receipt.old_utf8_digest = digest(b"wrong"),
            6 => receipt.new_utf8_digest = digest(b"wrong"),
            7 => receipt.pre_write_cursor_anchor.utf16_offset += 1,
            8 => receipt.pre_write_document_anchor.document_id = digest(b"other"),
            9 => receipt.new_utf16_range.end += 1,
            10 => receipt.new_document_anchor.document_id = digest(b"other"),
            _ => receipt.pre_write_document_anchor.document_revision += 1,
        }
        assert!(mark(&mut ledger, &r, &receipt).is_err(), "field {field}");
    }
    let (mut ledger, s) = ready("飞祥。");
    let r = AtomicReplaceRequest {
        source_sentence_id: s.sentence_id,
        session_id: 1,
        activation_id: 1,
        utf16_range: s.utf16_range,
        expected_text: s.expected_text.clone(),
        expected_utf8_digest: s.expected_utf8_digest,
        replacement_text: "飞翔。".into(),
        correction_generation: 1,
        pre_write_cursor_anchor: s.cursor_anchor.clone(),
        pre_write_document_anchor: s.document_anchor.clone(),
    };
    assert!(
        mark(&mut ledger, &r, &replaced(&r, 9)).is_err(),
        "no generic text apply escape"
    );
}
#[test]
fn sentences_have_independent_generation_and_finalized_components_never_retrigger() {
    let (mut ledger, s1) = ready("飞祥。");
    ledger.record_success(commit("鸟儿。", 3, 2)).unwrap();
    let s2 = boundary(&mut ledger, &window("鸟儿。", 3), 2);
    assert_eq!(s2.expected_text, "鸟儿。");
    assert_eq!(ledger.correction_generation_for(s1.sentence_id), Some(1));
    ledger.invalidate_sentence(s2.sentence_id);
    assert_eq!(ledger.correction_generation_for(s1.sentence_id), Some(1));
    let mut h = host(&s1);
    h.range_proof.pre_write_cursor_anchor = cursor(6);
    h.range_proof.pre_write_document_anchor.document_revision = 200;
    assert!(ledger.validate_result(result(&s1), h).is_ok());
    assert!(
        ledger
            .find_contiguous_sentence(1, 1, &cursor(6), &window("鸟儿。", 3))
            .is_none()
    );
}
#[test]
fn ring_eviction_cursor_external_edit_source_undo_and_gate_change_invalidate() {
    let (mut ledger, first) = ready("飞祥。");
    for i in 2..=34 {
        ledger.record_success(commit("鸟", i + 2, i)).unwrap();
    }
    assert_eq!(ledger.span_count(), 32);
    assert_eq!(
        ledger.status(first.sentence_id),
        L3TransactionState::Invalid
    );
    for event in 0..5 {
        let (mut ledger, s) = ready("飞祥。");
        match event {
            0 => ledger.cursor_changed(&document("unrelated", 999), &cursor(1)),
            1 => ledger.external_edit(Utf16Range { start: 1, end: 1 }),
            2 => ledger.undo_source_commit(1),
            3 => ledger.missing_replace_receipt(s.sentence_id),
            _ => {
                let mut a = admission();
                a.independent_consent = false;
                ledger.update_admission(a);
            }
        }
        assert_eq!(
            ledger.status(s.sentence_id),
            L3TransactionState::Invalid,
            "event {event}"
        );
    }
}
#[test]
fn non_contiguous_spans_never_include_unowned_gap_and_ios_never_authorizes() {
    let mut ledger = ProducedSpanLedger::default();
    ledger.record_success(commit("原句", 0, 1)).unwrap();
    ledger.record_success(commit("飞祥。", 10, 2)).unwrap();
    let s = boundary(&mut ledger, &window("飞祥。", 10), 2);
    assert_eq!(s.expected_text, "飞祥。");
    assert_eq!(s.component_span_ids.len(), 1);
    let mut a = admission();
    a.ios_keyboard_v1 = true;
    let mut ledger = ProducedSpanLedger::default();
    ledger.update_admission(a);
    ledger.record_success(commit("飞祥。", 0, 1)).unwrap();
    let s = boundary(&mut ledger, &window("飞祥。", 0), 1);
    assert_eq!(
        ledger.validate_result(result(&s), host(&s)),
        Err(LedgerError::Disabled)
    );
}
#[test]
fn only_latest_transaction_can_undo_and_later_overlap_blocks_its_inverse() {
    let (mut ledger, first) = ready("飞祥。");
    let r1 = ledger
        .validate_result(result(&first), host(&first))
        .unwrap()
        .atomic_request();
    let t1 = mark(&mut ledger, &r1, &replaced(&r1, 9)).unwrap();
    ledger.record_success(commit("飞祥。", 3, 2)).unwrap();
    let second = boundary(&mut ledger, &window("飞祥。", 3), 2);
    let r2 = ledger
        .validate_result(result(&second), host(&second))
        .unwrap()
        .atomic_request();
    let t2 = mark(&mut ledger, &r2, &replaced(&r2, 10)).unwrap();
    let post = |tx: &L3TransactionReceipt| L3HostSnapshot {
        platform_atomic_replace_ready: true,
        range_proof: HostRangeProof {
            source_sentence_id: tx.source_sentence_id,
            utf16_range: tx.replacement_utf16_range,
            expected_text: tx.replacement_text.clone(),
            expected_utf8_digest: tx.replacement_utf8_digest,
            pre_write_cursor_anchor: tx.cursor_anchor.clone(),
            pre_write_document_anchor: tx.document_anchor.clone(),
            capability_revision: 1,
        },
    };
    assert_eq!(ledger.undo(9, &post(&t1)), Err(L3UndoError::NotLatest));
    ledger.external_edit(Utf16Range { start: 4, end: 5 });
    assert_eq!(
        ledger.status(first.sentence_id),
        L3TransactionState::Applied
    );
    assert_eq!(ledger.undo(10, &post(&t2)), Err(L3UndoError::StaleAnchor));
}
#[test]
fn boundaries_are_deduplicated_and_cannot_exist_without_successful_commit() {
    let mut ledger = ProducedSpanLedger::default();
    let w = window("飞祥.", 0);
    let mut event = SentenceBoundary {
        boundary_id: 1,
        kind: SentenceBoundaryKind::Period,
        source: SentenceBoundarySource::CommittedCharacter('.'),
        commit_id: 1,
        session_id: 1,
        activation_id: 1,
        generation: 1,
        document_anchor: w.document_anchor.clone(),
        cursor_anchor: w.cursor_anchor.clone(),
        raw_ascii_context: ".".into(),
    };
    assert!(ledger.on_sentence_boundary(&event, &w).is_none());
    ledger.record_success(commit("飞祥.", 0, 1)).unwrap();
    event.generation = 2;
    assert!(ledger.on_sentence_boundary(&event, &w).is_none());
    event.generation = 1;
    event.raw_ascii_context = "3.14".into();
    assert!(ledger.on_sentence_boundary(&event, &w).is_none());
    event.raw_ascii_context = ".".into();
    assert!(ledger.on_sentence_boundary(&event, &w).is_some());
    assert!(ledger.on_sentence_boundary(&event, &w).is_none());
    event.boundary_id = 2;
    assert!(
        ledger.on_sentence_boundary(&event, &w).is_none(),
        "不能复用已经成句的组件"
    );
}
#[test]
fn association_components_come_from_one_successful_receipt_and_undo_invalidates_both() {
    let mut ledger = ProducedSpanLedger::default();
    let mut c = commit("飞祥。", 0, 1);
    c.receipt.source = CommitSource::Association;
    c.receipt.l1_segment_range.end = 2;
    c.receipt.association_segment_range = Some(Utf16Range { start: 2, end: 3 });
    ledger.record_success(c).unwrap();
    let s = boundary(&mut ledger, &window("飞祥。", 0), 1);
    assert_eq!(s.component_span_ids.len(), 2);
    assert_eq!(s.commit_sequence_start, s.commit_sequence_end);
    ledger.undo_source_commit(1);
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Invalid);
    // 没有 sequence 连续性，即使文本/range 连着也不得拼入旧组件。
    let mut ledger = ProducedSpanLedger::default();
    ledger.record_success(commit("鸟儿", 0, 1)).unwrap();
    ledger.record_success(commit("飞祥。", 2, 3)).unwrap();
    assert_eq!(
        boundary(&mut ledger, &window("鸟儿飞祥。", 0), 3).expected_text,
        "飞祥。"
    );
}
#[test]
fn existing_runtime_owns_ledger_and_privacy_change_invalidates_it() {
    let mut runtime = ai::AiRuntime::default();
    runtime.produced_spans().update_admission(admission());
    runtime
        .produced_spans()
        .record_success(commit("飞祥。", 0, 1))
        .unwrap();
    let s = boundary(runtime.produced_spans(), &window("飞祥。", 0), 1);
    let mut privacy = ai::PrivacyContext::local_only();
    privacy.allow_cloud = true;
    runtime.update_privacy(privacy);
    assert_eq!(
        runtime.produced_spans().status(s.sentence_id),
        L3TransactionState::Invalid
    );
}
#[test]
fn swapped_han_scalars_are_not_typo_only_even_when_two_edits_reconstruct_exactly() {
    let (mut ledger, s) = ready("飞祥。");
    let mut r = result(&s);
    r.replacement_text = "祥飞。".into();
    r.edits = vec![
        ai::l3_contract::LocalEdit {
            relative_utf16_start: 0,
            relative_utf16_end: 1,
            expected_text: "飞".into(),
            replacement_text: "祥".into(),
        },
        ai::l3_contract::LocalEdit {
            relative_utf16_start: 1,
            relative_utf16_end: 2,
            expected_text: "祥".into(),
            replacement_text: "飞".into(),
        },
    ];
    assert!(ledger.validate_result(r, host(&s)).is_err());
}
#[test]
fn classifier_excludes_internal_ascii_dots() {
    for raw in [
        "3.14",
        "v1.2.3",
        "example.com",
        "host.local",
        "https://example.com/a",
        "1.",
        "example.",
    ] {
        assert_eq!(classify_sentence_boundary('.', raw), None, "{raw}");
    }
    for c in ['。', '！', '？', '!', '?', '.', '\n'] {
        assert!(classify_sentence_boundary(c, " . ").is_some(), "{c}");
    }
}
