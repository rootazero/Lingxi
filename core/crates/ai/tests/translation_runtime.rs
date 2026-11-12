#![allow(clippy::unwrap_used, clippy::expect_used)]

use ai::{
    AiRuntime, DeliveryOutcome, Generation, ProviderOperation, ProviderOutput, ProviderResult,
    ProviderStatus, ProviderUsage, SchedulerEffect, TranslationDeliveryOutcome, TranslationInput,
    TranslationLanguage, TranslationOutput, TranslationPhase, TranslationProviderKind,
    TranslationProviderPhase, TranslationResult,
};

fn input(provider_kind: TranslationProviderKind) -> TranslationInput {
    TranslationInput {
        source: "你好".into(),
        source_revision: 2,
        target_token: 3,
        target_language: TranslationLanguage::En,
        provider_revision: 4,
        provider_kind,
    }
}
fn runtime() -> AiRuntime {
    let mut rt = AiRuntime::default().with_privacy_context(ai::PrivacyContext {
        allow_cloud: true,
        full_access: true,
        secure_input: false,
    });
    rt.configure_translation_cloud(true, true);
    rt
}
fn requests(effects: Vec<SchedulerEffect>) -> Vec<ai::ProviderRequest> {
    effects
        .into_iter()
        .filter_map(|e| {
            if let SchedulerEffect::ProviderRequest(r) = e {
                Some(r)
            } else {
                None
            }
        })
        .collect()
}
fn issue(rt: &mut AiRuntime, kind: TranslationProviderKind) -> ai::ProviderRequest {
    rt.schedule_translation(input(kind), Generation::new(1), 0);
    requests(rt.timer_fired(Generation::new(1), 500)).remove(0)
}
fn result(r: &ai::ProviderRequest) -> ProviderResult {
    let ProviderOperation::Translation(request) = r.operation() else {
        panic!("translation operation")
    };
    ProviderResult::new(
        r.request_id(),
        r.generation(),
        r.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Translation(TranslationResult {
            request: request.clone(),
            output: TranslationOutput {
                text: "Hello".into(),
            },
        })),
        ProviderUsage::default(),
    )
}
#[test]
fn translation_debounce_and_identity() {
    let mut rt = runtime();
    rt.schedule_translation(input(TranslationProviderKind::Cloud), Generation::new(1), 0);
    assert!(requests(rt.timer_fired(Generation::new(1), 499)).is_empty());
    let r = requests(rt.timer_fired(Generation::new(1), 500)).remove(0);
    assert!(requests(rt.timer_fired(Generation::new(1), 500)).is_empty());
    for field in 0..8 {
        let mut bad = result(&r);
        let ProviderOutput::Translation(mut proof) = bad.into_output().unwrap() else {
            unreachable!()
        };
        match field {
            0 => proof.request.input.source_revision += 1,
            1 => proof.request.input.target_token += 1,
            2 => proof.request.input.target_language = TranslationLanguage::Ja,
            3 => proof.request.input.provider_revision += 1,
            4 => proof.request.input.provider_kind = TranslationProviderKind::Local,
            5 => proof.request.generation = Generation::new(2),
            6 => proof.request.request_id = ai::RequestId::new(999),
            _ => proof.request.input.source = "changed".into(),
        }
        bad = ProviderResult::new(
            r.request_id(),
            r.generation(),
            r.track(),
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Translation(proof)),
            ProviderUsage::default(),
        );
        assert!(rt.deliver(bad).unwrap().effects.is_empty());
    }
    let delivered = rt.deliver(result(&r)).unwrap();
    assert_eq!(
        delivered.outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::Applied)
    );
    assert!(
        matches!(&delivered.effects[0], SchedulerEffect::TranslationReady(v) if v.output.text == "Hello")
    );
    assert!(rt.deliver(result(&r)).is_err());
}
#[test]
fn translation_edit_cancels_and_old_result_does_not_touch_new() {
    let mut rt = runtime();
    let old = issue(&mut rt, TranslationProviderKind::Cloud);
    let mut next = input(TranslationProviderKind::Cloud);
    next.source_revision += 1;
    let effects = rt.schedule_translation(next, Generation::new(2), 700);
    assert!(effects.iter().any(|e| matches!(e, SchedulerEffect::Cancel { request_id, .. } if *request_id == old.request_id())));
    let new = requests(rt.timer_fired(Generation::new(2), 1200)).remove(0);
    assert!(rt.deliver(result(&old)).is_err());
    assert_eq!(
        rt.deliver(result(&new)).unwrap().outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::Applied)
    );
    assert!(
        rt.cancel_translation(old.request_id(), old.generation())
            .is_empty()
    );
}
#[test]
fn translation_cloud_and_local_deadlines() {
    for (kind, deadline) in [
        (TranslationProviderKind::Cloud, 20500),
        (TranslationProviderKind::Local, 120500),
    ] {
        let mut rt = runtime();
        let r = issue(&mut rt, kind);
        assert!(
            rt.timer_fired(r.generation(), deadline - 1)
                .iter()
                .all(|e| !matches!(e, SchedulerEffect::TranslationFailed { .. }))
        );
        assert!(
            rt.timer_fired(r.generation(), deadline)
                .iter()
                .any(|e| matches!(e, SchedulerEffect::TranslationFailed { .. }))
        );
        assert!(rt.deliver(result(&r)).is_err());
    }
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    let ready = TranslationProviderPhase {
        request_id: r.request_id(),
        generation: r.generation(),
        phase: TranslationPhase::Ready,
    };
    rt.translation_provider_phase(ready, 1000);
    rt.translation_provider_phase(ready, 50000);
    assert!(
        rt.timer_fired(r.generation(), 61000)
            .iter()
            .any(|e| matches!(e, SchedulerEffect::TranslationFailed { .. }))
    );
}
#[test]
fn translation_scalar_limits_and_privacy() {
    let mut rt = runtime();
    let mut i = input(TranslationProviderKind::Cloud);
    i.source = "😀".repeat(4097);
    rt.schedule_translation(i.clone(), Generation::new(1), 0);
    assert!(requests(rt.timer_fired(Generation::new(1), 500)).is_empty());
    i.source.pop();
    rt.schedule_translation(i, Generation::new(2), 500);
    let r = requests(rt.timer_fired(Generation::new(2), 1000)).remove(0);
    let ProviderOperation::Translation(proof) = r.operation() else {
        unreachable!()
    };
    let oversized = ProviderResult::new(
        r.request_id(),
        r.generation(),
        r.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Translation(TranslationResult {
            request: proof.clone(),
            output: TranslationOutput {
                text: "字".repeat(16385),
            },
        })),
        ProviderUsage::default(),
    );
    assert_eq!(
        rt.deliver(oversized).unwrap().outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::InvalidOutput)
    );
    let mut rt = AiRuntime::default();
    rt.schedule_translation(input(TranslationProviderKind::Cloud), Generation::new(1), 0);
    assert!(requests(rt.timer_fired(Generation::new(1), 500)).is_empty());
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    rt.update_privacy(ai::PrivacyContext {
        secure_input: true,
        allow_cloud: false,
        full_access: false,
    });
    assert!(rt.deliver(result(&r)).is_err());
}

