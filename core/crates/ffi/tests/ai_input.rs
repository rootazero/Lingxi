#![allow(clippy::unwrap_used, clippy::expect_used)]

mod ai_host_support;

use ai_host_support::{
    HostHandle, OwnedEffect, activate_payload, base_identity, config_changed_payload, make_event,
    noop_refresh, stale_rank_result, track_a, type_keys,
};
use ffi::LxStatus;
use ffi::ai_abi::{
    LX_AI_INPUT_DELETE, LX_AI_INPUT_KEY_INPUT, LX_AI_INPUT_VERSION, LxAiBatch, LxAiIdentity,
    LxAiInput, lx_host_ai_deliver, lx_host_ai_process, lx_host_ai_process_input,
    lx_host_ai_snapshot,
};
use std::{mem::size_of, ptr};

fn lifecycle(host: &HostHandle, id: LxAiIdentity, kind: u32, now_ms: u64, payload: &[u8]) {
    let event = make_event(id, kind, 0, 0, 0, now_ms, payload);
    let mut out = ptr::null();
    assert_eq!(
        unsafe { lx_host_ai_process(host.0, &event, &mut out) },
        LxStatus::Ok
    );
}

fn activate(host: &HostHandle, now_ms: u64) {
    lifecycle(host, base_identity(), 9, now_ms, &activate_payload());
}

fn configured_host() -> HostHandle {
    let host = HostHandle::new();
    activate(&host, 10);
    lifecycle(&host, base_identity(), 12, 10, &config_changed_payload());
    host
}

fn input(host: &HostHandle, keys: &[u8], now_ms: u64) -> LxAiInput {
    let frame = if keys.is_empty() {
        track_a(host.0, &noop_refresh())
    } else {
        type_keys(host.0, keys)
    };
    let observed_frame_generation = unsafe { (*frame).generation };
    let id = base_identity();
    LxAiInput {
        size: size_of::<LxAiInput>() as u32,
        version: LX_AI_INPUT_VERSION,
        kind: LX_AI_INPUT_KEY_INPUT,
        arg0: 1,
        session_id: id.session_id,
        client_token: id.client_token,
        activation_token: id.activation_token,
        input_epoch: id.input_epoch,
        observed_frame_generation,
        now_ms,
    }
}

fn submit(
    host: &HostHandle,
    input: &LxAiInput,
) -> (LxStatus, Option<(LxAiIdentity, Vec<OwnedEffect>)>) {
    let mut out = ptr::NonNull::<LxAiBatch>::dangling().as_ptr().cast_const();
    let status = unsafe { lx_host_ai_process_input(host.0, input, &mut out) };
    if status != LxStatus::Ok {
        assert!(out.is_null(), "refusal clears the borrowed output");
        return (status, None);
    }
    assert!(!out.is_null());
    let batch = unsafe { &*out };
    let effects = unsafe { ai_host_support::owned_effects(out) };
    (status, Some((batch.identity, effects)))
}

fn accepted(host: &HostHandle, input: &LxAiInput) -> (LxAiIdentity, Vec<OwnedEffect>) {
    let (status, batch) = submit(host, input);
    assert_eq!(status, LxStatus::Ok);
    batch.unwrap()
}

#[test]
fn real_l1_inputs_advance_without_reactivation_and_header_matches_wake() {
    let host = configured_host();
    let first = input(&host, b"n", 11);
    let (first_id, effects) = accepted(&host, &first);
    let wake = effects.iter().find(|effect| effect.kind == 1).unwrap();
    assert_eq!(first_id, wake.identity);
    assert_eq!(first_id.generation, 2);
    assert_eq!(submit(&host, &first).0, LxStatus::StaleResult);
    let second = input(&host, b"i", 12);
    let (second_id, effects) = accepted(&host, &second);
    assert_eq!(second_id.generation, first_id.generation + 1);
    assert!(
        effects
            .iter()
            .any(|effect| effect.kind == 1 && effect.identity.generation == second_id.generation)
    );
    let backspace = ffi::LxEvent {
        kind: ffi::abi::LX_EV_BACKSPACE,
        ..noop_refresh()
    };
    let frame = track_a(host.0, &backspace);
    let delete = LxAiInput {
        kind: LX_AI_INPUT_DELETE,
        arg0: 1,
        observed_frame_generation: unsafe { (*frame).generation },
        now_ms: 13,
        ..second
    };
    assert_eq!(
        accepted(&host, &delete).0.generation,
        second_id.generation + 1
    );
}

