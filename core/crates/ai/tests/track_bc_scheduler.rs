//! T2 Scheduler 调度、物理回调时间及发布握手的 RED 合同测试。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiRuntime, ApplyDecision, CPreviewTarget, CancelKind, CandidateChangedRecord, CandidateKind,
    CloudPolicy, FullSnapshot, FullSpanAnchor, KeyMutationKind, PublicationMode, Reason,
    SchedulerEffect, TimerKind, TrackBCEffect, TrackBCEffectPayload, TrackBCEvent,
    TrackBCEventPayload, TrackBCIdentity, TrackBCKind, TrackBCPhysicalStatus,
    TrackBCProviderOutput, TrackBCProviderResult, TrackCandidate, Utf16Span,
};

fn identity() -> TrackBCIdentity {
    TrackBCIdentity {
        session_id: 1,
        generation: 1,
        request_id: 0,
        cohort_id: 0,
        client_token: 1,
        activation_token: 1,
        input_epoch: 1,
        composition_revision: 1,
        context_revision: 1,
        candidate_revision: 1,
        publication_revision: 1,
        anchor_revision: 1,
        frame_generation: 1,
        transaction_id: 0,
        apply_nonce: 0,
    }
}

fn event(id: TrackBCIdentity, now_ms: u64, payload: TrackBCEventPayload) -> TrackBCEvent {
    let event = TrackBCEvent {
        identity: id,
        now_ms,
        flags: 0,
        payload,
    };
    event.validate().expect("fixture is a valid domain event");
    event
}

fn setup(runtime: &mut AiRuntime) {
    let id = identity();
    runtime.process_track_bc(
        event(
            id,
            0,
            TrackBCEventPayload::Activate {
                activation_token: id.activation_token,
                client_token: id.client_token,
                session_id: id.session_id,
            },
        ),
        0,
    );
    runtime.process_track_bc(
        event(
            id,
            0,
            TrackBCEventPayload::ConfigChanged {
                config_revision: 1,
                provider_capability_revision: 1,
                local_enabled: true,
                continuation_enabled: true,
                cloud_policy: CloudPolicy::MockOnly,
            },
        ),
        0,
    );
}

fn effects(effects: Vec<SchedulerEffect>) -> Vec<TrackBCEffect> {
    effects
        .into_iter()
        .filter_map(|effect| match effect {
            SchedulerEffect::TrackBC(effect) => {
                effect.validate().expect("every emitted effect obeys T1");
                Some(effect)
            }
            _ => None,
        })
        .collect()
}

#[test]
fn awaiting_snapshot_some_after_debounce_timer_and_none_after_candidate_changed() {
    let mut runtime = AiRuntime::default();
    setup(&mut runtime);
    let id = TrackBCIdentity {
        generation: 2,
        input_epoch: 2,
        ..identity()
    };
    // 1) KeyInput → 登记 Debounce wake；cohort awake=false、started=false。
    //    awaiting snapshot 在 wake 之前必然为 None。
    let output = effects(runtime.process_track_bc(
        event(
            id,
            50,
            TrackBCEventPayload::KeyInput {
                key: KeyMutationKind::PhoneticMutation,
                metadata_generation: id.generation,
            },
        ),
        50,
    ));
    assert!(
        !output
            .iter()
            .any(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. })),
        "KeyInput 之后未到期时不应派发 rank"
    );
    assert_eq!(runtime.track_bc_awaiting_snapshot(), None);

    // 2) 到期 Debounce Timer：awake 变 true，仍未 started。
    let wake = output
        .into_iter()
        .find(|e| {
            matches!(
                e.payload,
                TrackBCEffectPayload::RankWake {
                    timer_kind: TimerKind::Debounce,
                    ..
                }
            )
        })
        .expect("必须登记 debounce");
    let (deadline, token) = match wake.payload {
        TrackBCEffectPayload::RankWake {
            deadline_ms,
            timer_token,
            ..
        } => (deadline_ms, timer_token),
        _ => unreachable!(),
    };
    let timer_event = event(
        wake.identity,
        deadline,
        TrackBCEventPayload::Timer {
            timer_kind: TimerKind::Debounce,
            deadline_ms: deadline,
            timer_token: token,
        },
    );
    let timer_effects = effects(runtime.process_track_bc(timer_event.clone(), deadline));
    // Timer 仅置 awake=true，不产生 effects。
    assert!(
        timer_effects.is_empty(),
        "Debounce Timer 仅置 awake，不派发 effect"
    );
    let awaiting = runtime
        .track_bc_awaiting_snapshot()
        .expect("Debounce 到期后 cohort 应处于 awake+!started 状态");
    assert_eq!(awaiting.cohort_id, wake.identity.cohort_id);
    assert_eq!(awaiting.session_id, wake.identity.session_id);
    assert_eq!(awaiting.client_token, wake.identity.client_token);
    assert_eq!(awaiting.activation_token, wake.identity.activation_token);

    // 3) CandidateChanged 后 started=true，awaiting 必须归 None。
    let output = effects(runtime.process_track_bc(
        event(
            awaiting,
            deadline + 1,
            TrackBCEventPayload::CandidateChanged(full_change()),
        ),
        deadline + 1,
    ));
    assert!(
        output
            .iter()
            .any(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
    );
    assert_eq!(runtime.track_bc_awaiting_snapshot(), None);
}