#[test]
fn translation_stale_phase_and_loading_cannot_renew_deadlines() {
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    let phase = |id, generation, phase| TranslationProviderPhase {
        request_id: id,
        generation,
        phase,
    };
    assert!(
        rt.translation_provider_phase(
            phase(
                ai::RequestId::new(999),
                r.generation(),
                TranslationPhase::Ready
            ),
            1000
        )
        .is_empty()
    );
    assert!(
        rt.translation_provider_phase(
            phase(r.request_id(), Generation::new(9), TranslationPhase::Ready),
            2000
        )
        .is_empty()
    );
    rt.translation_provider_phase(
        phase(r.request_id(), r.generation(), TranslationPhase::Loading),
        120000,
    );
    assert!(
        rt.translation_provider_phase(
            phase(r.request_id(), r.generation(), TranslationPhase::Ready),
            120500
        )
        .iter()
        .any(|e| matches!(e, SchedulerEffect::TranslationFailed { .. }))
    );
    assert!(rt.deliver(result(&r)).is_err());
}
#[test]
fn translation_invalid_replacement_cancels_existing_and_secure_debounce_is_cleared() {
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    let mut invalid = input(TranslationProviderKind::Local);
    invalid.source = " ".into();
    let effects = rt.schedule_translation(invalid, Generation::new(2), 600);
    assert!(effects.iter().any(
        |e| matches!(e, SchedulerEffect::Cancel { request_id, .. } if *request_id == r.request_id())
    ));
    assert!(rt.deliver(result(&r)).is_err());
    assert!(requests(rt.timer_fired(Generation::new(2), 200000)).is_empty());
    let mut rt = runtime();
    rt.schedule_translation(input(TranslationProviderKind::Local), Generation::new(1), 0);
    rt.update_privacy(ai::PrivacyContext {
        secure_input: true,
        allow_cloud: false,
        full_access: false,
    });
    assert!(requests(rt.timer_fired(Generation::new(1), 500)).is_empty());
}
#[test]
fn translation_accepts_exact_output_bound_and_does_not_use_voice_channel() {
    let mut rt = runtime();
    let before = rt.voice_stats();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    let ProviderOperation::Translation(request) = r.operation() else {
        unreachable!()
    };
    let out = ProviderResult::new(
        r.request_id(),
        r.generation(),
        r.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Translation(TranslationResult {
            request: request.clone(),
            output: TranslationOutput {
                text: "😀".repeat(16384),
            },
        })),
        ProviderUsage::default(),
    );
    assert_eq!(
        rt.deliver(out).unwrap().outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::Applied)
    );
    assert_eq!(rt.voice_stats(), before);
}
#[test]
fn translation_stale_generation_does_not_cancel_current() {
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    assert!(
        rt.schedule_translation(
            input(TranslationProviderKind::Cloud),
            Generation::new(0),
            1000
        )
        .is_empty()
    );
    assert_eq!(
        rt.deliver(result(&r)).unwrap().outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::Applied)
    );
}