#[test]
fn legacy_lower_generation_config_cannot_roll_back_input_authority() {
    let host = configured_host();
    let first = input(&host, b"n", 11);
    accepted(&host, &first);
    lifecycle(&host, base_identity(), 12, 12, &config_changed_payload());
    let next = input(&host, b"i", 13);
    let (_, batch) = submit(&host, &next);
    let (_, effects) = batch.unwrap();
    assert!(
        effects
            .iter()
            .any(|effect| effect.kind == 1 && effect.identity.generation == 3)
    );
}

#[test]
fn rejected_legacy_event_and_result_echo_cannot_change_input_authority() {
    let host = configured_host();
    let first = input(&host, b"n", 11);
    accepted(&host, &first);
    let poisoned = LxAiIdentity {
        generation: u64::MAX,
        client_token: 999,
        ..base_identity()
    };
    lifecycle(&host, poisoned, 12, 12, &config_changed_payload());
    let (mut result, payload) = stale_rank_result();
    result.identity = poisoned;
    let mut out = ptr::null();
    let _ = unsafe { lx_host_ai_deliver(host.0, &result, 12, &mut out) };
    drop(payload);
    let next = input(&host, b"i", 13);
    assert_eq!(accepted(&host, &next).0.generation, 3);
}

#[test]
fn invalid_delete_counts_do_not_consume_the_real_frame() {
    for count in [0, 4097] {
        let host = configured_host();
        let frame = input(&host, b"ni", 11);
        let invalid = LxAiInput {
            kind: LX_AI_INPUT_DELETE,
            arg0: count,
            ..frame
        };
        assert_eq!(
            submit(&host, &invalid).0,
            LxStatus::InvalidArgument,
            "count {count}"
        );
        let corrected = LxAiInput { arg0: 1, ..invalid };
        assert_eq!(accepted(&host, &corrected).0.generation, 2);
        assert_eq!(submit(&host, &corrected).0, LxStatus::StaleResult);
    }
}

#[test]
fn backwards_time_does_not_consume_the_real_frame() {
    let host = configured_host();
    let invalid = input(&host, b"n", 9);
    assert_eq!(submit(&host, &invalid).0, LxStatus::StaleResult);
    let corrected = LxAiInput {
        now_ms: 11,
        ..invalid
    };
    assert_eq!(accepted(&host, &corrected).0.generation, 2);
}

#[test]
fn inactive_scope_does_not_consume_frame_and_reactivation_allows_retry() {
    let host = configured_host();
    lifecycle(
        &host,
        base_identity(),
        10,
        11,
        &ai_host_support::schema(ai_host_support::join(&[
            ai_host_support::u64le(base_identity().activation_token),
            ai_host_support::u32le(1),
        ])),
    );
    let retry = input(&host, b"n", 12);
    assert_eq!(submit(&host, &retry).0, LxStatus::StaleResult);
    activate(&host, 12);
    assert_eq!(accepted(&host, &retry).0.generation, 2);
}

#[test]
fn stale_frame_and_wrong_scope_allow_corrected_retry_but_success_never_replays() {
    let host = configured_host();
    let current = input(&host, b"ni", 11);
    for rejected in [
        LxAiInput {
            observed_frame_generation: current.observed_frame_generation - 1,
            ..current
        },
        LxAiInput {
            observed_frame_generation: current.observed_frame_generation + 1,
            ..current
        },
        LxAiInput {
            session_id: 99,
            ..current
        },
        LxAiInput {
            client_token: 99,
            ..current
        },
        LxAiInput {
            activation_token: 99,
            ..current
        },
        LxAiInput {
            input_epoch: current.input_epoch + 1,
            ..current
        },
    ] {
        assert_eq!(submit(&host, &rejected).0, LxStatus::StaleResult);
    }
    accepted(&host, &current);
    lifecycle(&host, base_identity(), 12, 12, &config_changed_payload());
    activate(&host, 12);
    assert_eq!(
        submit(
            &host,
            &LxAiInput {
                now_ms: 12,
                ..current
            }
        )
        .0,
        LxStatus::StaleResult
    );
}

