#![allow(clippy::expect_used, clippy::unwrap_used)]

mod common;
use ai::{
    AiRuntime, PrivacyContext, ProviderRequest, Track, VoiceOutcome, VoicePayload, VoiceState,
};
use common::{frame_state, start, voice_input};

fn cloud_runtime() -> AiRuntime {
    AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    })
}
fn request(frame: &ai::VoiceFrame) -> Option<ProviderRequest> {
    frame.effects.iter().find_map(|effect| match effect {
        ai::VoiceEffect::ProviderRequest(request) => Some(request.as_ref().clone()),
        _ => None,
    })
}

#[test]
fn voice_refine_payload_is_only_valid_for_completed_session_with_raw_final() {
    let mut idle = cloud_runtime();
    let idle_frame = idle.apply_voice(voice_input(
        1,
        1,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(!matches!(idle_frame.outcome, VoiceOutcome::Applied));
    assert!(request(&idle_frame).is_none());

    let mut capturing = cloud_runtime();
    capturing.apply_voice(start(1));
    let capturing_frame = capturing.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(!matches!(capturing_frame.outcome, VoiceOutcome::Applied));
    assert!(request(&capturing_frame).is_none());

    let mut failed = cloud_runtime();
    failed.apply_voice(start(1));
    failed.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Fail(ai::VoiceFailure::new(
            ai::VoiceStage::Recognition,
            ai::FailureCode::new("failed"),
            true,
        )),
    ));
    let failed_frame = failed.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(!matches!(failed_frame.outcome, VoiceOutcome::Applied));
    assert!(request(&failed_frame).is_none());

    let mut cancelled = cloud_runtime();
    cancelled.apply_voice(start(1));
    cancelled.apply_voice(voice_input(1, 2, 0, VoicePayload::Cancel));
    let cancelled_frame = cancelled.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(!matches!(cancelled_frame.outcome, VoiceOutcome::Applied));
    assert!(request(&cancelled_frame).is_none());

    let mut completed = cloud_runtime();
    completed.apply_voice(start(1));
    completed.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("raw".to_owned())));
    let completed_frame = completed.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(matches!(
        frame_state(&completed_frame),
        VoiceState::Completed
    ));
    assert!(!completed_frame.is_terminal());
    assert!(request(&completed_frame).is_some());

    let different_text = completed.apply_voice(voice_input(
        1,
        4,
        0,
        VoicePayload::Refine {
            text: "different".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(!matches!(different_text.outcome, VoiceOutcome::Applied));
    assert!(request(&different_text).is_none());

    let mismatch = completed.apply_voice(voice_input(
        2,
        4,
        0,
        VoicePayload::Refine {
            text: "raw".to_owned(),
            locale: "en-US".to_owned(),
        },
    ));
    assert!(!matches!(mismatch.outcome, VoiceOutcome::Applied));
    assert!(request(&mismatch).is_none());
}

#[test]
fn voice_refine_payload_preserves_bcp47_locale() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Final("bonjour".to_owned()),
    ));

    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "bonjour".to_owned(),
            locale: "fr-FR".to_owned(),
        },
    ));
    let request = request(&frame).expect("refinement must issue a request");

    assert_eq!(request.track(), Track::C);
    assert_eq!(request.locale(), Some("fr-FR"));
    assert!(!frame.is_terminal());
}