#[test]
fn production_wake_consumption_rearms_one_exact_short_follow_up() {
    let mut runtime = AiRuntime::default();
    setup(&mut runtime);
    let id = TrackBCIdentity {
        generation: 2,
        input_epoch: 2,
        ..identity()
    };
    let output = effects(runtime.process_track_bc(
        event(
            id,
            50,
            TrackBCEventPayload::KeyInput {
                key: KeyMutationKind::PhoneticMutation,
                metadata_generation: id.generation,
            },
        ),
        50,
    ));
    let wake = output
        .iter()
        .find(|effect| matches!(effect.payload, TrackBCEffectPayload::RankWake { .. }))
        .expect("input registers the initial wake")
        .clone();
    let (deadline, token) = match wake.payload {
        TrackBCEffectPayload::RankWake {
            deadline_ms,
            timer_token,
            ..
        } => (deadline_ms, timer_token),
        _ => unreachable!(),
    };
    let initial_timer = event(
        wake.identity,
        deadline,
        TrackBCEventPayload::Timer {
            timer_kind: TimerKind::Debounce,
            deadline_ms: deadline,
            timer_token: token,
        },
    );
    effects(runtime.process_track_bc(initial_timer, deadline));
    let awaiting = runtime
        .track_bc_awaiting_snapshot()
        .expect("initial timer exposes the production wake");
    let follow_up = effects(runtime.consume_track_bc_wake(awaiting, deadline, true));
    assert_eq!(runtime.track_bc_awaiting_snapshot(), None);
    let follow_up = follow_up
        .into_iter()
        .find(|effect| matches!(effect.payload, TrackBCEffectPayload::RankWake { .. }))
        .expect("short ineligible input arms one follow-up wake");
    let (follow_deadline, follow_token) = match follow_up.payload {
        TrackBCEffectPayload::RankWake {
            deadline_ms,
            timer_token,
            ..
        } => (deadline_ms, timer_token),
        _ => unreachable!(),
    };
    assert_eq!(follow_deadline, 550);
    assert_ne!(follow_token, token);

    let follow_timer = event(
        follow_up.identity,
        follow_deadline,
        TrackBCEventPayload::Timer {
            timer_kind: TimerKind::Debounce,
            deadline_ms: follow_deadline,
            timer_token: follow_token,
        },
    );
    assert!(effects(runtime.process_track_bc(follow_timer, follow_deadline)).is_empty());
    let follow_awaiting = runtime
        .track_bc_awaiting_snapshot()
        .expect("follow-up timer creates the fresh None-to-Some wake edge");
    assert_eq!(follow_awaiting.cohort_id, awaiting.cohort_id);
    assert!(
        runtime
            .consume_track_bc_wake(follow_awaiting, follow_deadline, false)
            .is_empty()
    );
    assert_eq!(runtime.track_bc_awaiting_snapshot(), None);
}

#[test]
fn unknown_result_is_stale_and_never_publishes_or_derives_a_request() {
    let mut runtime = AiRuntime::default();
    setup(&mut runtime);
    let stamp = TrackBCIdentity {
        request_id: 99,
        cohort_id: 99,
        ..identity()
    };
    let result = TrackBCProviderResult {
        identity: stamp,
        status: TrackBCPhysicalStatus::Success,
        kind: TrackBCKind::Rank,
        error_code: 0,
        payload_error_code: 0,
        flags: 0,
        proof: Vec::new(),
        output: Some(TrackBCProviderOutput::SuccessRank { order: vec![1] }),
    };
    result
        .validate()
        .expect("fixture is a valid provider envelope");
    let output = effects(runtime.deliver_track_bc(result.clone(), 100));
    assert_eq!(output.len(), 1);
    assert!(matches!(
        output[0].payload,
        TrackBCEffectPayload::StaleDropped { request_id: 99, .. }
    ));
    assert_eq!(effects(runtime.deliver_track_bc(result, 101)), output);
}

fn input_id() -> TrackBCIdentity {
    TrackBCIdentity {
        generation: 2,
        input_epoch: 2,
        ..identity()
    }
}

fn candidate(stable_id: u64, base_index: u32) -> TrackCandidate {
    TrackCandidate {
        stable_id,
        base_index,
        key_span: 2,
        kind: CandidateKind::Sentence,
        text: format!("词{stable_id}"),
    }
}

fn anchor() -> FullSpanAnchor {
    let candidate = candidate(1, 0);
    FullSpanAnchor {
        expected_commit: candidate.text.clone(),
        candidate,
        phonetic_len: 2,
        marked_range: Utf16Span {
            location: 0,
            length: 2,
        },
        expected_preedit: "ni".into(),
    }
}

fn snapshot() -> FullSnapshot {
    FullSnapshot {
        phonetic: "ni".into(),
        candidates: vec![candidate(1, 0), candidate(2, 1)],
        anchor: Some(anchor()),
    }
}

fn full_change() -> CandidateChangedRecord {
    CandidateChangedRecord {
        candidate_revision: 1,
        total_count: 2,
        snapshot: Some(snapshot()),
        anchor: Some(anchor()),
    }
}

fn send(
    runtime: &mut AiRuntime,
    id: TrackBCIdentity,
    now: u64,
    payload: TrackBCEventPayload,
) -> Vec<TrackBCEffect> {
    effects(runtime.process_track_bc(event(id, now, payload), now))
}

fn wake(runtime: &mut AiRuntime, now: u64) -> TrackBCEffect {
    let output = send(
        runtime,
        input_id(),
        now,
        TrackBCEventPayload::KeyInput {
            key: KeyMutationKind::PhoneticMutation,
            metadata_generation: 2,
        },
    );
    let wake = output
        .into_iter()
        .find(|e| {
            matches!(
                e.payload,
                TrackBCEffectPayload::RankWake {
                    timer_kind: TimerKind::Debounce,
                    ..
                }
            )
        })
        .expect("必须登记 debounce");
    match wake.payload {
        TrackBCEffectPayload::RankWake {
            deadline_ms,
            timer_token,
            ..
        } => {
            assert_eq!(deadline_ms, now + 100);
            assert_ne!(timer_token, 0);
            assert_ne!(wake.identity.cohort_id, 0);
        }
        _ => unreachable!(),
    }
    wake
}

// 故意不先 validate：过早 Timer 是待测 runtime 应拒绝的输入。
fn timer(runtime: &mut AiRuntime, wake: &TrackBCEffect, now: u64) -> Vec<TrackBCEffect> {
    let payload = match wake.payload {
        TrackBCEffectPayload::RankWake {
            timer_kind,
            deadline_ms,
            timer_token,
        } => TrackBCEventPayload::Timer {
            timer_kind,
            deadline_ms,
            timer_token,
        },
        _ => panic!("需要登记过的 timer effect"),
    };
    effects(runtime.process_track_bc(
        TrackBCEvent {
            identity: wake.identity,
            now_ms: now,
            flags: 0,
            payload,
        },
        now,
    ))
}

fn begin(runtime: &mut AiRuntime, change: CandidateChangedRecord, now: u64) -> Vec<TrackBCEffect> {
    setup(runtime);
    let wake = wake(runtime, 50);
    let output = timer(runtime, &wake, now);
    no_requests(&output);
    send(
        runtime,
        wake.identity,
        now,
        TrackBCEventPayload::CandidateChanged(change),
    )
}

