use super::*;
use ai::{KeyMutationKind, SchedulerEffect, TimerKind, TrackBCEffectPayload, TrackBEffectV2};

fn cohort(f: &mut Fixture, mut config: L2ConfigV2) -> (ai::TrackBCIdentity, u64) {
    let inner = f.inner();
    let mut id = track_id(inner.ai.last_identity());
    config.config_revision += 1;
    inner
        .ai
        .runtime
        .process_track_b_v2(id, ai::TrackBEventV2::ConfigChanged(config), 0);
    id.generation += 1;
    id.input_epoch += 1;
    id.candidate_revision = inner.ai.candidate_revision().unwrap();
    let mut current = inner.ai.last_identity();
    current.generation = id.generation;
    current.input_epoch = id.input_epoch;
    current.candidate_revision = id.candidate_revision;
    inner.ai.set_last_identity(current);
    let effects = inner.ai.runtime.process_track_bc(
        TrackBCEvent {
            identity: id,
            now_ms: 10,
            flags: 0,
            payload: TrackBCEventPayload::KeyInput {
                key: KeyMutationKind::PhoneticMutation,
                metadata_generation: id.generation,
            },
        },
        10,
    );
    let wake = effects
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::TrackBC(effect) => match effect.payload {
                TrackBCEffectPayload::RankWake {
                    deadline_ms,
                    timer_token,
                    ..
                } => Some((effect.identity, deadline_ms, timer_token)),
                _ => None,
            },
            _ => None,
        })
        .unwrap();
    inner.ai.runtime.process_track_bc(
        TrackBCEvent {
            identity: wake.0,
            now_ms: wake.1,
            flags: 0,
            payload: TrackBCEventPayload::Timer {
                timer_kind: TimerKind::Debounce,
                deadline_ms: wake.1,
                timer_token: wake.2,
            },
        },
        wake.1,
    );
    (
        inner.ai.runtime.track_bc_awaiting_snapshot().unwrap(),
        wake.1,
    )
}

fn request_privacy(effects: &[SchedulerEffect]) -> Option<ai::L2Privacy> {
    effects.iter().find_map(|effect| match effect {
        SchedulerEffect::L2Request { privacy, .. } => Some(*privacy),
        _ => None,
    })
}

#[test]
fn registered_native_wake_uses_numeric_request_route_even_before_profile_approval() {
    let mut f = Fixture::new();
    f.inner().local_context_profile_approved = Some(false);
    let (id, now) = cohort(&mut f, config());
    let effects = crate::ai_host::wake::wake(f.inner(), id, now).unwrap();
    assert_eq!(request_privacy(&effects), Some(ai::L2Privacy::Local));
    assert!(f.inner().ai.runtime.take_track_b_v2_effects().is_empty());
    assert!(!f.inner().promotion_pending());
}

#[test]
fn unidentified_local_and_cloud_keep_existing_envelope_routes() {
    for mode in [L2ProviderMode::Local, L2ProviderMode::Cloud] {
        let mut f = Fixture::new();
        let mut cfg = config();
        cfg.mode = mode;
        cfg.cloud_ready = mode == L2ProviderMode::Cloud;
        if mode == L2ProviderMode::Cloud {
            cfg.cloud_policy = ai::CloudPolicy::Cloud.wire_value();
        }
        if mode == L2ProviderMode::Local {
            cfg.local_model_identity = None;
        }
        let (id, now) = cohort(&mut f, cfg);
        let effects = crate::ai_host::wake::wake(f.inner(), id, now).unwrap();
        assert_eq!(
            request_privacy(&effects),
            Some(if mode == L2ProviderMode::Local {
                ai::L2Privacy::Local
            } else {
                ai::L2Privacy::Cloud
            })
        );
        assert!(f.inner().ai.runtime.take_track_b_v2_effects().is_empty());
    }
}

#[test]
fn other_identified_local_keeps_legacy_versioned_rank_route() {
    let mut f = Fixture::new();
    let mut cfg = config();
    cfg.local_model_identity.as_mut().unwrap().model_revision = "legacy-versioned-model".into();
    let (id, now) = cohort(&mut f, cfg);
    let effects = crate::ai_host::wake::wake(f.inner(), id, now).unwrap();
    assert_eq!(request_privacy(&effects), None);
    // The existing CandidateChangedV2 path consumes this awaiting snapshot;
    // issuing a rank additionally requires its independent versioned ownership gate.
    assert!(f.inner().ai.runtime.track_bc_awaiting_snapshot().is_none());
}

#[test]
fn native_disabled_or_stale_cohort_cannot_dispatch() {
    for stale in [false, true] {
        let mut f = Fixture::new();
        let (mut id, now) = cohort(&mut f, config());
        if stale {
            id.candidate_revision += 1;
        } else {
            let mut disabled = config();
            disabled.config_revision += 2;
            disabled.ai_enabled = false;
            f.inner().ai.runtime.process_track_b_v2(
                id,
                ai::TrackBEventV2::ConfigChanged(disabled),
                now,
            );
        }
        let effects = crate::ai_host::wake::wake(f.inner(), id, now).unwrap();
        assert_eq!(request_privacy(&effects), None);
        assert!(
            f.inner()
                .ai
                .runtime
                .take_track_b_v2_effects()
                .iter()
                .all(|(_, effect)| { !matches!(effect, TrackBEffectV2::RankRequest(_)) })
        );
    }
}
