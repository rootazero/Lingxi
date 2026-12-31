use super::*;
use ai_host_support::{RANK_WAKE_KIND, configure_cloud_l2_v2};
use ffi::ai_wire::l2_codec::{L2_REQUEST_KIND, decode_l2_request};

fn pending() -> (LearnHost, OwnedEffect) {
    let (h, generation) = typed_cloud_with(LearnHost::with_dict(MISSING_WORD_TSV), b"shihaizhe");
    configure_cloud_l2_v2(&h.host);
    let wake = key_input_wake(&h.host, generation, generation, 30);
    (h, wake)
}

fn requests(effects: &[OwnedEffect]) -> usize {
    effects.iter().filter(|e| e.kind == L2_REQUEST_KIND).count()
}

#[test]
fn short_cloud_input_dispatches_once_and_is_immediately_eligible() {
    let (h, wake) = pending();
    let effects = fire(&h.host, &wake);
    let request = only(&effects, L2_REQUEST_KIND);
    let eligible = decode_l2_request(&request.payload)
        .unwrap()
        .payload
        .timing_eligible;
    let mut dispatches = requests(&effects);
    for follow in effects.iter().filter(|e| e.kind == RANK_WAKE_KIND) {
        assert_eq!(follow.arg1, 530);
        dispatches += requests(&fire(&h.host, follow));
    }
    assert_eq!((wake.arg1 - 30, dispatches, eligible), (150, 1, true));
    let (identity, timer, _) = wake.timer();
    assert_eq!(
        requests(&ai_process(h.host.0, identity, 7, 700, &timer).1),
        0
    );
}

fn learned_input(keys: &[u8], threshold: u32) -> (LearnHost, OwnedEffect) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("words.tsv");
    std::fs::write(
        &path,
        format!("{MISSING_WORD_TSV}诗海\tshi hai\t500\n诗海折\tshi hai zhe\t500\n"),
    )
    .unwrap();
    let learn_dir = tempfile::tempdir().unwrap();
    let h = LearnHost {
        host: HostHandle(create_host(&config_with_learn(&path, learn_dir.path()))),
        learn_dir,
    };
    let host = h.host.0;
    assert_eq!(
        unsafe { ffi::lx_host_set_selection_threshold(host, threshold) },
        LxStatus::Ok
    );
    type_keys(host, keys);
    let mut frame = std::ptr::null();
    assert_eq!(
        unsafe {
            ffi::host::lx_host_process_with_selection_intent(
                host,
                &select_event(0),
                ffi::LX_SELECTION_INTENT_EXPLICIT,
                &mut frame,
            )
        },
        LxStatus::Ok
    );
    assert!(!unsafe { frame_commit(frame) }.is_empty());
    let (h, generation) = typed_cloud_with(h, keys);
    configure_cloud_l2_v2(&h.host);
    let wake = key_input_wake(&h.host, generation, generation, 30);
    (h, wake)
}

#[test]
fn stable_preference_only_skips_below_expression_minimum() {
    for (keys, threshold, expected) in [
        (b"shihai".as_slice(), 2, 1),
        (b"shihaizhe", 1, 1),
        (b"shihai", 1, 0),
    ] {
        let (h, wake) = learned_input(keys, threshold);
        assert_eq!(
            requests(&fire(&h.host, &wake)),
            expected,
            "{keys:?} threshold {threshold}"
        );
    }
}

use ffi::ai_abi::{
    LX_AI_L2_DISPATCHED, LX_AI_L2_DISPLAYED, LX_AI_L2_IN_FLIGHT, LX_AI_L2_UNAVAILABLE,
    LxAiIdentity, lx_host_ai_manual_l2,
};
use ffi::ai_wire::l2_overlay::{L2_OVERLAY_KIND, decode_l2_overlay};

fn manual(h: &HostHandle, id: LxAiIdentity, now: u64, expected: u32) -> Vec<OwnedEffect> {
    let mut batch = std::ptr::null();
    let mut outcome = u32::MAX;
    let status = unsafe { lx_host_ai_manual_l2(h.0, &id, now, &mut outcome, &mut batch) };
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(outcome, expected);
    let effects = unsafe { ai_host_support::owned_effects(batch) };
    assert_eq!(
        requests(&effects),
        usize::from(expected == LX_AI_L2_DISPATCHED)
    );
    effects
}