fn rank_request(output: &[TrackBCEffect]) -> TrackBCEffect {
    let rank = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
        .expect("必须派发 rank")
        .clone();
    match &rank.payload {
        TrackBCEffectPayload::RankRequest {
            track,
            request_id,
            request,
        } => {
            assert_eq!(*track, 2);
            assert_eq!(*request_id, rank.identity.request_id);
            assert_ne!(*request_id, 0);
            assert_eq!(request.snapshot, snapshot());
            assert!(request.context.segments.is_empty());
        }
        _ => unreachable!(),
    }
    rank
}

fn continuation_request(output: &[TrackBCEffect]) -> TrackBCEffect {
    let cont = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::ContinuationRequest { .. }))
        .expect("必须派发 continuation")
        .clone();
    match &cont.payload {
        TrackBCEffectPayload::ContinuationRequest {
            track,
            request_id,
            request,
        } => {
            assert_eq!(*track, 2);
            assert_eq!(*request_id, cont.identity.request_id);
            assert_ne!(*request_id, 0);
            assert_ne!(cont.identity.anchor_revision, 0);
            assert_eq!(request.anchor, anchor());
            assert!(request.context.segments.is_empty());
        }
        _ => unreachable!(),
    }
    cont
}

fn no_requests(output: &[TrackBCEffect]) {
    assert!(
        !output.iter().any(|e| matches!(
            e.payload,
            TrackBCEffectPayload::RankRequest { .. }
                | TrackBCEffectPayload::ContinuationRequest { .. }
                | TrackBCEffectPayload::RewriteRequest { .. }
        )),
        "不允许派生 Provider 请求: {output:?}"
    );
}

fn no_publication(output: &[TrackBCEffect]) {
    assert!(
        !output.iter().any(|e| matches!(
            e.payload,
            TrackBCEffectPayload::RankPrepared { .. }
                | TrackBCEffectPayload::RankInstalled { .. }
                | TrackBCEffectPayload::ContinuationReady { .. }
                | TrackBCEffectPayload::RewriteResult { .. }
                | TrackBCEffectPayload::ApplyDecision { .. }
        )),
        "拒绝的结果不得发布: {output:?}"
    );
}

fn stale(output: &[TrackBCEffect], request_id: u64) {
    assert!(
        output.iter().any(|e| matches!(e.payload,
        TrackBCEffectPayload::StaleDropped { request_id: id, drop_reason, ref stale }
            if id == request_id && drop_reason.wire_value() == stale.reason.wire_value())),
        "必须明确拒绝 retained request {request_id}: {output:?}"
    );
    no_publication(output);
    no_requests(output);
}

fn result(
    id: TrackBCIdentity,
    kind: TrackBCKind,
    status: TrackBCPhysicalStatus,
    error_code: u64,
    output: Option<TrackBCProviderOutput>,
) -> TrackBCProviderResult {
    let result = TrackBCProviderResult {
        identity: id,
        kind,
        status,
        error_code,
        payload_error_code: error_code,
        flags: 0,
        proof: vec![],
        output,
    };
    result.validate().expect("合法物理结果");
    result
}

fn rank_ok(id: TrackBCIdentity) -> TrackBCProviderResult {
    result(
        id,
        TrackBCKind::Rank,
        TrackBCPhysicalStatus::Success,
        0,
        Some(TrackBCProviderOutput::SuccessRank { order: vec![1, 2] }),
    )
}

fn deadline(output: &[TrackBCEffect], kind: TimerKind, expected: u64) -> TrackBCEffect {
    let wake = output
        .iter()
        .find(|e| {
            matches!(e.payload,
        TrackBCEffectPayload::RankWake { timer_kind, .. } if timer_kind == kind)
        })
        .expect("请求必须登记 deadline")
        .clone();
    match wake.payload {
        TrackBCEffectPayload::RankWake {
            deadline_ms,
            timer_token,
            ..
        } => {
            assert_eq!(deadline_ms, expected);
            assert_ne!(timer_token, 0);
        }
        _ => unreachable!(),
    }
    wake
}

#[test]
fn timer_early_backward_unknown_and_duplicate_never_dispatch() {
    let mut runtime = AiRuntime::default();
    setup(&mut runtime);
    let registered = wake(&mut runtime, 50);
    for now in [49, 149] {
        let rejected = timer(&mut runtime, &registered, now);
        no_requests(&rejected);
        no_publication(&rejected);
    }
    let mut unknown = registered.clone();
    if let TrackBCEffectPayload::RankWake { timer_token, .. } = &mut unknown.payload {
        *timer_token += 999;
    }
    no_requests(&timer(&mut runtime, &unknown, 150));
    no_requests(&timer(&mut runtime, &registered, 150));
    let rank = send(
        &mut runtime,
        registered.identity,
        150,
        TrackBCEventPayload::CandidateChanged(full_change()),
    );
    rank_request(&rank);
    deadline(&rank, TimerKind::RankDeadline, 900);
    let repeated = timer(&mut runtime, &registered, 151);
    no_requests(&repeated);
    no_publication(&repeated);
}

#[test]
fn backward_deadline_timer_cannot_cancel_an_inflight_rank() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let timeout = deadline(&output, TimerKind::RankDeadline, 900);
    no_requests(&send(
        &mut runtime,
        input_id(),
        950,
        TrackBCEventPayload::SecureChanged { secure: false },
    ));
    let rejected = timer(&mut runtime, &timeout, 900);
    assert!(!rejected.iter().any(|e| matches!(e.payload,
        TrackBCEffectPayload::CancelRequest { request_id, .. } if request_id == rank.identity.request_id)));
    no_requests(&rejected);
    no_publication(&rejected);
}

#[test]
fn one_cohort_dispatches_at_most_one_rank_and_one_continuation() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let repeat = send(
        &mut runtime,
        rank.identity,
        151,
        TrackBCEventPayload::CandidateChanged(full_change()),
    );
    no_requests(&repeat);
    let failed = result(
        rank.identity,
        TrackBCKind::Rank,
        TrackBCPhysicalStatus::Failure,
        1,
        None,
    );
    let output = effects(runtime.deliver_track_bc(failed.clone(), 200));
    let cont = continuation_request(&output);
    assert_eq!(cont.identity.cohort_id, rank.identity.cohort_id);
    assert_ne!(cont.identity.request_id, rank.identity.request_id);
    stale(
        &effects(runtime.deliver_track_bc(failed, 201)),
        rank.identity.request_id,
    );
    no_requests(&send(
        &mut runtime,
        rank.identity,
        202,
        TrackBCEventPayload::CandidateChanged(full_change()),
    ));
}

