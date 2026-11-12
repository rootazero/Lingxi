//! L2 scheduler slice: deterministic deadlines, one-shot provider requests and
//! fail-closed dispatch/delivery. Production code is not exercised through any
//! private path; every assertion goes through `AiRuntime`'s public surface.
#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::l2_contract::{AssociationMode, L2ProviderRequest, L2RequestStamp, context_digest};
use ai::{
    AiError, AiRuntime, CandidateId, CandidateItem, CandidateKind, CandidateSnapshot,
    ContextBuffer, ContextWindow, Generation, L2Privacy, L2RankingInput, L2Result, PrivacyContext,
    RequestId, SchedulerEffect, SessionId,
};
use format::ai_contract::ByteSpan;

/// Local budget = L2_LOCAL_DEBOUNCE_MS (100) + L2_LOCAL_REQUEST_DEADLINE_MS (650).
const LOCAL_BUDGET_MS: u64 = 750;
const LOCAL_DEBOUNCE_MS: u64 = 100;
const CLOUD_DEBOUNCE_MS: u64 = 150;
/// Cloud budget = L2_CLOUD_DEBOUNCE_MS (150) + L2_CLOUD_REQUEST_DEADLINE_MS (7700).
const CLOUD_BUDGET_MS: u64 = 7_850;

/// Minimal stamp that satisfies every fail-closed check in
/// `L2RequestStamp::validate` and `L2RegistrationStamp::validate`.
fn stamp() -> L2RequestStamp {
    L2RequestStamp {
        schema_version: 1,
        request_id: 1,
        session_id: 1,
        activation_id: 1,
        generation: 1,
        config_revision: 1,
        privacy_revision: 1,
        composition_revision: 1,
        raw_key_digest: [1; 32],
        normalized_key_digest: [2; 32],
        remaining_key_span: ByteSpan { start: 0, end: 1 },
        selected_prefix_digest: [3; 32],
        l1_revision: 1,
        l1_candidate_digest: [4; 32],
        engine_instance: 1,
        dictionary_epoch: 0,
        scheme: "quanpin".to_owned(),
        association_mode: AssociationMode::DisabledWithoutContext,
        context_revision: 0,
        context_digest: context_digest(None).unwrap(),
    }
}

fn payload() -> L2ProviderRequest {
    L2ProviderRequest {
        schema_version: 1,
        scheme: "quanpin".to_owned(),
        normalized_pinyin: "ni".to_owned(),
        selected_prefix: String::new(),
        remaining_key_digest: [2; 32],
        association_mode: AssociationMode::DisabledWithoutContext,
        context: None,
        l1_preview: Vec::new(),
        timing_eligible: false,
    }
}

fn input() -> L2RankingInput {
    input_with_generation(1)
}

fn input_with_generation(generation: u64) -> L2RankingInput {
    let mut request = stamp();
    request.generation = generation;
    let input = L2RankingInput::new(request, payload());
    input.validate().expect("fixture must be a valid L2 input");
    input
}

/// Structurally valid result for the fixture stamp; no candidates, no associations.
fn result_for(request: L2RequestStamp) -> L2Result {
    L2Result {
        schema_version: 1,
        request,
        replacement_candidates: Vec::new(),
        sentence_candidate: None,
        decision: None,
        associations: Vec::new(),
    }
}

fn candidate_snapshot() -> CandidateSnapshot {
    CandidateSnapshot::new(
        Generation::new(1),
        ai::CompositionRevision::new(1),
        ai::ContextRevision::new(1),
        "ni".to_owned(),
        vec![CandidateItem::new(
            CandidateId::new(1),
            "你好".to_owned(),
            2,
            CandidateKind::Word,
            0,
        )],
    )
    .unwrap()
}

fn empty_context() -> ContextWindow {
    ContextBuffer::new(SessionId::new(0)).snapshot()
}

fn cloud_gate_open() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: true,
        full_access: true,
        secure_input: false,
    }
}

#[test]
fn pending_l2_timer_does_not_swallow_l1_candidate_timer() {
    let mut runtime = AiRuntime::default();
    let candidate = runtime.schedule_candidate_ranking(candidate_snapshot(), empty_context(), 0);
    assert!(candidate.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::WakeAt {
            deadline_ms: 100,
            ..
        }
    )));

    let l2 = runtime.dispatch_l2(Generation::new(1), 0, input(), L2Privacy::Local);
    assert_eq!(wake(&l2), (Generation::new(1), LOCAL_DEBOUNCE_MS));

    let effects = runtime.timer_fired(Generation::new(1), 100);
    assert!(
        effects
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(_))),
        "L1 candidate request was lost: {effects:?}"
    );
}
fn wake(effects: &[SchedulerEffect]) -> (Generation, u64) {
    let wakes: Vec<(Generation, u64)> = effects
        .iter()
        .filter_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .collect();
    assert_eq!(wakes.len(), 1, "expected exactly one wake in {effects:?}");
    wakes[0]
}