#[test]
fn manual_reuses_inflight_and_rejects_aba() {
    let (h, wake) = pending();
    let id = wake.identity;
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, id.frame_generation, 2) },
        LxStatus::Ok
    );
    let effects = fire(&h.host, &wake);
    let request = only(&effects, L2_REQUEST_KIND);
    let dispatches = requests(&effects) + requests(&manual(&h.host, id, 200, LX_AI_L2_IN_FLIGHT));
    assert_eq!(dispatches, 1);
    let (status, effects) =
        ai_host_support::deliver_exact_word(&h.host, &request, "施害者", "shi hai zhe");
    assert_eq!(status, LxStatus::Ok);
    let token = decode_l2_overlay(&only(&effects, L2_OVERLAY_KIND).payload)
        .unwrap()
        .token_ids[0];
    manual(&h.host, id, 405, LX_AI_L2_DISPLAYED);
    track_a(
        h.host.0,
        &ffi::abi::LxEvent {
            kind: ffi::abi::LX_EV_BACKSPACE,
            ..ai_host_support::noop_refresh()
        },
    );
    let generation = unsafe { (*type_keys(h.host.0, b"e")).generation };
    let next = key_input_wake(&h.host, generation, generation, 410);
    manual(&h.host, id, 411, LX_AI_L2_UNAVAILABLE);
    manual(&h.host, next.identity, 412, LX_AI_L2_DISPATCHED);
    let mut frame = std::ptr::null();
    let status = unsafe {
        ffi::ai_abi::lx_host_select_l2_candidate(h.host.0, token, generation, &mut frame)
    };
    let old_token_commits = usize::from(status == LxStatus::Ok);
    assert_eq!(old_token_commits, 0);
    assert_eq!(status, LxStatus::StaleResult);
}

#[test]
fn manual_consumes_debounce_and_bypasses_only_preference() {
    for (h, wake) in [pending(), learned_input(b"shihai", 1)] {
        let effects = manual(&h.host, wake.identity, 31, LX_AI_L2_DISPATCHED);
        let req = decode_l2_request(&only(&effects, L2_REQUEST_KIND).payload).unwrap();
        assert_eq!(req.deadline_ms, 7731);
        assert!(req.payload.timing_eligible);
        manual(&h.host, wake.identity, 32, LX_AI_L2_IN_FLIGHT);
        assert_eq!(requests(&fire(&h.host, &wake)), 0);
    }
    let (h, wake) = learned_input(b"shihai", 1);
    assert_eq!(requests(&fire(&h.host, &wake)), 0);
    manual(&h.host, wake.identity, 501, LX_AI_L2_DISPATCHED);
}

#[test]
fn retry_replaces_failed_empty_or_expired_request_and_rejects_late_callbacks() {
    for cause in ["failed", "empty", "expired"] {
        let (h, wake) = pending();
        let id = wake.identity;
        assert_eq!(
            unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, id.frame_generation, 2) },
            LxStatus::Ok
        );
        let first = only(&fire(&h.host, &wake), L2_REQUEST_KIND);
        let envelope = decode_l2_request(&first.payload).unwrap();
        let now = match cause {
            "failed" => {
                assert_eq!(
                    ai_process(h.host.0, first.identity, 19, 300, &schema(u32le(8))).0,
                    LxStatus::Ok
                );
                301
            }
            "empty" => {
                let (status, effects) =
                    ai_host_support::deliver_exact_word(&h.host, &first, "害害者", "shi hai zhe");
                assert_eq!(status, LxStatus::Ok);
                assert!(
                    decode_l2_overlay(&only(&effects, L2_OVERLAY_KIND).payload)
                        .unwrap()
                        .token_ids
                        .is_empty()
                );
                401
            }
            _ => envelope.deadline_ms,
        };
        let second = only(
            &manual(&h.host, id, now, LX_AI_L2_DISPATCHED),
            L2_REQUEST_KIND,
        );
        assert_ne!(first.identity.request_id, second.identity.request_id);
        let late = ai_host_support::exact_l2_result(&envelope, "施害者", "shi hai zhe");
        assert_eq!(
            deliver(
                h.host.0,
                &first,
                ffi::ai_wire::l2_codec::L2_RESULT_KIND,
                0,
                0,
                &late,
                now + 1
            )
            .0,
            LxStatus::StaleResult
        );
        assert_eq!(
            ai_process(h.host.0, first.identity, 19, now + 2, &schema(u32le(8))).0,
            LxStatus::StaleResult
        );
        manual(&h.host, id, now + 3, LX_AI_L2_IN_FLIGHT);
        let valid = ai_host_support::exact_l2_result(
            &decode_l2_request(&second.payload).unwrap(),
            "施害者",
            "shi hai zhe",
        );
        let (status, effects) = deliver(
            h.host.0,
            &second,
            ffi::ai_wire::l2_codec::L2_RESULT_KIND,
            0,
            0,
            &valid,
            now + 4,
        );
        assert_eq!(status, LxStatus::Ok);
        let overlay = decode_l2_overlay(&only(&effects, L2_OVERLAY_KIND).payload).unwrap();
        assert_eq!(overlay.token_ids.len(), 1);
        manual(&h.host, id, now + 5, LX_AI_L2_DISPLAYED);
    }
}

