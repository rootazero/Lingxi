//! Cloud L2 的纯状态机与完整 L1 合并回归；不调用真实 Provider。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use ai::l2_contract::{AssociationMode, L2ProviderRequest, L2RequestStamp, context_digest};
use ai::track_bc::merge_calibrated_display_order;
use ai::track_bc::merge_display_order;
use ai::*;

/// Cloud 模式预算（2026-10-18 修订：按 mode 区分，Local 仍为 100/750/1600）。
const DEBOUNCE: u64 = 150;
const REQUEST: u64 = 8000;
const COHORT: u64 = 16000;
const T1: u64 = DEBOUNCE + 1;
const T2: u64 = DEBOUNCE + 2;

fn l1() -> Vec<TrackCandidate> {
    (1..=4)
        .map(|id| TrackCandidate {
            stable_id: id,
            base_index: id as u32 - 1,
            key_span: 5,
            kind: CandidateKind::Word,
            text: format!("词{id}"),
        })
        .collect()
}
fn correction(id: u64) -> DisplayCandidate {
    DisplayCandidate {
        stable_id: id,
        text: format!("纠{id}"),
        source: DisplaySource::Correction,
        target: DisplayTarget::Correction { token: id + 100 },
    }
}
fn merged(ids: &[u64], additions: &[DisplayCandidate], page: usize, slots: u8) -> Vec<u64> {
    merge_display_order(&l1(), ids, additions, page, slots)
        .unwrap()
        .candidates
        .iter()
        .map(|c| c.stable_id)
        .collect()
}
#[test]
fn calibrated_high_confidence_moves_only_one_correction_to_front() {
    let order = merge_calibrated_display_order(
        &l1(),
        &[1, 2, 3, 4],
        &[correction(9)],
        4,
        1,
        Some((9, 9900)),
    )
    .unwrap();
    assert_eq!(
        order
            .candidates
            .iter()
            .map(|c| c.stable_id)
            .collect::<Vec<_>>(),
        [9, 1, 2, 3, 4]
    );
    let tail = merge_calibrated_display_order(
        &l1(),
        &[1, 2, 3, 4],
        &[correction(9)],
        4,
        1,
        Some((9, 9899)),
    )
    .unwrap();
    assert_eq!(tail.candidates[0].stable_id, 1);
    let two = merge_calibrated_display_order(
        &l1(),
        &[1, 2, 3, 4],
        &[correction(8), correction(9)],
        4,
        2,
        Some((9, 10000)),
    )
    .unwrap();
    assert_eq!(
        two.candidates
            .iter()
            .filter(|c| c.source == DisplaySource::L1)
            .map(|c| c.stable_id)
            .collect::<Vec<_>>(),
        [1, 2, 3, 4]
    );
    assert_eq!(two.candidates[0].stable_id, 9);
}
#[test]
fn retired_version_is_bounded_and_released_only_at_maintenance() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    rt.deliver_track_bc(result(stamp), T1);
    rt.take_track_b_v2_effects();
    rt.process_track_bc(
        event(
            TrackBCIdentity {
                generation: 2,
                ..id()
            },
            T2,
            TrackBCEventPayload::SecureChanged { secure: true },
        ),
        T2,
    );
    let (registries, containers, bytes) = rt.track_b_v2_resource_usage();
    assert_eq!(registries, 0);
    assert_eq!(containers, 1);
    assert!(bytes > 0 && bytes < TRACK_BC_OWNED_BYTES);
    rt.process_track_bc(
        event(
            TrackBCIdentity {
                generation: 3,
                ..id()
            },
            DEBOUNCE + 3,
            TrackBCEventPayload::KeyInput {
                key: KeyMutationKind::PhoneticMutation,
                metadata_generation: 3,
            },
        ),
        DEBOUNCE + 3,
    );
    assert_eq!(
        rt.track_b_v2_resource_usage(),
        (registries, containers, bytes)
    );
    let mut cfg = config();
    cfg.config_revision = 2;
    rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(cfg), DEBOUNCE + 4);
    assert_eq!(rt.track_b_v2_resource_usage().1, 0);
}
#[test]
fn tail_slots_preserve_complete_l1_after_rank() {
    assert_eq!(
        merged(&[1, 2, 3, 4], &[correction(9)], 4, 1),
        [1, 2, 3, 9, 4]
    );
    assert_eq!(
        merged(&[1, 2, 3, 4], &[correction(8), correction(9)], 4, 2),
        [1, 2, 8, 9, 3, 4]
    );
    assert_eq!(
        merged(&[4, 3, 2, 1], &[correction(9)], 4, 1),
        [4, 3, 2, 9, 1]
    );
}
#[test]
fn short_empty_duplicate_and_invalid_permutation() {
    assert_eq!(
        merged(&[1, 2, 3, 4], &[correction(9), correction(9)], 4, 2),
        [1, 2, 3, 9, 4]
    );
    let order = merge_display_order(&l1()[..1], &[1], &[correction(9)], 4, 1).unwrap();
    assert_eq!(
        order
            .candidates
            .iter()
            .map(|c| c.stable_id)
            .collect::<Vec<_>>(),
        [1, 9]
    );
    assert!(merge_display_order(&[], &[], &[correction(9)], 4, 1).is_err());
    assert!(merge_display_order(&l1(), &[1, 2, 3, 3], &[], 4, 1).is_err());
}
fn id() -> TrackBCIdentity {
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
fn config() -> L2ConfigV2 {
    L2ConfigV2 {
        config_revision: 1,
        capability_revision: 1,
        ai_enabled: true,
        mode: L2ProviderMode::Cloud,
        continuation_enabled: true,
        tail_slots: 1,
        cloud_policy: CloudPolicy::MockOnly.wire_value(),
        consent_revision: 1,
        cloud_ready: true,
        local_model_identity: None,
    }
}
fn event(identity: TrackBCIdentity, now_ms: u64, payload: TrackBCEventPayload) -> TrackBCEvent {
    TrackBCEvent {
        identity,
        now_ms,
        flags: 0,
        payload,
    }
}
fn setup() -> AiRuntime {
    let mut rt = setup_without_commit();
    verify_commit(&mut rt, id(), 0);
    rt
}
fn verify_commit(rt: &mut AiRuntime, identity: TrackBCIdentity, now: u64) {
    let span = Utf16Span {
        location: 0,
        length: 1,
    };
    rt.process_track_bc(
        event(
            identity,
            now,
            TrackBCEventPayload::L1Commit {
                kind: CommitKind::OwnCommit,
                outcome: CommitOutcome::Success,
                segment_id: 1,
                proof: Some(CommitProof {
                    segment_id: 1,
                    source: ProofSource::OwnCommit,
                    range: span,
                    expected_replacement_range: span,
                    original: "自".into(),
                }),
            },
        ),
        now,
    );
}
fn setup_without_commit() -> AiRuntime {
    let mut rt = AiRuntime::default();
    rt.process_track_bc(
        event(
            id(),
            0,
            TrackBCEventPayload::Activate {
                activation_token: 1,
                client_token: 1,
                session_id: 1,
            },
        ),
        0,
    );
    rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(config()), 0);
    rt
}
fn start(rt: &mut AiRuntime, prefix: &str) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    start_with(rt, prefix, 2, 0, l1())
}
fn input_and_wake(rt: &mut AiRuntime, generation: u64, now: u64) -> TrackBCIdentity {
    let input = TrackBCIdentity { generation, ..id() };
    let effects = rt.process_track_bc(
        event(
            input,
            now,
            TrackBCEventPayload::KeyInput {
                key: KeyMutationKind::PhoneticMutation,
                metadata_generation: generation,
            },
        ),
        now,
    );
    let wake = effects
        .into_iter()
        .find_map(|e| match e {
            SchedulerEffect::TrackBC(e) => Some(e),
            _ => None,
        })
        .unwrap();
    let TrackBCEffectPayload::RankWake {
        timer_kind,
        deadline_ms,
        timer_token,
    } = wake.payload
    else {
        panic!()
    };
    rt.process_track_bc(
        event(
            wake.identity,
            deadline_ms,
            TrackBCEventPayload::Timer {
                timer_kind,
                deadline_ms,
                timer_token,
            },
        ),
        deadline_ms,
    );
    wake.identity
}
fn start_with(
    rt: &mut AiRuntime,
    prefix: &str,
    generation: u64,
    now: u64,
    candidates: Vec<TrackCandidate>,
) -> Vec<(TrackBCIdentity, TrackBEffectV2)> {
    let stamp = input_and_wake(rt, generation, now);
    let change = CandidateChangedRecord {
        candidate_revision: 1,
        total_count: candidates.len() as u32,
        snapshot: Some(FullSnapshot {
            phonetic: "nihap".into(),
            candidates,
            anchor: None,
        }),
        anchor: None,
    };
    rt.process_track_b_v2(
        stamp,
        TrackBEventV2::CandidateChanged(CandidateChangedV2 {
            change,
            witness: Some(KeyboardWitness {
                original_keys: b"nihap".to_vec(),
                selected_prefix: prefix.into(),
                scheme: 0,
            }),
        }),
        now + DEBOUNCE,
    );
    rt.take_track_b_v2_effects()
}
fn contextless_l2_input() -> L2RankingInput {
    let input = L2RankingInput::new(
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
            remaining_key_span: format::ai_contract::ByteSpan { start: 0, end: 1 },
            selected_prefix_digest: [3; 32],
            l1_revision: 1,
            l1_candidate_digest: [4; 32],
            engine_instance: 1,
            dictionary_epoch: 0,
            scheme: "quanpin".to_owned(),
            association_mode: AssociationMode::DisabledWithoutContext,
            context_revision: 0,
            context_digest: context_digest(None).unwrap(),
        },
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
        },
    );
    input
        .validate()
        .expect("contextless L2 fixture must be valid");
    input
}

