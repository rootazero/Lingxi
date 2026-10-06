#![allow(clippy::unwrap_used, clippy::expect_used)]

//! Task 3：候选重排接入 Provider / Registry / Scheduler / Runtime。
//!
//! 只走 `ai::...` 根路径导出，验证：
//! 1. 调度候选只产生 `WakeAt`，不立即发 request。
//! 2. 新快照取消旧槽位，同一时刻最多一个候选 request。
//! 3. 只有匹配快照的排列生成 `CandidateReordered`。
//! 4. 四项身份任一不匹配均零副作用。
//! 5. 失败 / 超时 / 隐私收紧不产生替代候选。
//! 6. 键盘 Track A 永不产生 Provider request。

use ai::{
    AiRuntime, CandidateDeliveryOutcome, CandidateDigest, CandidateId, CandidateItem,
    CandidateKind, CandidateReorder, CandidateSnapshot, CompositionRevision, ContextBuffer,
    ContextRevision, DeliveryOutcome, FailureCode, Generation, Intent, PrivacyContext,
    ProviderOperation, ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus,
    ProviderUsage, RequestId, SchedulerConfig, SchedulerEffect, SessionId, Source,
};

fn item(id: u64, text: &str, base_rank: u16) -> CandidateItem {
    CandidateItem::new(
        CandidateId::new(id),
        text.to_owned(),
        2,
        CandidateKind::Word,
        base_rank,
    )
}

fn snapshot_at(
    generation: Generation,
    composition_revision: CompositionRevision,
    context_revision: ContextRevision,
) -> CandidateSnapshot {
    CandidateSnapshot::new(
        generation,
        composition_revision,
        context_revision,
        "ni".to_owned(),
        vec![item(10, "你好", 0), item(20, "尼", 1), item(30, "拟", 2)],
    )
    .expect("valid snapshot")
}

fn snapshot() -> CandidateSnapshot {
    snapshot_at(
        Generation::new(1),
        CompositionRevision::new(7),
        ContextRevision::new(3),
    )
}

fn context() -> ai::ContextWindow {
    ContextBuffer::new(SessionId::new(0)).snapshot()
}

#[allow(clippy::too_many_arguments)]
fn reorder(
    ids: Vec<u64>,
    generation: Generation,
    composition_revision: CompositionRevision,
    context_revision: ContextRevision,
    digest: CandidateDigest,
) -> CandidateReorder {
    CandidateReorder::new(
        RequestId::new(42),
        generation,
        composition_revision,
        context_revision,
        digest,
        ids.into_iter().map(CandidateId::new).collect(),
        None,
    )
}

fn matching_reorder(snapshot: &CandidateSnapshot, ids: Vec<u64>) -> CandidateReorder {
    reorder(
        ids,
        snapshot.generation(),
        snapshot.composition_revision(),
        snapshot.context_revision(),
        snapshot.digest(),
    )
}

fn wake(effects: &[SchedulerEffect]) -> (Generation, u64) {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("effects must contain WakeAt")
}

fn issued_request(effects: &[SchedulerEffect]) -> &ProviderRequest {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("effects must contain ProviderRequest")
}

fn has_request(effects: &[SchedulerEffect]) -> bool {
    effects
        .iter()
        .any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(_)))
}

fn active_candidate_requests(runtime: &AiRuntime) -> usize {
    runtime
        .active_requests()
        .filter(|request| matches!(request.operation(), ProviderOperation::CandidateRanking(_)))
        .count()
}

fn has_candidate_reordered(effects: &[SchedulerEffect]) -> bool {
    effects
        .iter()
        .any(|effect| matches!(effect, SchedulerEffect::CandidateReordered { .. }))
}

fn issue_candidate(runtime: &mut AiRuntime, snapshot: CandidateSnapshot) -> ProviderRequest {
    let effects = runtime.schedule_candidate_ranking(snapshot, context(), 0);
    let (generation, deadline_ms) = wake(&effects);
    issued_request(&runtime.timer_fired(generation, deadline_ms)).clone()
}

fn deliver_success(
    runtime: &mut AiRuntime,
    request: &ProviderRequest,
    output: ProviderOutput,
) -> ai::Delivery {
    runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            ProviderStatus::Succeeded,
            Some(output),
            ProviderUsage::default(),
        ))
        .expect("candidate result must deliver")
}

#[test]
fn candidate_ranking_is_debounced_and_emits_wake() {
    let config = SchedulerConfig::default();
    let mut runtime = AiRuntime::new(config);
    let effects = runtime.schedule_candidate_ranking(snapshot(), context(), 1_000);

    assert!(
        !has_request(&effects),
        "scheduling must not issue a request immediately"
    );
    let (generation, deadline_ms) = wake(&effects);
    assert_eq!(deadline_ms, 1_000 + config.track_b_debounce_ms());
    assert_eq!(
        active_candidate_requests(&runtime),
        0,
        "no request may exist before the timer fires"
    );

    let early = runtime.timer_fired(generation, deadline_ms - 1);
    assert!(
        !has_request(&early),
        "an early timer must not issue a request"
    );

    let on_time = runtime.timer_fired(generation, deadline_ms);
    assert!(
        has_request(&on_time),
        "the deadline timer issues the request"
    );
    assert!(matches!(
        issued_request(&on_time).operation(),
        ProviderOperation::CandidateRanking(_)
    ));
}