fn reconfigure(
    h: &HostHandle,
    id: LxAiIdentity,
    now: u64,
    mode: ai::L2ProviderMode,
    enabled: bool,
    policy: u32,
    ready: bool,
) {
    let config = ai::L2ConfigV2 {
        config_revision: 0x1_0000_0002 + now,
        capability_revision: 18,
        ai_enabled: enabled,
        mode,
        continuation_enabled: false,
        tail_slots: 2,
        cloud_policy: policy,
        consent_revision: 1,
        cloud_ready: ready,
        local_model_identity: None,
    };
    let bytes =
        ffi::ai_wire::encode_track_b_event_v2(&ai::TrackBEventV2::ConfigChanged(config)).unwrap();
    assert_eq!(
        ai_process(
            h.0,
            input_identity(id.generation, id.frame_generation),
            21,
            now,
            &bytes
        )
        .0,
        LxStatus::Ok
    );
}

#[test]
fn closed_gates_block_both_triggers() {
    for gate in [
        "secure",
        "disabled",
        "paused",
        "unauthorized",
        "committed",
        "cleared",
        "paging",
    ] {
        let (h, wake) = pending();
        let id = wake.identity;
        match gate {
            "secure" => assert_eq!(
                ai_process(
                    h.host.0,
                    input_identity(id.generation, id.frame_generation),
                    11,
                    40,
                    &schema(vec![1])
                )
                .0,
                LxStatus::Ok
            ),
            "disabled" => reconfigure(&h.host, id, 40, ai::L2ProviderMode::Cloud, false, 2, true),
            "paused" => reconfigure(&h.host, id, 40, ai::L2ProviderMode::Cloud, true, 2, false),
            "unauthorized" => {
                reconfigure(&h.host, id, 40, ai::L2ProviderMode::Cloud, true, 0, true)
            }
            "committed" => {
                assert!(!unsafe { frame_commit(track_a(h.host.0, &select_event(0))) }.is_empty())
            }
            "cleared" => {
                track_a(
                    h.host.0,
                    &ffi::abi::LxEvent {
                        kind: ffi::abi::LX_EV_RESET,
                        ..ai_host_support::noop_refresh()
                    },
                );
            }
            _ => {
                ai_host_support::set_view(h.host.0, id.frame_generation, 1, 1).unwrap();
            }
        }
        manual(&h.host, id, 41, LX_AI_L2_UNAVAILABLE);
        assert_eq!(requests(&fire(&h.host, &wake)), 0, "{gate}");
    }
}

#[test]
fn manual_local_request_stays_local_and_provider_switch_revokes_it() {
    let (h, generation) = typed_cloud(b"nihao");
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, generation, 1) },
        LxStatus::Ok
    );
    reconfigure(
        &h.host,
        base_identity(),
        10,
        ai::L2ProviderMode::Local,
        true,
        1,
        false,
    );
    let wake = key_input_wake(&h.host, generation, generation, 30);
    let request = only(
        &manual(&h.host, wake.identity, 50, LX_AI_L2_DISPATCHED),
        L2_REQUEST_KIND,
    );
    assert_eq!(
        decode_l2_request(&request.payload).unwrap().privacy,
        ffi::ai_wire::l2_codec::PRIVACY_LOCAL
    );
    assert_eq!(requests(&fire(&h.host, &wake)), 0);
    reconfigure(
        &h.host,
        wake.identity,
        200,
        ai::L2ProviderMode::Cloud,
        true,
        2,
        true,
    );
    manual(&h.host, wake.identity, 201, LX_AI_L2_UNAVAILABLE);
    assert_eq!(
        ai_host_support::deliver_exact_word(&h.host, &request, "你好", "ni hao").0,
        LxStatus::StaleResult
    );
}