#[test]
fn rank_prepared_install_and_publication_ack_gate_continuation() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let output = effects(runtime.deliver_track_bc(rank_ok(rank.identity), 200));
    no_requests(&output);
    let prepared = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankPrepared { .. }))
        .expect("成功必须先 prepared")
        .clone();
    let order = match &prepared.payload {
        TrackBCEffectPayload::RankPrepared {
            order_count,
            publication_revision,
            order,
        } => {
            assert_eq!(*order_count, 2);
            assert_eq!(*publication_revision, rank.identity.publication_revision);
            assert_eq!(order.ids, vec![1, 2]);
            assert_eq!(order.anchor, Some(anchor()));
            order.clone()
        }
        _ => unreachable!(),
    };
    assert_eq!(prepared.identity.request_id, rank.identity.request_id);
    let installed = send(
        &mut runtime,
        prepared.identity,
        201,
        TrackBCEventPayload::OrderInstall {
            order,
            prepared_request_id: prepared.identity.request_id,
            prepared_publication_revision: prepared.identity.publication_revision,
        },
    );
    no_requests(&installed);
    let installed = installed
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankInstalled { .. }))
        .expect("安装返回 receipt")
        .clone();
    match &installed.payload {
        TrackBCEffectPayload::RankInstalled {
            order_count,
            publication_revision,
            receipt,
        } => {
            assert_eq!(*order_count, 2);
            assert_eq!(
                *publication_revision,
                prepared.identity.publication_revision + 1
            );
            assert_eq!(receipt.prepared_request_id, prepared.identity.request_id);
            assert_eq!(receipt.publication_revision, *publication_revision);
            assert_eq!(
                receipt.frame_generation,
                installed.identity.frame_generation
            );
        }
        _ => unreachable!(),
    }
    assert_eq!(installed.identity.generation, prepared.identity.generation);
    assert_eq!(
        installed.identity.apply_nonce, 0,
        "install 不提前分配 nonce"
    );
    let ack = TrackBCEventPayload::OrderPublished {
        prepared_request_id: prepared.identity.request_id,
        publication_revision: installed.identity.publication_revision,
        frame_generation: installed.identity.frame_generation,
        geometry_revision: 1,
    };
    let mut wrong = installed.identity;
    wrong.request_id += 999;
    let bad_ack = TrackBCEventPayload::OrderPublished {
        prepared_request_id: wrong.request_id,
        publication_revision: installed.identity.publication_revision,
        frame_generation: installed.identity.frame_generation,
        geometry_revision: 1,
    };
    no_requests(&send(&mut runtime, wrong, 202, bad_ack));
    let output = send(&mut runtime, installed.identity, 203, ack.clone());
    let cont = continuation_request(&output);
    assert_eq!(cont.identity.cohort_id, rank.identity.cohort_id);
    assert_eq!(
        cont.identity.publication_revision,
        installed.identity.publication_revision
    );
    no_requests(&send(&mut runtime, installed.identity, 204, ack));
}

/// 带 Committed 前缀「前」的 anchor：expected_commit = 前缀 + 候选文本。
fn prefixed_anchor(candidate: TrackCandidate) -> FullSpanAnchor {
    FullSpanAnchor::from_committed_prefix(
        candidate,
        2,
        Utf16Span {
            location: 0,
            length: 3,
        },
        "前ni".into(),
        "前",
    )
    .expect("legal prefixed anchor")
}

fn prefixed_change(second_span: u32) -> CandidateChangedRecord {
    let second = TrackCandidate {
        key_span: second_span,
        ..candidate(2, 1)
    };
    let anchor = prefixed_anchor(candidate(1, 0));
    CandidateChangedRecord {
        candidate_revision: 1,
        total_count: 2,
        snapshot: Some(FullSnapshot {
            phonetic: "ni".into(),
            candidates: vec![candidate(1, 0), second],
            anchor: Some(anchor.clone()),
        }),
        anchor: Some(anchor),
    }
}

/// rank 改变首选：prepared order 的 anchor 必须换成新首选（同一 Committed 前缀），
/// 而不是把整次重排当 stale 丢弃。
fn prepare_reordered(runtime: &mut AiRuntime, change: CandidateChangedRecord) -> TrackBCEffect {
    let output = runtime_begin_rank(runtime, change);
    let rank = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
        .expect("rank dispatched")
        .clone();
    let reorder = result(
        rank.identity,
        TrackBCKind::Rank,
        TrackBCPhysicalStatus::Success,
        0,
        Some(TrackBCProviderOutput::SuccessRank { order: vec![2, 1] }),
    );
    let output = effects(runtime.deliver_track_bc(reorder, 200));
    output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankPrepared { .. }))
        .unwrap_or_else(|| panic!("改变首选的合法重排必须 prepared: {output:?}"))
        .clone()
}

fn runtime_begin_rank(
    runtime: &mut AiRuntime,
    change: CandidateChangedRecord,
) -> Vec<TrackBCEffect> {
    setup(runtime);
    let wake = wake(runtime, 50);
    timer(runtime, &wake, 150);
    send(
        runtime,
        wake.identity,
        150,
        TrackBCEventPayload::CandidateChanged(change),
    )
}

fn prepared_order(prepared: &TrackBCEffect) -> ai::CandidateOrder {
    match &prepared.payload {
        TrackBCEffectPayload::RankPrepared { order, .. } => order.clone(),
        _ => unreachable!(),
    }
}

