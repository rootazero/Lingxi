use super::*;
fn observed(text: &str, start: u64, seq: u64, w: HostReadbackWindow) -> ObservedSuccessfulCommit {
    let range = Utf16Range {
        start,
        end: start + text.encode_utf16().count() as u64,
    };
    ObservedSuccessfulCommit {
        session_id: 1,
        activation_id: 1,
        generation: seq,
        commit_id: seq,
        commit_sequence: seq,
        source: CommitSource::L1,
        text: text.into(),
        committed_range: range,
        l1_range: range,
        association_range: None,
        post_write: w,
        enter_confirmation: false,
    }
}
#[test]
fn observed_l1_l2_punctuation_build_one_canonical_sentence_with_nonzero_utf16_start() {
    let mut l = ProducedSpanLedger::default();
    let a = observed("你", 4, 1, window("你", 4));
    assert!(l.record_observed_success(a).unwrap().is_none());
    let mut b = observed("好", 5, 2, window("你好", 4));
    b.source = CommitSource::L2Candidate;
    assert!(l.record_observed_success(b).unwrap().is_none());
    let c = observed("。", 6, 3, window("你好。", 4));
    let s = l.record_observed_success(c.clone()).unwrap().unwrap();
    assert_eq!(s.expected_text, "你好。");
    assert_eq!(s.utf16_range, Utf16Range { start: 4, end: 7 });
    assert_eq!(l.span_count(), 3);
    assert!(l.record_observed_success(c).is_err());
    assert_eq!(l.status(s.sentence_id), L3TransactionState::Pending);
    assert_eq!(l.span_count(), 3);
}
#[test]
fn observed_association_splits_components_and_enter_is_bound_to_success() {
    let mut l = ProducedSpanLedger::default();
    let mut c = observed("你好", 2, 1, window("你好", 2));
    c.source = CommitSource::Association;
    c.l1_range.end = 3;
    c.association_range = Some(Utf16Range { start: 3, end: 4 });
    c.enter_confirmation = true;
    let s = l.record_observed_success(c.clone()).unwrap().unwrap();
    assert_eq!(s.component_span_ids.len(), 2);
    assert_eq!(s.expected_text, "你好");
    assert!(l.record_observed_success(c).is_err());
    assert_eq!(l.span_count(), 2);
}
#[test]
fn observed_invalid_readback_has_no_mutation_and_no_fabricated_preflight() {
    for variant in 0..8 {
        let mut l = ProducedSpanLedger::default();
        let mut c = observed("你好。", 8, 1, window("你好。", 8));
        match variant {
            0 => c.post_write.window_text = "你坏。".into(),
            1 => c.post_write.window_utf8_digest = [0; 32],
            2 => c.post_write.cursor_anchor.utf16_offset -= 1,
            3 => c.post_write.cursor_anchor.selection_empty = false,
            4 => c.post_write.activation_id += 1,
            5 => c.l1_range.start += 1,
            6 => c.committed_range.start = 99,
            _ => c.association_range = Some(c.committed_range),
        }
        assert!(l.record_observed_success(c).is_err(), "variant {variant}");
        assert_eq!(l.span_count(), 0);
        assert!(
            l.record_observed_success(observed("你好。", 8, 1, window("你好。", 8)))
                .unwrap()
                .is_some()
        );
    }
}
#[test]
fn observed_actual_boundary_filter_invalidation_and_later_input_do_not_reopen_old_sentence() {
    for punctuation in ["。", "?", "!", "？", "！"] {
        let mut l = ProducedSpanLedger::default();
        let text = format!("你好{punctuation}");
        let s = l
            .record_observed_success(observed(&text, 0, 1, window(&text, 0)))
            .unwrap()
            .unwrap();
        assert!(
            l.record_observed_success(observed("好", 3, 2, window(&(text + "好"), 0)))
                .unwrap()
                .is_none()
        );
        assert_eq!(l.status(s.sentence_id), L3TransactionState::Pending);
        l.invalidate_all();
        assert_eq!(l.status(s.sentence_id), L3TransactionState::Invalid);
    }
    let mut l = ProducedSpanLedger::default();
    assert!(
        l.record_observed_success(observed("你好1.", 0, 1, window("你好1.", 0)))
            .unwrap()
            .is_none()
    );
}