fn l2_requests(effects: &[SchedulerEffect]) -> Vec<(RequestId, Generation, u64, L2Privacy)> {
    effects
        .iter()
        .filter_map(|effect| match effect {
            SchedulerEffect::L2Request {
                request_id,
                generation,
                deadline_ms,
                privacy,
                ..
            } => Some((*request_id, *generation, *deadline_ms, *privacy)),
            _ => None,
        })
        .collect()
}

fn single_l2_request(effects: &[SchedulerEffect]) -> (RequestId, Generation, u64, L2Privacy) {
    let requests = l2_requests(effects);
    assert_eq!(requests.len(), 1, "expected one L2 request in {effects:?}");
    requests[0]
}

#[test]
fn local_schedule_wakes_at_100_and_fires_exactly_one_request() {
    let mut runtime = AiRuntime::default();
    let generation = Generation::new(1);

    let scheduled = runtime.dispatch_l2(generation, 0, input(), L2Privacy::Local);
    assert_eq!(wake(&scheduled), (generation, LOCAL_DEBOUNCE_MS));

    // Before the deadline the timer must not produce a request.
    assert!(l2_requests(&runtime.timer_fired(generation, 99)).is_empty());

    let fired = runtime.timer_fired(generation, LOCAL_DEBOUNCE_MS);
    let (request_id, fired_generation, deadline_ms, privacy) = single_l2_request(&fired);
    assert_eq!(fired_generation, generation);
    assert_eq!(deadline_ms, LOCAL_BUDGET_MS);
    assert_eq!(privacy, L2Privacy::Local);
    assert_eq!(request_id.get(), 1);

    // One dispatch = one request: later timers on the same slot stay silent.
    assert!(l2_requests(&runtime.timer_fired(generation, LOCAL_DEBOUNCE_MS)).is_empty());
    assert!(l2_requests(&runtime.timer_fired(generation, LOCAL_BUDGET_MS + 1_000)).is_empty());
}

#[test]
fn cloud_schedule_wakes_at_150_when_privacy_gate_is_open() {
    let mut runtime = AiRuntime::default().with_privacy_context(cloud_gate_open());
    let generation = Generation::new(1);

    let scheduled = runtime.dispatch_l2(generation, 0, input(), L2Privacy::Cloud);
    assert_eq!(wake(&scheduled), (generation, CLOUD_DEBOUNCE_MS));

    assert!(l2_requests(&runtime.timer_fired(generation, CLOUD_DEBOUNCE_MS - 1)).is_empty());

    let fired = runtime.timer_fired(generation, CLOUD_DEBOUNCE_MS);
    let (_, fired_generation, deadline_ms, privacy) = single_l2_request(&fired);
    assert_eq!(fired_generation, generation);
    assert_eq!(deadline_ms, CLOUD_BUDGET_MS);
    assert_eq!(privacy, L2Privacy::Cloud);
}

#[test]
fn cloud_dispatch_fails_closed_without_privacy_gate() {
    let generation = Generation::new(1);
    let closed_contexts = [
        PrivacyContext::local_only(),
        // Cloud allowed but the input method is not in full-access mode.
        PrivacyContext {
            allow_cloud: true,
            full_access: false,
            secure_input: false,
        },
        PrivacyContext {
            allow_cloud: true,
            full_access: true,
            secure_input: true,
        },
    ];

    for context in closed_contexts {
        let mut runtime = AiRuntime::default().with_privacy_context(context);
        assert!(
            runtime
                .dispatch_l2(generation, 0, input(), L2Privacy::Cloud)
                .is_empty(),
            "cloud dispatch must be a no-op while the gate is closed: {context:?}"
        );
        // Nothing was enqueued, so no timer can resurrect the request.
        assert!(l2_requests(&runtime.timer_fired(generation, CLOUD_DEBOUNCE_MS)).is_empty());
    }
}