#[test]
fn translation_phase_never_dispatches_pending_request() {
    let mut rt = runtime();
    rt.schedule_translation(input(TranslationProviderKind::Local), Generation::new(1), 0);
    let phase = TranslationProviderPhase {
        request_id: ai::RequestId::new(1),
        generation: Generation::new(1),
        phase: TranslationPhase::Ready,
    };
    assert!(rt.translation_provider_phase(phase, 500).is_empty());
    assert_eq!(requests(rt.timer_fired(Generation::new(1), 500)).len(), 1);
}
#[test]
fn translation_is_canceled_by_new_keyboard_generation() {
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    let effects = rt.dispatch_at(
        ai::Intent::TextEntry {
            source: ai::Source::Keyboard,
            text: "a".into(),
        },
        Generation::new(2),
        600,
    );
    assert!(effects.iter().any(
        |e| matches!(e, SchedulerEffect::Cancel { request_id, .. } if *request_id == r.request_id())
    ));
    assert!(rt.deliver(result(&r)).is_err());
}

#[test]
fn translation_intent_uses_typed_slot_and_late_dispatch_gets_full_budget() {
    let mut rt = runtime();
    rt.dispatch_at(
        ai::Intent::Translation(input(TranslationProviderKind::Cloud)),
        Generation::new(1),
        0,
    );
    let r = requests(rt.timer_fired(Generation::new(1), 5000)).remove(0);
    assert!(matches!(r.operation(), ProviderOperation::Translation(_)));
    assert!(
        rt.timer_fired(r.generation(), 24999)
            .iter()
            .all(|e| !matches!(e, SchedulerEffect::TranslationFailed { .. }))
    );
    assert!(
        rt.timer_fired(r.generation(), 25000)
            .iter()
            .any(|e| matches!(e, SchedulerEffect::TranslationFailed { .. }))
    );
}
#[test]
fn translation_failure_is_dedicated_and_never_cloud_falls_back() {
    let mut rt = runtime();
    let r = issue(&mut rt, TranslationProviderKind::Local);
    let failed = ProviderResult::new(
        r.request_id(),
        r.generation(),
        r.track(),
        ProviderStatus::Failed(ai::FailureCode::new("local_failure")),
        None,
        ProviderUsage::default(),
    );
    let delivery = rt.deliver(failed).unwrap();
    assert_eq!(
        delivery.outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::ProviderFailed)
    );
    assert!(matches!(
        &delivery.effects[..],
        [SchedulerEffect::TranslationFailed { .. }]
    ));
    assert!(requests(rt.timer_fired(r.generation(), 200000)).is_empty());
}
#[test]
fn translation_slot_registry_does_not_compete_with_existing_track_c() {
    let mut rt = runtime();
    rt.dispatch_at(
        ai::Intent::Rewrite {
            source: ai::Source::Clipboard,
            text: "rewrite this".into(),
        },
        Generation::new(1),
        0,
    );
    let generation = rt.current_generation();
    rt.schedule_translation(input(TranslationProviderKind::Local), generation, 0);
    let both = requests(rt.timer_fired(generation, 500));
    assert_eq!(both.len(), 2);
    assert_ne!(both[0].request_id(), both[1].request_id());
    let translation = both
        .iter()
        .find(|r| matches!(r.operation(), ProviderOperation::Translation(_)))
        .unwrap();
    assert_eq!(
        rt.deliver(result(translation)).unwrap().outcome,
        DeliveryOutcome::Translation(TranslationDeliveryOutcome::Applied)
    );
}