#[test]
fn rank_changing_the_top_reanchors_on_the_new_first_candidate() {
    let mut runtime = AiRuntime::default();
    let prepared = prepare_reordered(&mut runtime, prefixed_change(2));
    let order = prepared_order(&prepared);
    assert_eq!(order.ids, vec![2, 1]);
    let expected = prefixed_anchor(candidate(2, 1));
    assert_eq!(order.anchor, Some(expected.clone()));
    assert_eq!(expected.expected_commit, "前词2", "保留同一 Committed 前缀");
    let installed = send(
        &mut runtime,
        prepared.identity,
        201,
        TrackBCEventPayload::OrderInstall {
            order,
            prepared_request_id: prepared.identity.request_id,
            prepared_publication_revision: prepared.identity.publication_revision,
        },
    );
    let installed = installed
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankInstalled { .. }))
        .expect("新首选的 order 可安装")
        .clone();
    let output = send(
        &mut runtime,
        installed.identity,
        202,
        TrackBCEventPayload::OrderPublished {
            prepared_request_id: prepared.identity.request_id,
            publication_revision: installed.identity.publication_revision,
            frame_generation: installed.identity.frame_generation,
            geometry_revision: 1,
        },
    );
    let anchors: Vec<_> = output
        .iter()
        .filter_map(|e| match &e.payload {
            TrackBCEffectPayload::ContinuationRequest { request, .. } => {
                Some(request.anchor.clone())
            }
            _ => None,
        })
        .collect();
    assert_eq!(
        anchors,
        vec![expected],
        "续写锚定已发布的新首选: {output:?}"
    );
}

#[test]
fn rank_with_partial_span_new_top_prepares_without_anchor() {
    let mut runtime = AiRuntime::default();
    let prepared = prepare_reordered(&mut runtime, prefixed_change(1));
    let order = prepared_order(&prepared);
    assert_eq!(order.ids, vec![2, 1]);
    assert_eq!(order.anchor, None, "新首选不覆盖全部按键时没有续写锚点");
}

#[test]
fn rank_failure_uses_published_l1_anchor_without_waiting_for_ack() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let output = effects(runtime.deliver_track_bc(
        result(
            rank.identity,
            TrackBCKind::Rank,
            TrackBCPhysicalStatus::Failure,
            1,
            None,
        ),
        200,
    ));
    let cont = continuation_request(&output);
    assert_eq!(
        cont.identity.publication_revision,
        rank.identity.publication_revision
    );
    assert!(!output.iter().any(|e| matches!(
        e.payload,
        TrackBCEffectPayload::RankPrepared { .. } | TrackBCEffectPayload::RankInstalled { .. }
    )));
    deadline(&output, TimerKind::ContDeadline, 950);
}

#[test]
fn snapshot_none_at_any_count_skips_rank_but_keeps_legal_anchor() {
    for count in [0, 1, 100, 512, 513, u32::MAX] {
        let mut runtime = AiRuntime::default();
        let output = begin(
            &mut runtime,
            CandidateChangedRecord::capacity_skip(count, Some(anchor())),
            150,
        );
        assert!(!output.iter().any(|e| matches!(
            e.payload,
            TrackBCEffectPayload::RankRequest { .. } | TrackBCEffectPayload::RankPrepared { .. }
        )));
        continuation_request(&output);
        deadline(&output, TimerKind::ContDeadline, 900);
    }
}

#[test]
fn hundred_candidates_with_1025_byte_non_anchor_skip_without_truncation() {
    let mut full = snapshot();
    full.candidates = (0..100)
        .map(|index| candidate(u64::from(index) + 1, index))
        .collect();
    full.candidates[99].text = "x".repeat(1025);
    let change = CandidateChangedRecord::from_wake(1, 100, full, Some(anchor()), 16_000, 32_000)
        .expect("正式全表容量跳过");
    assert_eq!(change.total_count, 100);
    assert_eq!(change.snapshot, None);
    assert_eq!(change.anchor, Some(anchor()));
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, change, 150);
    continuation_request(&output);
    assert!(
        !output
            .iter()
            .any(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
    );
}

#[test]
fn phonetic_or_encoded_input_overflow_skips_whole_rank_not_anchor() {
    for (phonetic, encoded_bytes) in [("n".repeat(4097), 100), ("ni".into(), 1_048_577)] {
        let mut full = snapshot();
        full.phonetic = phonetic;
        let change =
            CandidateChangedRecord::from_wake(1, 2, full, Some(anchor()), encoded_bytes, 1024)
                .expect("全表预算跳过");
        assert_eq!(change.snapshot, None);
        assert_eq!(change.total_count, 2);
        let mut runtime = AiRuntime::default();
        let output = begin(&mut runtime, change, 150);
        continuation_request(&output);
        assert!(
            !output
                .iter()
                .any(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
        );
    }
}

#[test]
fn invalid_anchor_is_none_and_never_dispatches_continuation() {
    let mut invalid = anchor();
    invalid.expected_commit = "x".repeat(4097);
    let change = CandidateChangedRecord::capacity_skip(100, Some(invalid));
    assert_eq!(change.anchor, None);
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, change, 150);
    no_requests(&output);
    no_publication(&output);
}

#[test]
fn legal_rank_without_anchor_still_prepares_order_but_not_continuation() {
    let mut change = full_change();
    change.anchor = None;
    change.snapshot.as_mut().unwrap().anchor = None;
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, change, 150);
    let rank = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
        .expect("anchor 无效不阻断 rank");
    if let TrackBCEffectPayload::RankRequest { request, .. } = &rank.payload {
        assert_eq!(request.snapshot.anchor, None);
        assert_eq!(request.snapshot.candidates.len(), 2);
    }
    let output = effects(runtime.deliver_track_bc(rank_ok(rank.identity), 200));
    assert!(output.iter().any(|e| matches!(&e.payload,
        TrackBCEffectPayload::RankPrepared { order_count: 2, order, .. }
            if order.ids == [1, 2] && order.anchor.is_none())));
    no_requests(&output);
}

#[test]
fn local_busy_is_terminal_and_does_not_derive_or_retry() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let busy = result(
        rank.identity,
        TrackBCKind::Rank,
        TrackBCPhysicalStatus::Failure,
        2,
        None,
    );
    let output = effects(runtime.deliver_track_bc(busy.clone(), 200));
    assert!(output.iter().any(|e| matches!(&e.payload,
        TrackBCEffectPayload::LocalBusy { slot: 1, request_id, busy }
            if *request_id == rank.identity.request_id && busy.reason == Reason::Busy)));
    no_requests(&output);
    no_publication(&output);
    stale(
        &effects(runtime.deliver_track_bc(busy, 201)),
        rank.identity.request_id,
    );
    no_requests(&send(
        &mut runtime,
        rank.identity,
        202,
        TrackBCEventPayload::CandidateChanged(full_change()),
    ));
}