fn context_l2_input() -> L2RankingInput {
    let context = ContextRecord {
        segments: vec![TrackBCContextSegment {
            segment_id: 1,
            text: "你好".to_owned(),
        }],
    };
    let input = L2RankingInput::new(
        L2RequestStamp {
            association_mode: AssociationMode::Enabled,
            context_revision: 1,
            context_digest: context_digest(Some(&context)).unwrap(),
            ..contextless_l2_input().request().clone()
        },
        L2ProviderRequest {
            association_mode: AssociationMode::Enabled,
            context: Some(context),
            ..contextless_l2_input().payload().clone()
        },
    );
    input.validate().expect("context L2 fixture must be valid");
    input
}

fn enable_production_cloud(rt: &mut AiRuntime) {
    let mut config = config();
    config.config_revision = 2;
    config.cloud_policy = CloudPolicy::Cloud.wire_value();
    rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(config), 1_000);
}

#[test]
fn dispatch_l2_ready_allows_contextless_but_requires_owned_context() {
    let mut without_context = setup_without_commit();
    enable_production_cloud(&mut without_context);
    let effects =
        without_context.dispatch_l2_ready(1_000, contextless_l2_input(), L2Privacy::Cloud);
    let [SchedulerEffect::L2Request { payload, .. }] = effects.as_slice() else {
        panic!("contextless L2 should emit one request: {effects:?}");
    };
    assert!(payload.payload().context.is_none());

    let mut unauthorized_context = setup_without_commit();
    enable_production_cloud(&mut unauthorized_context);
    assert!(
        unauthorized_context
            .dispatch_l2_ready(1_000, context_l2_input(), L2Privacy::Cloud)
            .is_empty()
    );

    let mut owned_context = setup();
    enable_production_cloud(&mut owned_context);
    let effects = owned_context.dispatch_l2_ready(1_000, context_l2_input(), L2Privacy::Cloud);
    assert!(matches!(
        effects.as_slice(),
        [SchedulerEffect::L2Request { .. }]
    ));
}

