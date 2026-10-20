use super::*;
use ai::l3_contract::*;
use ai::{AiRuntime, L3AutoEffect, L3AutoProviderMode, SchedulerEffect};
fn observation(seq: u64, text: &str, start: u64, readback: &str) -> ObservedSuccessfulCommit {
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
        post_write: window(readback, 0),
        enter_confirmation: false,
    }
}
fn enqueue(mode: L3AutoProviderMode) -> (AiRuntime, u64, ProducedSentence) {
    let mut r = AiRuntime::default();
    r.configure_l3_auto(admission(), mode);
    let effects = r
        .observe_l3_commit(observation(1, "飞祥。", 0, "飞祥。"), 10)
        .unwrap();
    let [SchedulerEffect::L3Auto(L3AutoEffect::Wake { request_id, .. })] = effects.as_slice()
    else {
        panic!("{effects:?}")
    };
    let id = *request_id;
    let s = r.produced_spans().sentence(2).unwrap().clone();
    (r, id, s)
}
fn response(s: &ProducedSentence) -> L3ProviderResponse {
    L3ProviderResponse {
        schema_version: 1,
        correction_kind: CorrectionKind::TypoOnly,
        expected_utf8_digest: s.expected_utf8_digest,
        replacement_text: "飞翔。".into(),
        edits: vec![LocalEdit {
            relative_utf16_start: 1,
            relative_utf16_end: 2,
            expected_text: "祥".into(),
            replacement_text: "翔".into(),
        }],
    }
}
#[test]
fn auto_same_scheduler_once_dispatch_cloud_budget_and_exact_validator_atomic_effect() {
    for (mode, due, deadline) in [
        (L3AutoProviderMode::Cloud, 310, 8310),
        (L3AutoProviderMode::Cloud, 310, 8310),
    ] {
        let (mut r, id, s) = enqueue(mode);
        assert!(r.fire_l3_auto(id, due - 1).is_empty());
        let effects = r.fire_l3_auto(id, due);
        let [
            SchedulerEffect::L3Auto(L3AutoEffect::Request {
                request_id,
                deadline_ms,
                request,
                ..
            }),
        ] = effects.as_slice()
        else {
            panic!()
        };
        assert_eq!((*request_id, *deadline_ms), (id, deadline));
        assert_eq!(request.expected_text, "飞祥。");
        // 只有 Cloud 模式能形成请求，且 scope 必须是冻结的 cloud wire scope。
        assert_eq!(mode, L3AutoProviderMode::Cloud);
        assert_eq!(request.provider_scope, L3ProviderScope::CloudAuto);
        assert!(r.fire_l3_auto(id, due).is_empty());
        let effects = r.deliver_l3_auto(id, response(&s), host(&s), due + 1);
        let [SchedulerEffect::L3Auto(L3AutoEffect::AtomicReplace { request, .. })] =
            effects.as_slice()
        else {
            panic!("{effects:?}")
        };
        assert_eq!(request.expected_text, "飞祥。");
        assert_eq!(request.replacement_text, "飞翔。");
        assert!(
            r.deliver_l3_auto(id, response(&s), host(&s), due + 2)
                .is_empty()
        );
        assert_eq!(
            r.produced_spans().status(s.sentence_id),
            L3TransactionState::Pending
        );
    }
}
#[test]
fn auto_late_wrong_id_before_dispatch_and_absolute_ranges_have_no_side_effects() {
    let (mut r, id, s) = enqueue(L3AutoProviderMode::Cloud);
    assert!(
        r.deliver_l3_auto(id, response(&s), host(&s), 300)
            .is_empty()
    );
    r.fire_l3_auto(id, 310);
    assert!(
        r.deliver_l3_auto(id + 1, response(&s), host(&s), 311)
            .is_empty()
    );
    let mut bad = response(&s);
    bad.edits[0].relative_utf16_start = 999;
    bad.edits[0].relative_utf16_end = 1000;
    assert!(r.deliver_l3_auto(id, bad, host(&s), 311).is_empty());
    let mut wrong = host(&s);
    wrong.range_proof.utf16_range.start += 1;
    assert!(r.deliver_l3_auto(id, response(&s), wrong, 311).is_empty());
    assert!(
        r.deliver_l3_auto(id, response(&s), host(&s), 8310)
            .is_empty()
    );
    assert_eq!(
        r.produced_spans().status(s.sentence_id),
        L3TransactionState::Pending
    );
    assert!(matches!(
        r.fire_l3_auto(id, 8310).as_slice(),
        [SchedulerEffect::L3Auto(L3AutoEffect::Cancel { .. })]
    ));
    assert!(
        r.deliver_l3_auto(id, response(&s), host(&s), 8311)
            .is_empty()
    );
    assert_eq!(
        r.produced_spans().status(s.sentence_id),
        L3TransactionState::Invalid
    );
}
#[test]
fn auto_all_admission_gates_fail_closed_and_revoke_cancels() {
    for field in 0..8 {
        let mut a = admission();
        match field {
            0 => a.ai_master_enabled = false,
            1 => a.l3_auto_enabled = false,
            2 => a.independent_consent = false,
            3 => a.provider_scope_matches = false,
            4 => a.safe_target = false,
            5 => a.privacy_allows_exact_text = false,
            6 => a.macos_atomic_ready = false,
            _ => a.ios_keyboard_v1 = true,
        };
        let mut r = AiRuntime::default();
        r.configure_l3_auto(a.clone(), L3AutoProviderMode::Cloud);
        assert!(
            r.observe_l3_commit(observation(1, "飞祥。", 0, "飞祥。"), 10)
                .unwrap()
                .is_empty()
        );
        let (mut r, id, s) = enqueue(L3AutoProviderMode::Cloud);
        r.fire_l3_auto(id, 310);
        assert!(matches!(
            r.configure_l3_auto(a, L3AutoProviderMode::Cloud).as_slice(),
            [SchedulerEffect::L3Auto(L3AutoEffect::Cancel { .. })]
        ));
        assert!(
            r.deliver_l3_auto(id, response(&s), host(&s), 311)
                .is_empty()
        );
    }
}
#[test]
fn auto_duplicate_boundary_lifecycle_invalidation_and_later_input_cannot_retarget() {
    let (mut r, id, s) = enqueue(L3AutoProviderMode::Cloud);
    assert!(
        r.observe_l3_commit(observation(1, "飞祥。", 0, "飞祥。"), 20)
            .is_err()
    );
    assert!(
        r.observe_l3_commit(observation(2, "新", 3, "飞祥。新"), 21)
            .unwrap()
            .is_empty()
    );
    r.fire_l3_auto(id, 310);
    let mut moved = host(&s);
    moved.range_proof.pre_write_cursor_anchor.utf16_offset = 1;
    assert!(r.deliver_l3_auto(id, response(&s), moved, 311).is_empty());
    let count = r.produced_spans().span_count();
    assert!(matches!(
        r.invalidate_l3_auto().as_slice(),
        [SchedulerEffect::L3Auto(L3AutoEffect::Cancel { .. })]
    ));
    assert!(
        r.deliver_l3_auto(id, response(&s), host(&s), 312)
            .is_empty()
    );
    assert_eq!(r.produced_spans().span_count(), count);
}

/// Local 模式没有 `LocalAuto` provider 契约：不得排程，也不得借用/伪造 Cloud scope。
#[test]
fn auto_local_mode_never_schedules_or_fabricates_cloud_scope() {
    let mut r = AiRuntime::default();
    assert!(
        r.configure_l3_auto(admission(), L3AutoProviderMode::Local)
            .is_empty()
    );
    let effects = r
        .observe_l3_commit(observation(1, "飞祥。", 0, "飞祥。"), 10)
        .unwrap();
    assert!(
        effects.is_empty(),
        "local 模式不得排程 auto L3 请求：{effects:?}"
    );
    // 句子仍进入 ledger（供显式路径使用），但没有任何 auto 请求/替换。
    let s = r.produced_spans().sentence(2).unwrap().clone();
    assert!(s.expected_text == "飞祥。");
    assert!(r.fire_l3_auto(1, 110).is_empty());
    assert!(r.fire_l3_auto(1, 310).is_empty());
    assert!(r.deliver_l3_auto(1, response(&s), host(&s), 311).is_empty());
    assert_eq!(
        r.produced_spans().status(s.sentence_id),
        L3TransactionState::Pending
    );
}