#[test]
fn reset_and_deactivate_cancel_rank_and_reject_late_physical_return() {
    for payload in [
        TrackBCEventPayload::Reset {
            reason: Reason::Reset,
        },
        TrackBCEventPayload::Deactivate {
            activation_token: 1,
            reason: Reason::Deactivate,
        },
    ] {
        let mut runtime = AiRuntime::default();
        let output = begin(&mut runtime, full_change(), 150);
        let rank = rank_request(&output);
        let output = send(&mut runtime, input_id(), 200, payload);
        assert!(output.iter().any(|e| matches!(&e.payload,
            TrackBCEffectPayload::CancelRequest { request_id, cancel_kind, cancel }
                if *request_id == rank.identity.request_id && *cancel_kind == cancel.reason)));
        no_requests(&output);
        stale(
            &effects(runtime.deliver_track_bc(rank_ok(rank.identity), 201)),
            rank.identity.request_id,
        );
    }
}

#[test]
fn new_generation_cancels_old_cohort_and_rejects_old_return() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let new_id = TrackBCIdentity {
        generation: 3,
        input_epoch: 3,
        ..input_id()
    };
    let output = send(
        &mut runtime,
        new_id,
        200,
        TrackBCEventPayload::KeyInput {
            key: KeyMutationKind::PhoneticMutation,
            metadata_generation: 3,
        },
    );
    assert!(output.iter().any(|e| matches!(e.payload,
        TrackBCEffectPayload::CancelRequest { request_id, cancel_kind: CancelKind::Generation, .. }
            if request_id == rank.identity.request_id)));
    let new_wake = output
        .iter()
        .find(|e| {
            matches!(
                e.payload,
                TrackBCEffectPayload::RankWake {
                    timer_kind: TimerKind::Debounce,
                    deadline_ms: 300,
                    ..
                }
            )
        })
        .expect("新代际重新 debounce");
    assert_ne!(new_wake.identity.cohort_id, rank.identity.cohort_id);
    stale(
        &effects(runtime.deliver_track_bc(rank_ok(rank.identity), 201)),
        rank.identity.request_id,
    );
}

#[test]
fn result_before_timer_uses_physical_now_and_accepts_only_before_750ms() {
    for now in [899, 900, 901] {
        let mut runtime = AiRuntime::default();
        let output = begin(&mut runtime, full_change(), 150);
        let rank = rank_request(&output);
        deadline(&output, TimerKind::RankDeadline, 900);
        let output = effects(runtime.deliver_track_bc(rank_ok(rank.identity), now));
        if now < 900 {
            assert!(output.iter().any(|e| matches!(&e.payload,
                TrackBCEffectPayload::RankPrepared { order_count: 2, order, .. } if order.ids == [1, 2])));
            no_requests(&output);
        } else {
            no_publication(&output);
            assert!(
                !output
                    .iter()
                    .any(|e| matches!(e.payload, TrackBCEffectPayload::RankRequest { .. }))
            );
        }
    }
}

#[test]
fn delayed_timer_cannot_publish_rank_past_1600ms_cohort_cap() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 1000);
    let rank = rank_request(&output);
    deadline(&output, TimerKind::RankDeadline, 1650);
    let output = effects(runtime.deliver_track_bc(rank_ok(rank.identity), 1651));
    no_publication(&output);
    no_requests(&output);
}

#[test]
fn continuation_deadline_is_clamped_to_cohort_and_physical_now() {
    for now in [1649, 1650, 1651] {
        let mut runtime = AiRuntime::default();
        let output = begin(&mut runtime, full_change(), 1000);
        let rank = rank_request(&output);
        let failed = result(
            rank.identity,
            TrackBCKind::Rank,
            TrackBCPhysicalStatus::Failure,
            1,
            None,
        );
        let output = effects(runtime.deliver_track_bc(failed, 1200));
        let cont = continuation_request(&output);
        deadline(&output, TimerKind::ContDeadline, 1650);
        let output = effects(runtime.deliver_track_bc(
            result(
                cont.identity,
                TrackBCKind::Continuation,
                TrackBCPhysicalStatus::Success,
                0,
                Some(TrackBCProviderOutput::SuccessContinuation {
                    suffix: "继续".into(),
                }),
            ),
            now,
        ));
        if now < 1650 {
            assert!(output.iter().any(|e| matches!(&e.payload,
                TrackBCEffectPayload::ContinuationReady { text_bytes: 6, anchor_revision, continuation }
                    if *anchor_revision == cont.identity.anchor_revision
                    && continuation.suffix == "继续" && continuation.continuation_nonce != 0)));
        } else {
            no_publication(&output);
        }
        no_requests(&output);
    }
}

#[test]
fn continuation_past_750ms_request_deadline_is_rejected_without_timer() {
    let mut runtime = AiRuntime::default();
    let output = begin(
        &mut runtime,
        CandidateChangedRecord::capacity_skip(513, Some(anchor())),
        150,
    );
    let cont = continuation_request(&output);
    deadline(&output, TimerKind::ContDeadline, 900);
    let output = effects(runtime.deliver_track_bc(
        result(
            cont.identity,
            TrackBCKind::Continuation,
            TrackBCPhysicalStatus::Success,
            0,
            Some(TrackBCProviderOutput::SuccessContinuation {
                suffix: "继续".into(),
            }),
        ),
        901,
    ));
    no_publication(&output);
    no_requests(&output);
}

#[test]
fn expired_rank_timer_cancels_and_late_return_is_stale() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let timeout = deadline(&output, TimerKind::RankDeadline, 900);
    let output = timer(&mut runtime, &timeout, 900);
    assert!(output.iter().any(|e| matches!(e.payload,
        TrackBCEffectPayload::CancelRequest { request_id, cancel_kind: CancelKind::Deadline, .. }
            if request_id == rank.identity.request_id)));
    no_publication(&output);
    let repeated = timer(&mut runtime, &timeout, 901);
    no_requests(&repeated);
    no_publication(&repeated);
    stale(
        &effects(runtime.deliver_track_bc(rank_ok(rank.identity), 902)),
        rank.identity.request_id,
    );
}