#[test]
fn first_cloud_request_accepts_bounded_chapter_word() {
    use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, ValidatedL2Candidate};
    let (h, generation) = typed_cloud_with(
        LearnHost::with_dict(
            "章回体\tzhang hui ti\t100\n小说\txiao shuo\t100\n章回体小说\tzhang hui ti xiao shuo\t100\n",
        ),
        b"zhanghuiti",
    );
    configure_cloud_l2_v2(&h.host);
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, generation, 1) },
        LxStatus::Ok
    );
    let wake = key_input_wake(&h.host, generation, generation, 30);
    let effect = only(&fire(&h.host, &wake), L2_REQUEST_KIND);
    let request = decode_l2_request(&effect.payload).unwrap();
    let stamp = request.stamp.registration_stamp();
    let mut claim = L2CandidateClaim {
        text: "章回体小说".into(),
        typed_syllables: ["zhang", "hui", "ti"].map(str::to_owned).into(),
        normalized_syllables: ["zhang", "hui", "ti", "xiao", "shuo"]
            .map(str::to_owned)
            .into(),
        continuation_syllables: vec!["xiao".into(), "shuo".into()],
        key_span: stamp.remaining_key_span,
        proof_digest: [0; 32],
        proof_kind: ProofKind::BoundedContinuation,
        source: CandidateSource::L2Candidate,
    };
    claim.proof_digest = claim.digest_for(&stamp);
    let payload = ffi::ai_wire::l2_codec::encode_l2_result(&ai::l2_contract::L2Result {
        schema_version: 1,
        request: request.stamp,
        replacement_candidates: vec![ValidatedL2Candidate::from_wire(claim).unwrap()],
        associations: vec![],
        sentence_candidate: None,
        decision: None,
    })
    .unwrap();
    let (status, effects) = deliver(
        h.host.0,
        &effect,
        ffi::ai_wire::l2_codec::L2_RESULT_KIND,
        0,
        0,
        &payload,
        200,
    );
    assert_eq!(status, LxStatus::Ok);
    let overlay = decode_l2_overlay(&only(&effects, L2_OVERLAY_KIND).payload).unwrap();
    // This dictionary already supplies the complete word on a later L1 page.
    assert!(overlay.token_ids.is_empty());
    let mut bytes = ffi::LxBytes {
        ptr: std::ptr::null(),
        len: 0,
        _pad: 0,
    };
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_l2_promotion_readiness(h.host.0, generation, &mut bytes) },
        LxStatus::Ok
    );
    assert_eq!(bytes.len, 64);
    // SAFETY: Read the fixed kind-29 record before the next call on the test-owned handle.
    let readiness = unsafe { std::slice::from_raw_parts(bytes.ptr, 64) };
    let revision = u64::from_le_bytes(readiness[32..40].try_into().unwrap());
    let stable_id = u64::from_le_bytes(readiness[40..48].try_into().unwrap());
    let mut frame = std::ptr::null();
    assert_eq!(
        unsafe {
            ffi::ai_abi::lx_host_apply_l2_promotion(
                h.host.0, generation, revision, stable_id, &mut frame,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe {
            ffi::ai_abi::lx_host_select_l2_promotion_target(
                h.host.0, generation, revision, stable_id, &mut frame,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(unsafe { frame_commit(frame) }, "章回体小说");
}

#[test]
fn disabling_cloud_or_revoking_consent_rejects_an_issued_request() {
    for (enabled, policy, ready) in [(false, 2, true), (true, 0, true), (true, 2, false)] {
        let (h, wake) = pending();
        let id = wake.identity;
        assert_eq!(
            unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, id.frame_generation, 2) },
            LxStatus::Ok
        );
        let request = only(&fire(&h.host, &wake), L2_REQUEST_KIND);
        reconfigure(
            &h.host,
            wake.identity,
            200,
            ai::L2ProviderMode::Cloud,
            enabled,
            policy,
            ready,
        );
        manual(&h.host, id, 201, LX_AI_L2_UNAVAILABLE);
        assert_eq!(
            ai_host_support::deliver_exact_word(&h.host, &request, "施害者", "shi hai zhe").0,
            LxStatus::StaleResult
        );
    }
}

#[test]
fn stale_timer_cannot_invalidate_a_new_manual_request() {
    let (h, generation) = typed_cloud_with(LearnHost::with_dict(MISSING_WORD_TSV), b"shihai");
    reconfigure(
        &h.host,
        base_identity(),
        0,
        ai::L2ProviderMode::Cloud,
        true,
        2,
        true,
    );
    let old = key_input_wake(&h.host, generation, generation, 0);
    assert_eq!(old.arg1, 150);
    let first = only(
        &manual(&h.host, old.identity, 10, LX_AI_L2_DISPATCHED),
        L2_REQUEST_KIND,
    );
    let generation = unsafe { (*type_keys(h.host.0, b"zhe")).generation };
    let current = key_input_wake(&h.host, generation, generation, 40);
    assert_eq!(current.arg1, 190);
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, generation, 2) },
        LxStatus::Ok
    );
    let second = only(
        &manual(&h.host, current.identity, 50, LX_AI_L2_DISPATCHED),
        L2_REQUEST_KIND,
    );
    assert_eq!(requests(&fire(&h.host, &old)), 0);
    let reply = |request: &OwnedEffect, text, pinyin, now| {
        let envelope = decode_l2_request(&request.payload).unwrap();
        let payload = ai_host_support::exact_l2_result(&envelope, text, pinyin);
        deliver(
            h.host.0,
            request,
            ffi::ai_wire::l2_codec::L2_RESULT_KIND,
            0,
            0,
            &payload,
            now,
        )
    };
    let (status, effects) = reply(&second, "施害者", "shi hai zhe", 170);
    assert_eq!(status, LxStatus::Ok);
    let overlay = decode_l2_overlay(&only(&effects, L2_OVERLAY_KIND).payload).unwrap();
    assert_eq!(overlay.token_ids.len(), 1);
    assert_eq!(
        reply(&first, "施害", "shi hai", 171).0,
        LxStatus::StaleResult
    );
    manual(&h.host, current.identity, 172, LX_AI_L2_DISPLAYED);
}