#[test]
fn new_generation_dispatch_cancels_issued_slot_and_replaces_it() {
    let mut runtime = AiRuntime::default();
    let first_generation = Generation::new(1);

    let scheduled = runtime.dispatch_l2(first_generation, 0, input(), L2Privacy::Local);
    assert_eq!(wake(&scheduled), (first_generation, LOCAL_DEBOUNCE_MS));

    let (first_request_id, ..) =
        single_l2_request(&runtime.timer_fired(first_generation, LOCAL_DEBOUNCE_MS));

    let second_generation = Generation::new(2);
    let second_input = input_with_generation(2);
    let replaced = runtime.dispatch_l2(second_generation, 800, second_input, L2Privacy::Local);
    assert!(
        replaced.contains(&SchedulerEffect::Cancel {
            request_id: first_request_id,
            generation: first_generation,
        }),
        "an issued slot must be cancelled explicitly: {replaced:?}"
    );
    assert_eq!(
        wake(&replaced),
        (second_generation, 800 + LOCAL_DEBOUNCE_MS)
    );

    // The replaced generation can no longer fire, even at its own deadline.
    assert!(l2_requests(&runtime.timer_fired(first_generation, LOCAL_DEBOUNCE_MS)).is_empty());

    // The old identity is rejected as stale and must not disturb the new slot.
    let stale = runtime
        .deliver_l2(first_request_id, first_generation, result_for(stamp()))
        .unwrap_err();
    assert!(matches!(stale, AiError::ProviderResultStale { .. }));

    let second_effects = runtime.timer_fired(second_generation, 800 + LOCAL_DEBOUNCE_MS);
    let (second_request_id, fired_generation, deadline_ms, privacy) =
        single_l2_request(&second_effects);
    assert_ne!(second_request_id, first_request_id);
    assert_eq!(privacy, L2Privacy::Local);
    let second_stamp = second_effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::L2Request { payload, .. } => Some(payload.request().clone()),
            _ => None,
        })
        .expect("the live slot emitted its stamped request");
    assert_eq!(second_stamp.request_id, second_request_id.get());
    assert_eq!(fired_generation, second_generation);
    assert_eq!(deadline_ms, 800 + LOCAL_BUDGET_MS);

    let delivered = runtime
        .deliver_l2(
            second_request_id,
            second_generation,
            result_for(second_stamp),
        )
        .expect("live slot accepts a matching result");
    assert_eq!(delivered.len(), 1);
    assert!(matches!(
        delivered[0],
        SchedulerEffect::L2Result {
            generation,
            request_id,
            ..
        } if generation == second_generation && request_id == second_request_id
    ));
}

#[test]
fn replacing_unissued_slot_emits_no_cancel() {
    let mut runtime = AiRuntime::default();

    let first = runtime.dispatch_l2(Generation::new(1), 0, input(), L2Privacy::Local);
    assert_eq!(wake(&first), (Generation::new(1), LOCAL_DEBOUNCE_MS));

    let replaced = runtime.dispatch_l2(
        Generation::new(2),
        10,
        input_with_generation(2),
        L2Privacy::Local,
    );
    assert!(
        !replaced
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::Cancel { .. })),
        "a never-issued slot has nothing to cancel: {replaced:?}"
    );
    assert_eq!(
        wake(&replaced),
        (Generation::new(2), 10 + LOCAL_DEBOUNCE_MS)
    );
}

#[test]
fn delivery_with_stale_generation_fails_closed_and_reclaims_the_slot() {
    let mut runtime = AiRuntime::default();
    let generation = Generation::new(1);

    let scheduled = runtime.dispatch_l2(generation, 0, input(), L2Privacy::Local);
    assert_eq!(wake(&scheduled), (generation, LOCAL_DEBOUNCE_MS));
    let (request_id, ..) = single_l2_request(&runtime.timer_fired(generation, LOCAL_DEBOUNCE_MS));

    let stale = runtime
        .deliver_l2(request_id, Generation::new(2), result_for(stamp()))
        .unwrap_err();
    assert!(matches!(stale, AiError::ProviderResultStale { .. }));

    let after_reclaim = runtime
        .deliver_l2(request_id, generation, result_for(stamp()))
        .unwrap_err();
    assert!(matches!(
        after_reclaim,
        AiError::ProviderRequestNotFound { .. }
    ));
}