#[test]
fn translation_privacy_change_advances_generation_even_when_permission_expands() {
    let mut rt = AiRuntime::default();
    rt.schedule_translation(input(TranslationProviderKind::Local), Generation::new(1), 0);
    let old = rt.current_generation();
    rt.update_privacy(ai::PrivacyContext {
        secure_input: false,
        allow_cloud: true,
        full_access: true,
    });
    assert!(rt.current_generation() > old);
    assert!(requests(rt.timer_fired(old, 500)).is_empty());
}

#[test]
fn translation_cloud_requires_purpose_approval_even_with_ordinary_cloud_permission() {
    let mut rt = AiRuntime::default().with_privacy_context(ai::PrivacyContext {
        allow_cloud: true,
        full_access: true,
        secure_input: false,
    });
    rt.schedule_translation(input(TranslationProviderKind::Cloud), Generation::new(1), 0);
    assert!(requests(rt.timer_fired(Generation::new(1), 500)).is_empty());
}

#[test]
fn translation_approval_is_independent_and_revocation_cancels() {
    let mut rt = AiRuntime::default();
    let ordinary = rt.privacy_context();
    assert!(!ordinary.allow_cloud && !ordinary.full_access);
    rt.configure_translation_cloud(true, true);
    assert_eq!(rt.privacy_context(), ordinary);
    let r = issue(&mut rt, TranslationProviderKind::Cloud);
    let canceled = rt.configure_translation_cloud(false, true);
    assert!(canceled.iter().any(
        |e| matches!(e, SchedulerEffect::Cancel {request_id, ..} if *request_id == r.request_id())
    ));
    assert!(rt.deliver(result(&r)).is_err());
    rt.schedule_translation(
        input(TranslationProviderKind::Cloud),
        Generation::new(2),
        600,
    );
    assert!(requests(rt.timer_fired(Generation::new(2), 1100)).is_empty());
    assert_eq!(rt.privacy_context(), ordinary);
}

#[test]
fn translation_approval_cannot_override_secure_or_missing_full_access() {
    for (approved, full_access, secure) in [
        (false, true, false),
        (true, false, false),
        (true, true, true),
    ] {
        let mut rt = AiRuntime::default().with_privacy_context(ai::PrivacyContext {
            allow_cloud: true,
            full_access: true,
            secure_input: secure,
        });
        rt.configure_translation_cloud(approved, full_access);
        rt.schedule_translation(input(TranslationProviderKind::Cloud), Generation::new(1), 0);
        assert!(requests(rt.timer_fired(Generation::new(1), 500)).is_empty());
    }
}

#[test]
fn translation_full_access_revocation_clears_pending_and_issued_work() {
    for issued in [false, true] {
        let mut rt = runtime();
        rt.schedule_translation(input(TranslationProviderKind::Cloud), Generation::new(1), 0);
        let dispatched = if issued {
            requests(rt.timer_fired(Generation::new(1), 500))
        } else {
            vec![]
        };
        let effects = rt.configure_translation_cloud(true, false);
        if issued {
            assert!(effects.iter().any(|e| matches!(e, SchedulerEffect::Cancel {request_id, ..} if *request_id == dispatched[0].request_id())));
            assert!(rt.deliver(result(&dispatched[0])).is_err());
        }
        assert!(requests(rt.timer_fired(Generation::new(1), 1000)).is_empty());
    }
}