#[test]
fn duplicate_and_cancelled_registered_results_are_stale() {
    for cancel in [false, true] {
        let mut runtime = AiRuntime::default();
        let output = begin(&mut runtime, full_change(), 150);
        let rank = rank_request(&output);
        if cancel {
            let output = send(
                &mut runtime,
                rank.identity,
                200,
                TrackBCEventPayload::Cancel {
                    request_id: rank.identity.request_id,
                    cancel_kind: CancelKind::User,
                },
            );
            assert!(output.iter().any(|e| matches!(e.payload,
                TrackBCEffectPayload::CancelRequest { request_id, cancel_kind: CancelKind::User, .. }
                    if request_id == rank.identity.request_id)));
            stale(
                &effects(runtime.deliver_track_bc(
                    result(
                        rank.identity,
                        TrackBCKind::Rank,
                        TrackBCPhysicalStatus::Cancelled,
                        6,
                        None,
                    ),
                    201,
                )),
                rank.identity.request_id,
            );
        } else {
            let output = effects(runtime.deliver_track_bc(rank_ok(rank.identity), 200));
            assert!(output.iter().any(|e| matches!(
                e.payload,
                TrackBCEffectPayload::RankPrepared { order_count: 2, .. }
            )));
        }
        stale(
            &effects(runtime.deliver_track_bc(rank_ok(rank.identity), 202)),
            rank.identity.request_id,
        );
    }
}

#[test]
fn continuation_success_allocates_nonce_and_accept_consumes_exactly_once() {
    let mut runtime = AiRuntime::default();
    let output = begin(
        &mut runtime,
        CandidateChangedRecord::capacity_skip(513, Some(anchor())),
        150,
    );
    let cont = continuation_request(&output);
    assert_eq!(cont.identity.apply_nonce, 0);
    let success = result(
        cont.identity,
        TrackBCKind::Continuation,
        TrackBCPhysicalStatus::Success,
        0,
        Some(TrackBCProviderOutput::SuccessContinuation {
            suffix: "继续".into(),
        }),
    );
    let output = effects(runtime.deliver_track_bc(success.clone(), 200));
    let ready = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::ContinuationReady { .. }))
        .expect("校验后生成 nonce")
        .clone();
    let nonce = match &ready.payload {
        TrackBCEffectPayload::ContinuationReady {
            text_bytes,
            anchor_revision,
            continuation,
        } => {
            assert_eq!(*text_bytes, 6);
            assert_eq!(*anchor_revision, cont.identity.anchor_revision);
            assert_eq!(continuation.anchor, anchor());
            assert_eq!(continuation.suffix, "继续");
            assert_ne!(continuation.continuation_nonce, 0);
            assert_eq!(ready.identity.apply_nonce, continuation.continuation_nonce);
            continuation.continuation_nonce
        }
        _ => unreachable!(),
    };
    stale(
        &effects(runtime.deliver_track_bc(success, 201)),
        cont.identity.request_id,
    );
    let accept = TrackBCEventPayload::ContinuationAccept {
        continuation_nonce: nonce,
        anchor: anchor(),
        suffix: "继续".into(),
    };
    let output = send(&mut runtime, ready.identity, 202, accept.clone());
    assert!(output.iter().any(|e| matches!(&e.payload,
        TrackBCEffectPayload::ApplyDecision {
            publication_mode: PublicationMode::Continuation, consumed_nonce,
            payload: ApplyDecision::Continuation(apply),
        } if *consumed_nonce == nonce && apply.continuation_nonce == nonce
            && apply.anchor == anchor() && apply.suffix == "继续")));
    let repeated = send(&mut runtime, ready.identity, 203, accept);
    no_publication(&repeated);
    no_requests(&repeated);
}

#[test]
fn rewrite_confirmation_preempts_b_and_starts_30000ms_deadline() {
    let mut runtime = AiRuntime::default();
    let output = begin(&mut runtime, full_change(), 150);
    let rank = rank_request(&output);
    let target = CPreviewTarget {
        original: "原文".into(),
        redacted: "原文".into(),
        selected_range: Utf16Span {
            location: 0,
            length: 2,
        },
        proof: None,
        config_revision: 1,
        confirm_nonce: 0,
    };
    let output = send(
        &mut runtime,
        input_id(),
        200,
        TrackBCEventPayload::RewritePreview { target },
    );
    let cancelled_at_preview = output.iter().any(|e| {
        matches!(&e.payload,
        TrackBCEffectPayload::CancelRequest { request_id, cancel_kind, cancel }
            if *request_id == rank.identity.request_id && *cancel_kind == cancel.reason)
    });
    let preview = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RewritePreview { .. }))
        .expect("必须先显式预览")
        .clone();
    let (transaction_id, confirm_nonce) = match &preview.payload {
        TrackBCEffectPayload::RewritePreview {
            transaction_id,
            target,
        } => {
            assert_ne!(*transaction_id, 0);
            assert_ne!(target.confirm_nonce, 0);
            assert_eq!(target.redacted, "原文");
            assert_eq!(*transaction_id, preview.identity.transaction_id);
            (*transaction_id, target.confirm_nonce)
        }
        _ => unreachable!(),
    };
    let output = send(
        &mut runtime,
        preview.identity,
        300,
        TrackBCEventPayload::RewriteConfirm {
            transaction_id,
            confirm_nonce,
            confirmed_redacted: "原文".into(),
            config_revision: 1,
        },
    );
    let rewrite = output
        .iter()
        .find(|e| matches!(e.payload, TrackBCEffectPayload::RewriteRequest { .. }))
        .expect("C 优先派发");
    match &rewrite.payload {
        TrackBCEffectPayload::RewriteRequest {
            transaction_id: sent_id,
            send,
        } => {
            assert_eq!(*sent_id, transaction_id);
            assert_eq!(send.redacted, "原文");
            assert_eq!(send.config_revision, 1);
            assert_ne!(rewrite.identity.request_id, 0);
            assert_eq!(rewrite.identity.cohort_id, 0);
        }
        _ => unreachable!(),
    }
    assert!(
        cancelled_at_preview
            || output.iter().any(|e| matches!(&e.payload,
        TrackBCEffectPayload::CancelRequest { request_id, cancel_kind, cancel }
            if *request_id == rank.identity.request_id && *cancel_kind == cancel.reason)),
        "C 进入调度前必须取消 B"
    );
    deadline(&output, TimerKind::CDeadline, 30_300);
    assert!(!output.iter().any(|e| matches!(
        e.payload,
        TrackBCEffectPayload::RankRequest { .. } | TrackBCEffectPayload::ContinuationRequest { .. }
    )));
    stale(
        &effects(runtime.deliver_track_bc(rank_ok(rank.identity), 301)),
        rank.identity.request_id,
    );
}

