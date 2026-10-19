//! H4/H5/M1：真实 preflight 语义、回调零副作用与中文句号。
use super::*;

#[test]
fn nonzero_preflight_receipt_requires_separate_post_write_facts() {
    let mut c = commit("飞祥。", 7, 1);
    assert_eq!(c.receipt.cursor_anchor.utf16_offset, 7);
    assert_eq!(c.post_write.cursor_anchor.utf16_offset, 10);
    let original = c.receipt.clone();
    let mut ledger = ProducedSpanLedger::default();
    c.post_write.cursor_anchor.utf16_offset = 7;
    assert!(ledger.record_success(c.clone()).is_err());
    assert_eq!(ledger.span_count(), 0);
    c.post_write.cursor_anchor.utf16_offset = 10;
    c.post_write.document_anchor.document_id = digest(b"other");
    assert!(ledger.record_success(c.clone()).is_err());
    c.post_write.document_anchor = document("飞祥。", 2);
    assert_eq!(c.receipt, original, "绝不篡改 Engine/FFI preflight receipt");
    ledger.record_success(c).unwrap();
    let s = boundary(&mut ledger, &window("飞祥。", 7), 1);
    assert_eq!(s.utf16_range, Utf16Range { start: 7, end: 10 });
    assert_eq!(s.cursor_anchor.utf16_offset, 10);
}

#[test]
fn old_generation_callback_cannot_prevent_current_result() {
    let (mut ledger, s) = ready("飞祥。");
    let mut old = result(&s);
    old.correction_generation = 0;
    assert_eq!(
        ledger.validate_result(old, host(&s)),
        Err(LedgerError::StaleDropped)
    );
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Pending);
    assert_eq!(ledger.correction_generation_for(s.sentence_id), Some(1));
    let current = ledger
        .validate_result(result(&s), host(&s))
        .unwrap()
        .atomic_request();
    mark(&mut ledger, &current, &replaced(&current, 9)).unwrap();
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Applied);
}

#[test]
fn stale_and_duplicate_callbacks_preserve_first_authorization_until_confirmed() {
    let (mut ledger, s) = ready("飞祥。");
    let r = ledger
        .validate_result(result(&s), host(&s))
        .unwrap()
        .atomic_request();
    // 任一重复/旧回调不能消费第一份已验证请求。
    for field in 0..7 {
        let mut callback = result(&s);
        match field {
            0 => {}
            1 => callback.correction_generation += 1,
            2 => callback.session_id += 1,
            3 => callback.activation_id += 1,
            4 => callback.config_revision += 1,
            5 => callback.privacy_revision += 1,
            _ => callback.source_sentence_id += 1,
        }
        assert_eq!(
            ledger.validate_result(callback, host(&s)),
            Err(LedgerError::StaleDropped)
        );
        assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Pending);
        assert_eq!(ledger.correction_generation_for(s.sentence_id), Some(1));
    }
    let good = replaced(&r, 9);
    let mut stale_receipt = good.clone();
    stale_receipt.correction_generation += 1;
    assert!(mark(&mut ledger, &r, &stale_receipt).is_err());
    let first = mark(&mut ledger, &r, &good).unwrap();
    assert!(mark(&mut ledger, &r, &good).is_err());
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Applied);
    assert_eq!(
        ledger.correction_generation_for(s.sentence_id),
        Some(first.correction_generation)
    );
}

#[test]
fn duplicate_undo_confirm_does_not_destroy_valid_inverse_or_finalized_state() {
    let (mut ledger, s) = ready("飞祥。");
    let r = ledger
        .validate_result(result(&s), host(&s))
        .unwrap()
        .atomic_request();
    let applied = replaced(&r, 9);
    mark(&mut ledger, &r, &applied).unwrap();
    // 重复的 apply receipt 不是 undo receipt，更不能把 applied 变 invalid。
    assert!(ledger.confirm_undo(9, &applied).is_err());
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Applied);
    let mut post = host(&s);
    post.range_proof.expected_text = applied.new_text.clone();
    post.range_proof.expected_utf8_digest = applied.new_utf8_digest;
    post.range_proof.pre_write_document_anchor = applied.new_document_anchor.clone();
    post.range_proof.pre_write_cursor_anchor = applied.new_cursor_anchor.clone();
    let inverse = ledger.undo(9, &post).unwrap();
    assert!(ledger.confirm_undo(9, &applied).is_err());
    let receipt = replaced(&inverse, 9);
    ledger.confirm_undo(9, &receipt).unwrap();
    assert!(ledger.confirm_undo(9, &receipt).is_err());
    assert_eq!(ledger.status(s.sentence_id), L3TransactionState::Undone);
    assert_eq!(ledger.correction_generation_for(s.sentence_id), Some(1));
}

#[test]
fn chinese_period_ignores_ascii_internal_dot_context_and_keeps_actual_source() {
    for raw in [
        "3.14",
        "v1.2.3",
        "example.com",
        "host.local",
        "https://a.b/",
    ] {
        let text = format!("版本{raw}。");
        let mut ledger = ProducedSpanLedger::default();
        ledger.record_success(commit(&text, 7, 1)).unwrap();
        let w = window(&text, 7);
        let event = SentenceBoundary {
            boundary_id: 1,
            kind: SentenceBoundaryKind::Period,
            source: SentenceBoundarySource::CommittedCharacter('。'),
            commit_id: 1,
            session_id: 1,
            activation_id: 1,
            generation: 1,
            document_anchor: w.document_anchor.clone(),
            cursor_anchor: w.cursor_anchor.clone(),
            raw_ascii_context: raw.into(),
        };
        let mut forged = event.clone();
        forged.source = SentenceBoundarySource::CommittedCharacter('.');
        assert!(ledger.on_sentence_boundary(&forged, &w).is_none());
        assert!(ledger.on_sentence_boundary(&event, &w).is_some(), "{raw}");
    }
}
