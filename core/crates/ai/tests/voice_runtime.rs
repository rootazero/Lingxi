#![allow(clippy::expect_used, clippy::unwrap_used)]

mod common;

use ai::{AiRuntime, SchedulerEffect, VoicePayload};
use common::{frame_state, start, voice_input};

#[test]
fn voice_preview_does_not_schedule_continuation() {
    let mut runtime = AiRuntime::default();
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
    let mut runtime = AiRuntime::default();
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
