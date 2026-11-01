#![allow(clippy::expect_used, clippy::unwrap_used)]

mod common;

use ai::{AiRuntime, PrivacyContext, SchedulerEffect, VoiceEffect, VoicePayload};
use common::{frame_state, start, voice_input};

fn cloud_runtime() -> AiRuntime {
    AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    })
}

#[test]
fn voice_preview_does_not_schedule_continuation() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));

    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        100,
        VoicePayload::Hypothesis("preview".to_owned()),
    ));

    assert_eq!(frame.preview.as_deref(), Some("preview"));
    assert!(frame.effects.iter().all(|effect| {
        !matches!(effect, ai::VoiceEffect::ProviderRequest(_))
            && !matches!(effect, ai::VoiceEffect::WakeAt { .. })
    }));
    assert!(matches!(frame_state(&frame), ai::VoiceState::Capturing));
}

#[test]
fn voice_preview_timer_has_no_provider_request() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        100,
        VoicePayload::Hypothesis("preview".to_owned()),
    ));

    let generation = frame.generation;
    let effects = runtime.timer_fired(generation, 200);
    assert!(
        effects
            .iter()
            .all(|effect| { !matches!(effect, SchedulerEffect::ProviderRequest(_)) })
    );
}

#[test]
fn committed_and_finalizing_transcripts_only_schedule_the_recognition_timeout() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    let committed = runtime.apply_voice(voice_input(
        1,
        2,
        100,
        VoicePayload::Committed("stable".into()),
    ));
    assert_eq!(committed.preview.as_deref(), Some("stable"));
    assert!(committed.effects.is_empty());

    let finishing = runtime.apply_voice(voice_input(1, 3, 200, VoicePayload::Finish));
    let updated = runtime.apply_voice(voice_input(
        1,
        4,
        300,
        VoicePayload::Hypothesis("stable final".into()),
    ));
    for frame in [&finishing, &updated] {
        assert_eq!(frame.effects.len(), 1);
        assert!(
            matches!(frame.effects[0], VoiceEffect::WakeAt { deadline_ms, .. }
            if deadline_ms == 200 + ai::VOICE_FINAL_TIMEOUT_MS)
        );
    }
    let completed = runtime.apply_voice(voice_input(
        1,
        5,
        400,
        VoicePayload::Final("stable final".into()),
    ));
    assert_eq!(completed.final_text.unwrap().text, "stable final");
    assert!(completed.effects.is_empty());
    assert!(
        runtime
            .timer_fired(updated.generation, 200 + ai::VOICE_FINAL_TIMEOUT_MS)
            .iter()
            .all(|effect| !matches!(effect, SchedulerEffect::ProviderRequest(_)))
    );
    assert!(runtime.continuation().is_none());
    assert_eq!(runtime.voice_stats().provider_requests, 0);
}