#[test]
fn invalid_result_for_same_request_and_generation_fails_closed() {
    let mut runtime = AiRuntime::default();
    let generation = Generation::new(1);

    let scheduled = runtime.dispatch_l2(generation, 0, input(), L2Privacy::Local);
    assert_eq!(wake(&scheduled), (generation, LOCAL_DEBOUNCE_MS));
    let (request_id, ..) = single_l2_request(&runtime.timer_fired(generation, LOCAL_DEBOUNCE_MS));

    // Same request id and generation, wrong schema: validate_against rejects it.
    let mut wrong_schema = result_for(stamp());
    wrong_schema.schema_version = 2;
    let stale = runtime
        .deliver_l2(request_id, generation, wrong_schema)
        .unwrap_err();
    assert!(matches!(stale, AiError::ProviderResultStale { .. }));

    // The failed delivery reclaimed the slot instead of leaving it consumable.
    let after_reclaim = runtime
        .deliver_l2(request_id, generation, result_for(stamp()))
        .unwrap_err();
    assert!(matches!(
        after_reclaim,
        AiError::ProviderRequestNotFound { .. }
    ));
}

#[test]
fn result_with_mismatched_stamp_fails_closed() {
    let mut runtime = AiRuntime::default();
    let generation = Generation::new(1);

    let scheduled = runtime.dispatch_l2(generation, 0, input(), L2Privacy::Local);
    assert_eq!(wake(&scheduled), (generation, LOCAL_DEBOUNCE_MS));
    let (request_id, ..) = single_l2_request(&runtime.timer_fired(generation, LOCAL_DEBOUNCE_MS));

    let mut other = stamp();
    other.composition_revision = 2;
    let stale = runtime
        .deliver_l2(request_id, generation, result_for(other))
        .unwrap_err();
    assert!(matches!(stale, AiError::ProviderResultStale { .. }));

    let after_reclaim = runtime
        .deliver_l2(request_id, generation, result_for(stamp()))
        .unwrap_err();
    assert!(matches!(
        after_reclaim,
        AiError::ProviderRequestNotFound { .. }
    ));
}

#[test]
fn malformed_input_returns_no_effect() {
    let generation = Generation::new(1);

    let mut zero_schema_stamp = stamp();
    zero_schema_stamp.schema_version = 0;

    let mut zero_payload_schema = payload();
    zero_payload_schema.schema_version = 0;

    let mut zero_context_digest = stamp();
    zero_context_digest.context_digest = [0; 32];

    let mut zero_span = stamp();
    zero_span.remaining_key_span = ByteSpan { start: 0, end: 0 };

    let mut unknown_scheme = payload();
    // 必须是**真正未知**的方案名：`ziranma` 现在是受支持的内置双拼方案，
    // 拿它当非法值只会让这条断言悄悄失去意义。
    unknown_scheme.scheme = "unsupported-test-scheme".to_owned();

    let mut enabled_without_context = payload();
    enabled_without_context.association_mode = AssociationMode::Enabled;

    let mut empty_pinyin = payload();
    empty_pinyin.normalized_pinyin = String::new();

    let malformed: Vec<L2RankingInput> = vec![
        L2RankingInput::new(zero_schema_stamp, payload()),
        L2RankingInput::new(stamp(), zero_payload_schema),
        L2RankingInput::new(zero_context_digest, payload()),
        L2RankingInput::new(zero_span, payload()),
        L2RankingInput::new(stamp(), unknown_scheme),
        L2RankingInput::new(stamp(), enabled_without_context),
        L2RankingInput::new(stamp(), empty_pinyin),
    ];

    for input in malformed {
        assert!(
            input.validate().is_err(),
            "fixture must actually be malformed: {input:?}"
        );

        let mut runtime = AiRuntime::default();
        assert!(
            runtime
                .dispatch_l2(generation, 0, input.clone(), L2Privacy::Local)
                .is_empty(),
            "malformed input must not produce any effect: {input:?}"
        );
        // Malformed cloud input is rejected by the same pre-validation gate.
        let mut cloud = AiRuntime::default().with_privacy_context(cloud_gate_open());
        assert!(
            cloud
                .dispatch_l2(generation, 0, input, L2Privacy::Cloud)
                .is_empty()
        );
        assert!(
            l2_requests(&runtime.timer_fired(generation, LOCAL_DEBOUNCE_MS)).is_empty(),
            "nothing was enqueued, so no timer may fire"
        );
    }
}

#[test]
fn translation_endpoint_approval_never_authorizes_ordinary_cloud_l2() {
    let mut runtime = AiRuntime::default();
    for approved in [false, true, false] {
        runtime.configure_translation_cloud(approved, true);
        assert!(
            runtime
                .dispatch_l2(Generation::new(1), 0, input(), L2Privacy::Cloud)
                .is_empty()
        );
    }
}