fn rewrite_target(mode: ai::RewriteApplyMode) -> CPreviewTarget {
    let selected_range = Utf16Span {
        location: 0,
        length: 2,
    };
    CPreviewTarget {
        original: "原文".into(),
        redacted: "原文".into(),
        selected_range,
        proof: (mode == ai::RewriteApplyMode::OwnedApply).then(|| ai::CommitProof {
            segment_id: 1,
            source: ai::ProofSource::OwnCommit,
            range: selected_range,
            original: "原文".into(),
            expected_replacement_range: selected_range,
        }),
        config_revision: 1,
        confirm_nonce: 0,
    }
}

fn rewrite_result(runtime: &mut AiRuntime, mode: ai::RewriteApplyMode) -> TrackBCEffect {
    setup(runtime);
    let output = send(
        runtime,
        identity(),
        200,
        TrackBCEventPayload::RewritePreview {
            target: rewrite_target(mode),
        },
    );
    let preview = output
        .iter()
        .find_map(|effect| match &effect.payload {
            TrackBCEffectPayload::RewritePreview { target, .. } => {
                Some((effect.identity, target.confirm_nonce))
            }
            _ => None,
        })
        .expect("必须先显式预览");
    let output = send(
        runtime,
        preview.0,
        300,
        TrackBCEventPayload::RewriteConfirm {
            transaction_id: preview.0.transaction_id,
            confirm_nonce: preview.1,
            confirmed_redacted: "原文".into(),
            config_revision: 1,
        },
    );
    let request = output
        .iter()
        .find(|effect| matches!(effect.payload, TrackBCEffectPayload::RewriteRequest { .. }))
        .expect("确认后派发 C 请求");
    let output = effects(runtime.deliver_track_bc(
        result(
            request.identity,
            TrackBCKind::Rewrite,
            TrackBCPhysicalStatus::Success,
            0,
            Some(TrackBCProviderOutput::SuccessRewrite {
                result: "改写".into(),
            }),
        ),
        400,
    ));
    output
        .into_iter()
        .find(|effect| {
            matches!(
                &effect.payload, TrackBCEffectPayload::RewriteResult { preview, .. }
                    if preview.apply_mode == mode
            )
        })
        .expect("物理结果产生对应模式的预览")
}

fn rewrite_apply(ready: &TrackBCEffect, intent: ai::OrderIntent) -> TrackBCEventPayload {
    let TrackBCEffectPayload::RewriteResult { preview, .. } = &ready.payload else {
        panic!("必须是改写结果预览");
    };
    TrackBCEventPayload::RewriteApply {
        transaction_id: ready.identity.transaction_id,
        apply_nonce: ready.identity.apply_nonce,
        result_revision: preview.result_revision,
        intent,
    }
}

fn assert_rewrite_permit(
    output: &[TrackBCEffect],
    ready: &TrackBCEffect,
    preview_mode: ai::RewriteApplyMode,
    permit_mode: ai::RewriteApplyMode,
) {
    assert_eq!(output.len(), 1);
    assert_eq!(output[0].identity, ready.identity);
    let TrackBCEffectPayload::RewriteResult { preview, .. } = &ready.payload else {
        panic!("必须是改写结果预览");
    };
    let TrackBCEffectPayload::ApplyDecision {
        publication_mode: PublicationMode::Rewrite,
        consumed_nonce,
        payload: ApplyDecision::Rewrite(permit),
    } = &output[0].payload
    else {
        panic!("必须签发改写许可");
    };
    assert_ne!(*consumed_nonce, 0);
    assert_eq!(*consumed_nonce, ready.identity.apply_nonce);
    assert_eq!(permit.apply_nonce, *consumed_nonce);
    assert_eq!(permit.result_revision, preview.result_revision);
    assert_eq!(permit.result, "改写");
    assert_eq!(
        permit.selected_range,
        rewrite_target(preview_mode).selected_range
    );
    assert_eq!(permit.proof, rewrite_target(preview_mode).proof);
    assert_eq!(permit.apply_mode, permit_mode);
}

#[test]
fn rewrite_apply_owned_preview_preserves_owned_apply_and_consumes_nonce() {
    let mut runtime = AiRuntime::default();
    let mode = ai::RewriteApplyMode::OwnedApply;
    let ready = rewrite_result(&mut runtime, mode);
    let apply = rewrite_apply(&ready, ai::OrderIntent::Apply);
    let output = send(&mut runtime, ready.identity, 401, apply.clone());
    assert_rewrite_permit(&output, &ready, mode, mode);
    let repeated = send(&mut runtime, ready.identity, 402, apply);
    assert!(repeated.is_empty(), "上屏许可只能签发一次");
}

#[test]
fn rewrite_apply_copy_only_preview_rejects_and_consumes_nonce() {
    let mut runtime = AiRuntime::default();
    let ready = rewrite_result(&mut runtime, ai::RewriteApplyMode::CopyOnly);
    let output = send(
        &mut runtime,
        ready.identity,
        401,
        rewrite_apply(&ready, ai::OrderIntent::Apply),
    );
    no_publication(&output);
    no_requests(&output);
    assert!(output.is_empty(), "CopyOnly 预览不得签发文档上屏许可");
    for (now, intent) in [(402, ai::OrderIntent::Copy), (403, ai::OrderIntent::Apply)] {
        let repeated = send(
            &mut runtime,
            ready.identity,
            now,
            rewrite_apply(&ready, intent),
        );
        assert!(repeated.is_empty(), "拒绝后 nonce 已消费，不得换意图重试");
    }
}

#[test]
fn rewrite_copy_forces_copy_only_for_both_preview_modes_and_consumes_nonce() {
    for mode in [
        ai::RewriteApplyMode::OwnedApply,
        ai::RewriteApplyMode::CopyOnly,
    ] {
        let mut runtime = AiRuntime::default();
        let ready = rewrite_result(&mut runtime, mode);
        let copy = rewrite_apply(&ready, ai::OrderIntent::Copy);
        let output = send(&mut runtime, ready.identity, 401, copy.clone());
        assert_rewrite_permit(&output, &ready, mode, ai::RewriteApplyMode::CopyOnly);
        let repeated = send(&mut runtime, ready.identity, 402, copy);
        assert!(repeated.is_empty(), "复制许可只能签发一次");
        let apply = send(
            &mut runtime,
            ready.identity,
            403,
            rewrite_apply(&ready, ai::OrderIntent::Apply),
        );
        assert!(apply.is_empty(), "复制之后不得再以同一 nonce 上屏");
    }
}