#[test]
fn no_own_context_means_zero_b_requests() {
    assert!(start(&mut setup_without_commit(), "").is_empty());
}
#[test]
fn selected_prefix_cannot_bypass_missing_or_unverified_commit() {
    for outcome in [
        CommitOutcome::Unknown,
        CommitOutcome::Failure,
        CommitOutcome::Success,
    ] {
        let mut rt = setup();
        rt.process_track_bc(
            event(
                id(),
                0,
                TrackBCEventPayload::L1Commit {
                    kind: CommitKind::OwnCommit,
                    outcome,
                    segment_id: 2,
                    proof: None,
                },
            ),
            0,
        );
        assert!(
            start(&mut rt, "自").is_empty(),
            "{outcome:?} without proof must revoke ownership"
        );
    }
    assert!(start(&mut setup_without_commit(), "自").is_empty());
}
#[test]
fn committed_prefix_dispatches_cloud_and_config_switch_drops_inflight() {
    let mut rt = setup();
    let output = start(&mut rt, "自");
    let (stamp, TrackBEffectV2::RankRequest(request)) = output[0].clone() else {
        panic!()
    };
    assert_eq!(request.config.mode, L2ProviderMode::Cloud);
    let mut cfg = config();
    cfg.config_revision = 2;
    cfg.mode = L2ProviderMode::Local;
    rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(cfg), T1);
    rt.deliver_track_bc(result(stamp), T2);
    assert!(rt.take_track_b_v2_effects().is_empty());
}
fn prepared_install(rt: &mut AiRuntime) -> (TrackBCIdentity, OrderInstallV2) {
    let stamp = start(rt, "自")[0].0;
    rt.deliver_track_bc(result(stamp), T1);
    let TrackBEffectV2::RankPrepared(prepared) = rt.take_track_b_v2_effects()[0].1.clone() else {
        panic!()
    };
    (
        stamp,
        OrderInstallV2 {
            prepared_request_id: stamp.request_id,
            prepared_publication_revision: stamp.publication_revision,
            geometry_revision: 9,
            first_page_count: 4,
            prepared,
        },
    )
}
#[test]
fn every_config_boundary_drops_prepared_and_inflight() {
    for boundary in 0..6 {
        let mut rt = setup();
        let (stamp, install) = prepared_install(&mut rt);
        assert!(rt.track_b_v2_prepared(stamp, &install, T2));
        let mut cfg = config();
        cfg.config_revision = 2;
        match boundary {
            0 => cfg.mode = L2ProviderMode::Local,
            1 => cfg.ai_enabled = false,
            2 => cfg.tail_slots = 2,
            3 => cfg.consent_revision = 2,
            4 => cfg.capability_revision = 2,
            _ => cfg.cloud_ready = false,
        };
        rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(cfg), T2);
        assert!(!rt.track_b_v2_prepared(stamp, &install, DEBOUNCE + 3));
        rt.deliver_track_bc(result(stamp), DEBOUNCE + 3);
        assert!(rt.take_track_b_v2_effects().is_empty());
        let mut rt = setup();
        let stamp = start(&mut rt, "自")[0].0;
        assert_eq!(rt.track_b_v2_resource_usage().0, 1);
        rt.process_track_b_v2(
            id(),
            TrackBEventV2::ConfigChanged(changed_config(boundary)),
            T1,
        );
        assert_eq!(rt.track_b_v2_resource_usage().0, 0);
        rt.deliver_track_bc(result(stamp), T2);
        assert!(rt.take_track_b_v2_effects().is_empty());
    }
}
fn changed_config(boundary: usize) -> L2ConfigV2 {
    let mut cfg = config();
    cfg.config_revision = 2;
    match boundary {
        0 => cfg.mode = L2ProviderMode::Local,
        1 => cfg.ai_enabled = false,
        2 => cfg.tail_slots = 2,
        3 => cfg.consent_revision = 2,
        4 => cfg.capability_revision = 2,
        _ => cfg.cloud_ready = false,
    };
    cfg
}
#[test]
fn large_versions_retire_without_growth_across_32_wakes() {
    let mut rt = setup();
    for cycle in 0..32 {
        let now = cycle * (COHORT + 1000);
        let generation = cycle + 2;
        // Reset 撤销 ownership；下一轮必须由宿主重新证明真实上屏。
        if cycle > 0 {
            verify_commit(
                &mut rt,
                TrackBCIdentity {
                    generation: generation - 1,
                    ..id()
                },
                now,
            );
        }
        let candidates = (1..=400)
            .map(|stable_id| TrackCandidate {
                stable_id,
                base_index: stable_id as u32 - 1,
                key_span: 5,
                kind: CandidateKind::Word,
                text: "文".repeat(300),
            })
            .collect();
        let stamp = start_with(&mut rt, "自", generation, now, candidates)[0].0;
        let (registries, versions, bytes) = rt.track_b_v2_resource_usage();
        assert_eq!(registries, 1);
        assert_eq!(versions, 1);
        assert!(bytes > 350_000 && bytes < TRACK_BC_OWNED_BYTES);
        let mut success = result(stamp);
        success.output = Some(TrackBCProviderOutput::SuccessRank {
            order: (1..=400).rev().collect(),
        });
        rt.deliver_track_bc(success, now + T1);
        rt.take_track_b_v2_effects();
        rt.process_track_bc(
            event(
                TrackBCIdentity { generation, ..id() },
                now + T2,
                TrackBCEventPayload::Reset {
                    reason: Reason::Reset,
                },
            ),
            now + T2,
        );
        let (registries, versions, bytes) = rt.track_b_v2_resource_usage();
        assert_eq!(registries, 0);
        assert_eq!(versions, 1);
        assert!(bytes > 350_000 && bytes < TRACK_BC_OWNED_BYTES);
    }
}
#[test]
fn secure_deactivate_reset_and_context_change_revoke_prepared() {
    let boundaries = [
        TrackBCEventPayload::SecureChanged { secure: true },
        TrackBCEventPayload::Deactivate {
            activation_token: 1,
            reason: Reason::Deactivate,
        },
        TrackBCEventPayload::Reset {
            reason: Reason::Reset,
        },
        TrackBCEventPayload::ContextChanged {
            context_revision: 2,
            context: ContextRecord { segments: vec![] },
        },
    ];
    for boundary in boundaries {
        let mut rt = setup();
        let (stamp, install) = prepared_install(&mut rt);
        let context_revision = if matches!(boundary, TrackBCEventPayload::ContextChanged { .. }) {
            2
        } else {
            1
        };
        rt.process_track_bc(
            event(
                TrackBCIdentity {
                    generation: 2,
                    context_revision,
                    ..id()
                },
                T2,
                boundary,
            ),
            T2,
        );
        assert!(!rt.track_b_v2_prepared(stamp, &install, DEBOUNCE + 3));
        assert!(rt.track_b_v2_resource_usage().1 <= 2);
    }
}
#[test]
fn cloud_failure_never_switches_local_or_retries_rank() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    let mut failure = result(stamp);
    failure.status = TrackBCPhysicalStatus::Failure;
    failure.error_code = 1;
    failure.payload_error_code = 1;
    failure.output = None;
    rt.deliver_track_bc(failure, T1);
    assert!(rt.take_track_b_v2_effects().is_empty());
    assert_eq!(rt.track_b_v2_config().unwrap().mode, L2ProviderMode::Cloud);
}
#[test]
fn unavailable_local_stays_local_and_revision_overflow_disables_requests() {
    let mut rt = setup();
    let mut cfg = config();
    cfg.config_revision = 2;
    cfg.mode = L2ProviderMode::Local;
    rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(cfg), 0);
    let output = start(&mut rt, "自");
    let (stamp, TrackBEffectV2::RankRequest(request)) = &output[0] else {
        panic!()
    };
    assert_eq!(request.config.mode, L2ProviderMode::Local);
    let mut failure = result(*stamp);
    failure.status = TrackBCPhysicalStatus::Failure;
    failure.error_code = 3;
    failure.payload_error_code = 3;
    failure.output = None;
    rt.deliver_track_bc(failure, T1);
    assert!(rt.take_track_b_v2_effects().is_empty());
    let mut rt = setup();
    let mut cfg = config();
    cfg.config_revision = u64::MAX;
    rt.process_track_b_v2(id(), TrackBEventV2::ConfigChanged(cfg), 0);
    assert!(
        rt.process_track_bc(
            event(
                TrackBCIdentity {
                    generation: 2,
                    ..id()
                },
                0,
                TrackBCEventPayload::KeyInput {
                    key: KeyMutationKind::PhoneticMutation,
                    metadata_generation: 2
                }
            ),
            0
        )
        .is_empty()
    );
}
fn input_wake(rt: &mut AiRuntime) -> TrackBCEffect {
    rt.process_track_bc(
        event(
            TrackBCIdentity {
                generation: 2,
                ..id()
            },
            0,
            TrackBCEventPayload::KeyInput {
                key: KeyMutationKind::PhoneticMutation,
                metadata_generation: 2,
            },
        ),
        0,
    )
    .into_iter()
    .find_map(|e| match e {
        SchedulerEffect::TrackBC(e) => Some(e),
        _ => None,
    })
    .unwrap()
}
#[test]
fn exact_debounce_and_late_cohort_timer_are_stale() {
    for now in [DEBOUNCE - 1, DEBOUNCE, COHORT] {
        let mut rt = setup();
        let wake = input_wake(&mut rt);
        let TrackBCEffectPayload::RankWake {
            timer_kind,
            deadline_ms,
            timer_token,
        } = wake.payload
        else {
            panic!()
        };
        assert_eq!(deadline_ms, DEBOUNCE);
        rt.process_track_bc(
            event(
                wake.identity,
                now,
                TrackBCEventPayload::Timer {
                    timer_kind,
                    deadline_ms,
                    timer_token,
                },
            ),
            now,
        );
        assert_eq!(rt.track_bc_awaiting_snapshot().is_some(), now == DEBOUNCE);
    }
}
#[test]
fn just_before_rank_deadline_prepares_but_cohort_deadline_blocks_install() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    rt.deliver_track_bc(result(stamp), DEBOUNCE + REQUEST - 1);
    let TrackBEffectV2::RankPrepared(prepared) = rt.take_track_b_v2_effects()[0].1.clone() else {
        panic!()
    };
    let install = OrderInstallV2 {
        prepared_request_id: stamp.request_id,
        prepared_publication_revision: stamp.publication_revision,
        geometry_revision: 9,
        first_page_count: 4,
        prepared,
    };
    assert!(rt.track_b_v2_prepared(stamp, &install, COHORT - 1));
    assert!(!rt.track_b_v2_prepared(stamp, &install, COHORT));
}
#[test]
fn verified_own_commit_grants_context_but_external_context_does_not() {
    let mut rt = setup_without_commit();
    rt.process_track_bc(
        event(
            id(),
            0,
            TrackBCEventPayload::ContextChanged {
                context_revision: 1,
                context: ContextRecord {
                    segments: vec![TrackBCContextSegment {
                        segment_id: 1,
                        text: "外部".into(),
                    }],
                },
            },
        ),
        0,
    );
    assert!(start(&mut rt, "").is_empty());
    let mut rt = setup();
    let span = Utf16Span {
        location: 0,
        length: 1,
    };
    rt.process_track_bc(
        event(
            id(),
            0,
            TrackBCEventPayload::L1Commit {
                kind: CommitKind::OwnCommit,
                outcome: CommitOutcome::Success,
                segment_id: 1,
                proof: Some(CommitProof {
                    segment_id: 1,
                    source: ProofSource::OwnCommit,
                    range: span,
                    expected_replacement_range: span,
                    original: "自".into(),
                }),
            },
        ),
        0,
    );
    assert!(
        start(&mut rt, "")
            .iter()
            .any(|(_, e)| matches!(e, TrackBEffectV2::RankRequest(_)))
    );
}
fn result(identity: TrackBCIdentity) -> TrackBCProviderResult {
    TrackBCProviderResult {
        identity,
        status: TrackBCPhysicalStatus::Success,
        kind: TrackBCKind::Rank,
        error_code: 0,
        payload_error_code: 0,
        flags: 0,
        proof: vec![],
        output: Some(TrackBCProviderOutput::SuccessRankWithCorrections(
            RankWithCorrections {
                rank: Some(vec![4, 3, 2, 1]),
                corrections: vec![],
            },
        )),
    }
}
#[test]
fn late_result_before_timer_still_expires() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    rt.deliver_track_bc(result(stamp), DEBOUNCE + REQUEST);
    assert!(rt.take_track_b_v2_effects().is_empty());
}
#[test]
fn invalid_correction_keeps_valid_permutation() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    let mut r = result(stamp);
    let Some(TrackBCProviderOutput::SuccessRankWithCorrections(value)) = &mut r.output else {
        panic!()
    };
    value.corrections.push(KeyboardCorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![1, 2],
        edits: vec![],
        confidence_bps: 10001,
    });
    rt.deliver_track_bc(r, T1);
    let output = rt.take_track_b_v2_effects();
    let TrackBEffectV2::RankPrepared(prepared) = &output[0].1 else {
        panic!()
    };
    assert_eq!(prepared.order.ids, [4, 3, 2, 1]);
    assert!(prepared.corrections.is_empty());
}
#[test]
fn navigation_wins_over_ai() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    rt.process_track_bc(
        event(
            TrackBCIdentity {
                generation: 2,
                ..id()
            },
            T1,
            TrackBCEventPayload::UserNavigate {
                display_index: 1,
                stable_id: None,
                navigation_kind: NavKind::Keyboard,
            },
        ),
        T1,
    );
    rt.deliver_track_bc(result(stamp), T2);
    assert!(rt.take_track_b_v2_effects().is_empty());
}
/// 2026-10-18 回归：真实云端往返约 3s，必须在 Cloud 预算内被接受（此前 750ms 下全部 StaleDropped）。
#[test]
fn cloud_result_after_three_seconds_is_prepared() {
    let mut rt = setup();
    let stamp = start(&mut rt, "自")[0].0;
    rt.deliver_track_bc(result(stamp), DEBOUNCE + 3000);
    assert!(matches!(
        rt.take_track_b_v2_effects()[0].1,
        TrackBEffectV2::RankPrepared(_)
    ));
}
