#![allow(clippy::expect_used, clippy::unwrap_used)]

mod common;

use ai::{
    AiRuntime, DropReason, PrivacyContext, ProviderOutput, ProviderResult, ProviderStatus,
    ProviderUsage, Track, VoiceOutcome, VoicePayload,
};
use common::{start, voice_input};

fn cloud_runtime() -> AiRuntime {
    AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    })
}
fn request(frame: &ai::VoiceFrame) -> ai::ProviderRequest {
    frame
        .effects
        .iter()
        .find_map(|effect| match effect {
            ai::VoiceEffect::ProviderRequest(request) => Some(request.as_ref().clone()),
            _ => None,
        })
        .expect("voice refinement must issue a request")
}

#[test]
fn voice_delivery_uses_request_generation_and_session_identity() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("raw".to_owned())));
    let requested = request(&runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    )));

    let stale_generation = runtime
        .deliver_voice(ProviderResult::new(
            requested.request_id(),
            ai::Generation::new(requested.generation().get() + 1),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("refined".to_owned())),
            ProviderUsage::default(),
        ))
        .expect("stale generation must be represented as a frame");
    assert_eq!(
        stale_generation.outcome,
        VoiceOutcome::Dropped(DropReason::StaleGeneration)
    );
    assert!(stale_generation.final_text.is_none());

    runtime.apply_voice(start(2));
    let stale_session = runtime
        .deliver_voice(ProviderResult::new(
            requested.request_id(),
            requested.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("refined".to_owned())),
            ProviderUsage::default(),
        ))
        .expect("matching identity is still available for delivery");
    assert_eq!(
        stale_session.outcome,
        VoiceOutcome::Dropped(DropReason::StaleSession)
    );
    assert!(stale_session.final_text.is_none());

    let unknown = runtime.deliver_voice(ProviderResult::new(
        ai::RequestId::new(999),
        requested.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("refined".to_owned())),
        ProviderUsage::default(),
    ));
    assert!(unknown.is_err());
}

#[test]
fn voice_cancel_all_cancels_every_outstanding_voice_request() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("raw".to_owned())));
    let requested = request(&runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    )));

    let cancelled = runtime.apply_voice(voice_input(1, 4, 0, VoicePayload::Cancel));
    assert!(cancelled.effects.iter().any(|effect| {
        matches!(
            effect,
            ai::VoiceEffect::CancelRequest { request_id, .. }
                if *request_id == requested.request_id()
        )
    }));
    assert!(
        cancelled
            .effects
            .iter()
            .all(|effect| !matches!(effect, ai::VoiceEffect::ProviderRequest(_)))
    );

    let late = runtime.deliver_voice(ProviderResult::new(
        requested.request_id(),
        requested.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("refined".to_owned())),
        ProviderUsage::default(),
    ));
    assert!(matches!(
        late,
        Err(ai::AiError::ProviderRequestNotFound { request_id })
            if request_id == requested.request_id().get()
    ));
}

#[test]
fn voice_track_c_delivery_effects_are_not_exposed_as_keyboard_scheduler_effects() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("raw".to_owned())));
    let request = request(&runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    )));
    let frame = runtime
        .deliver_voice(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("refined".to_owned())),
            ProviderUsage::default(),
        ))
        .expect("delivery must succeed");

    assert!(frame.final_text.is_some());
    assert!(frame.effects.iter().all(|effect| {
        !matches!(effect, ai::VoiceEffect::ProviderRequest(_))
            && !matches!(effect, ai::VoiceEffect::CancelRequest { .. })
    }));
    assert!(!frame.effects.iter().any(|effect| {
        matches!(effect, ai::VoiceEffect::ProviderRequest(request) if request.track() == Track::B)
    }));
}