#[test]
fn disabled_and_secure_empty_batches_carry_accepted_input_identity() {
    for secure in [false, true] {
        let host = if secure {
            configured_host()
        } else {
            HostHandle::new()
        };
        if secure {
            lifecycle(
                &host,
                base_identity(),
                11,
                10,
                &ai_host_support::schema(vec![1]),
            );
        } else {
            activate(&host, 10);
        }
        let current = input(&host, b"n", 11);
        let (id, effects) = accepted(&host, &current);
        assert!(effects.is_empty());
        assert_eq!(id.generation, 2);
        assert!(id.candidate_revision > 0);
        assert_eq!(id.cohort_id, 0);
        let mut out = ptr::null();
        assert_eq!(
            unsafe { lx_host_ai_snapshot(host.0, &mut out) },
            LxStatus::Ok
        );
        assert_eq!(unsafe { (*out).identity }, id);
        assert_eq!(submit(&host, &current).0, LxStatus::StaleResult);
        let next = input(&host, b"i", 12);
        assert_eq!(accepted(&host, &next).0.generation, 3);
    }
}

#[test]
fn invalid_input_abi_is_refused_without_spending_frame() {
    let host = configured_host();
    let current = input(&host, b"n", 11);
    for invalid in [
        LxAiInput { size: 0, ..current },
        LxAiInput {
            version: 2,
            ..current
        },
        LxAiInput { kind: 0, ..current },
        LxAiInput { arg0: 0, ..current },
        LxAiInput {
            arg0: u32::MAX,
            ..current
        },
    ] {
        assert_eq!(submit(&host, &invalid).0, LxStatus::InvalidArgument);
    }
    let mut out = ptr::NonNull::<LxAiBatch>::dangling().as_ptr().cast_const();
    assert_eq!(
        unsafe { lx_host_ai_process_input(host.0, ptr::null(), &mut out) },
        LxStatus::InvalidArgument
    );
    assert!(out.is_null());
    assert_eq!(
        unsafe { lx_host_ai_process_input(ptr::null_mut(), &current, &mut out) },
        LxStatus::InvalidArgument
    );
    assert!(out.is_null());
    assert_eq!(
        unsafe { lx_host_ai_process_input(host.0, &current, ptr::null_mut()) },
        LxStatus::InvalidArgument
    );
    accepted(&host, &current);
}

#[test]
fn accepted_generation_exhaustion_refuses_without_spending_frame() {
    let host = configured_host();
    let id = LxAiIdentity {
        generation: u64::MAX,
        ..base_identity()
    };
    lifecycle(&host, id, 9, 11, &activate_payload());
    let current = input(&host, b"n", 12);
    assert_eq!(submit(&host, &current).0, LxStatus::Internal);
    activate(&host, 12);
    assert_eq!(accepted(&host, &current).0.generation, 2);
}

#[test]
fn old_wake_is_rejected_after_new_input_and_scope_lifecycle() {
    use ai_host_support::{RANK_WAKE_KIND, TIMER_KIND, ai_process, fire, only};
    let host = configured_host();
    let first = input(&host, b"n", 11);
    let old_wake = only(&accepted(&host, &first).1, RANK_WAKE_KIND);
    let second = input(&host, b"i", 12);
    let wake = only(&accepted(&host, &second).1, RANK_WAKE_KIND);
    assert!(fire(&host, &old_wake).is_empty());
    let now = wake.arg1 + 1;
    let deactivate = ai_host_support::schema(ai_host_support::join(&[
        ai_host_support::u64le(base_identity().activation_token),
        ai_host_support::u32le(4),
    ]));
    lifecycle(&host, base_identity(), 10, now, &deactivate);
    let new_scope = LxAiIdentity {
        input_epoch: base_identity().input_epoch + 1,
        ..base_identity()
    };
    lifecycle(&host, new_scope, 9, now, &activate_payload());
    let (id, timer, _) = wake.timer();
    let (status, effects) = ai_process(host.0, id, TIMER_KIND, now, &timer);
    assert_eq!(status, LxStatus::Ok); // Legacy process still returns an empty stale no-op.
    assert!(effects.is_empty());
    let next = LxAiInput {
        input_epoch: new_scope.input_epoch,
        ..input(&host, b"h", now)
    };
    assert_eq!(accepted(&host, &next).0.generation, 2);
}