#[test]
fn candidate_ranking_emits_one_latest_request() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let first = snapshot_at(
        Generation::new(1),
        CompositionRevision::new(7),
        ContextRevision::new(3),
    );
    let first_request = issue_candidate(&mut runtime, first);
    assert_eq!(active_candidate_requests(&runtime), 1);

    // A newer snapshot replaces the pending candidate request.
    let second = snapshot_at(
        Generation::new(1),
        CompositionRevision::new(8),
        ContextRevision::new(4),
    );
    let effects = runtime.schedule_candidate_ranking(second, context(), 500);
    assert!(
        effects.iter().any(|effect| matches!(
            effect,
            SchedulerEffect::Cancel { request_id, .. } if *request_id == first_request.request_id()
        )),
        "a newer snapshot cancels the previous candidate request"
    );
    assert_eq!(
        active_candidate_requests(&runtime),
        0,
        "the superseded request must be released"
    );

    let (generation, deadline_ms) = wake(&effects);
    let second_request = issued_request(&runtime.timer_fired(generation, deadline_ms)).clone();
    assert_ne!(second_request.request_id(), first_request.request_id());
    assert_eq!(active_candidate_requests(&runtime), 1);
    assert!(matches!(
        second_request.operation(),
        ProviderOperation::CandidateRanking(_)
    ));
}

#[test]
fn candidate_ranking_applies_only_matching_snapshot() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let snapshot = snapshot();
    let request = issue_candidate(&mut runtime, snapshot.clone());

    let delivery = deliver_success(
        &mut runtime,
        &request,
        ProviderOutput::CandidateReorder(matching_reorder(&snapshot, vec![30, 10, 20])),
    );
    assert_eq!(
        delivery.outcome,
        DeliveryOutcome::Candidate(CandidateDeliveryOutcome::Applied),
        "a matching candidate reorder must apply on the candidate channel"
    );
    assert!(
        !matches!(delivery.outcome, DeliveryOutcome::Voice(_)),
        "candidate delivery must never carry a Voice outcome"
    );

    let reordered = delivery
        .effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::CandidateReordered {
                generation,
                composition_revision,
                context_revision,
                ordered_indices,
            } => Some((
                *generation,
                *composition_revision,
                *context_revision,
                ordered_indices.clone(),
            )),
            _ => None,
        })
        .expect("a matching snapshot must produce CandidateReordered");
    assert_eq!(reordered.0, Generation::new(1));
    assert_eq!(reordered.1, CompositionRevision::new(7));
    assert_eq!(reordered.2, ContextRevision::new(3));
    assert_eq!(reordered.3, vec![2, 0, 1]);
}

#[test]
fn candidate_ranking_drops_stale_revision_and_digest() {
    let base = snapshot();
    let stale_cases = [
        reorder(
            vec![10, 20, 30],
            Generation::new(999),
            base.composition_revision(),
            base.context_revision(),
            base.digest(),
        ),
        reorder(
            vec![10, 20, 30],
            base.generation(),
            CompositionRevision::new(999),
            base.context_revision(),
            base.digest(),
        ),
        reorder(
            vec![10, 20, 30],
            base.generation(),
            base.composition_revision(),
            ContextRevision::new(999),
            base.digest(),
        ),
        reorder(
            vec![10, 20, 30],
            base.generation(),
            base.composition_revision(),
            base.context_revision(),
            CandidateDigest::new(999),
        ),
    ];

    for stale in stale_cases {
        let mut runtime = AiRuntime::new(SchedulerConfig::default());
        let request = issue_candidate(&mut runtime, base.clone());
        let delivery = deliver_success(
            &mut runtime,
            &request,
            ProviderOutput::CandidateReorder(stale),
        );
        assert!(
            !has_candidate_reordered(&delivery.effects),
            "any stale identity must not reorder candidates"
        );
    }
}

#[test]
fn candidate_ranking_failure_keeps_l1_order() {
    let base = snapshot();

    // Failed status.
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue_candidate(&mut runtime, base.clone());
    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            ProviderStatus::Failed(FailureCode::new("model_error")),
            None,
            ProviderUsage::default(),
        ))
        .unwrap();
    assert!(!has_candidate_reordered(&delivery.effects));
    assert_eq!(
        delivery.outcome,
        DeliveryOutcome::Candidate(CandidateDeliveryOutcome::ProviderFailed)
    );
    assert!(!matches!(delivery.outcome, DeliveryOutcome::Voice(_)));

    // Timeout.
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let request = issue_candidate(&mut runtime, base.clone());
    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            ProviderStatus::TimedOut,
            None,
            ProviderUsage::default(),
        ))
        .unwrap();
    assert!(!has_candidate_reordered(&delivery.effects));
    assert_eq!(
        delivery.outcome,
        DeliveryOutcome::Candidate(CandidateDeliveryOutcome::ProviderTimedOut)
    );
    assert!(!matches!(delivery.outcome, DeliveryOutcome::Voice(_)));

    // Privacy tightening must never fabricate a candidate replacement.
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let _ = runtime.schedule_candidate_ranking(base, context(), 0);
    let effects = runtime.update_privacy(PrivacyContext {
        allow_cloud: true,
        secure_input: true,
        full_access: true,
    });
    assert!(
        !has_candidate_reordered(&effects),
        "privacy tightening must keep the current L1 order"
    );
}

#[test]
fn track_a_never_creates_provider_request() {
    let mut runtime = AiRuntime::new(SchedulerConfig::default());
    let effects = runtime.dispatch_at(
        Intent::TextEntry {
            source: Source::Keyboard,
            text: "ni".to_owned(),
        },
        Generation::new(1),
        0,
    );
    assert!(
        !has_request(&effects),
        "Track A keyboard dispatch must not issue a provider request"
    );
    assert_eq!(runtime.active_requests().count(), 0);

    // Timers cannot conjure a request either.
    let effects = runtime.timer_fired(Generation::new(1), 10_000);
    assert!(!has_request(&effects));
    assert_eq!(runtime.active_requests().count(), 0);
}