fn pending_local() -> (LearnHost, OwnedEffect) {
    let (h, generation) = typed_cloud_with(LearnHost::with_dict(MISSING_WORD_TSV), b"shihaizhe");
    reconfigure(
        &h.host,
        base_identity(),
        0,
        ai::L2ProviderMode::Local,
        true,
        1,
        false,
    );
    assert_eq!(
        unsafe { ffi::ai_abi::lx_host_set_first_row_count(h.host.0, generation, 2) },
        LxStatus::Ok
    );
    let wake = key_input_wake(&h.host, generation, generation, 0);
    (h, wake)
}

#[test]
fn manual_reuse_preserves_local_follow_up() {
    check_local_follow_up(true);
}

#[test]
fn manual_displayed_preserves_local_follow_up() {
    check_local_follow_up(false);
}

fn check_local_follow_up(in_flight: bool) {
    let (h, wake) = pending_local();
    assert_eq!(wake.arg1, 100);
    let effects = fire(&h.host, &wake);
    let first = only(&effects, L2_REQUEST_KIND);
    assert!(
        !decode_l2_request(&first.payload)
            .unwrap()
            .payload
            .timing_eligible
    );
    let follow = only(&effects, RANK_WAKE_KIND);
    assert_eq!(follow.arg1, 500);
    if in_flight {
        manual(&h.host, wake.identity, 200, LX_AI_L2_IN_FLIGHT);
    }
    let (status, effects) =
        ai_host_support::deliver_exact_word(&h.host, &first, "施害者", "shi hai zhe");
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        decode_l2_overlay(&only(&effects, L2_OVERLAY_KIND).payload)
            .unwrap()
            .token_ids
            .len(),
        1
    );
    if !in_flight {
        manual(&h.host, wake.identity, 450, LX_AI_L2_DISPLAYED);
    }
    let effects = fire(&h.host, &follow);
    assert_eq!(requests(&effects), 1);
    let second = only(&effects, L2_REQUEST_KIND);
    assert_ne!(second.identity.request_id, first.identity.request_id);
    assert!(
        decode_l2_request(&second.payload)
            .unwrap()
            .payload
            .timing_eligible
    );
}

#[test]
fn manual_lookup_after_automatic_cohort_cap_dispatches_once() {
    for ((h, wake), cap) in [(pending(), 16_000), (pending_local(), 1_600)] {
        let (id, timer, _) = wake.timer();
        let now = cap + 31;
        let (status, effects) = ai_process(h.host.0, id, 7, now, &timer);
        assert_eq!(status, LxStatus::Ok);
        assert_eq!(requests(&effects), 0);
        manual(&h.host, id, now + 1, LX_AI_L2_DISPATCHED);
        manual(&h.host, id, now + 2, LX_AI_L2_IN_FLIGHT);
    }
}
