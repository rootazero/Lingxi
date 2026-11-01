#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use ai::{
    AiRuntime, FailureCode, FinalOrigin, Generation, Intent, IntentKind, PrivacyContext,
    ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage, RequestPrivacy,
    SchedulerEffect, Source, Track, VoiceEffect, VoiceOutcome, VoicePayload,
};
use common::*;

fn cloud_rt() -> AiRuntime {
    AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    })
}

fn voice_provider_request(frame: &ai::VoiceFrame) -> Option<ProviderRequest> {
    frame.effects.iter().find_map(|effect| {
        if let VoiceEffect::ProviderRequest(request) = effect {
            Some(request.as_ref().clone())
        } else {
            None
        }
    })
}

fn final_ready(delivery: &ai::Delivery) -> Option<&ai::FinalText> {
    delivery.effects.iter().find_map(|effect| {
        if let SchedulerEffect::FinalReady { final_text, .. } = effect {
            Some(final_text)
        } else {
            None
        }
    })
}

fn explicit_voice_request(runtime: &mut AiRuntime, text: &str) -> ProviderRequest {
    runtime
        .request_voice_refinement(text.to_owned(), ai::SessionId::new(1), "und".to_owned())
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit refinement must issue Track C request")
}

#[test]
fn voice_final_does_not_trigger_track_c_implicitly() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));

    let frame = runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("识别文本".into())));
    assert!(voice_provider_request(&frame).is_none());
    assert_eq!(frame.final_text.unwrap().origin, FinalOrigin::Recognized);
}

#[test]
fn explicit_voice_refinement_issues_track_c() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("识别文本".into())));
    let request = explicit_voice_request(&mut runtime, "识别文本");

    assert_eq!(request.track(), Track::C);
    assert_eq!(request.input(), Some("识别文本"));
    assert_eq!(request.intent(), Some(IntentKind::Rewrite));
    assert_eq!(request.source(), Source::Voice);
    assert_eq!(request.privacy(), RequestPrivacy::CloudAllowed);
}

#[test]
fn repeated_final_refinement_preserves_the_original_track_c_request() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("原始".into())));
    let request = explicit_voice_request(&mut runtime, "原始");

    let duplicate = runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Refine {
            text: "原始".into(),
            locale: "und".into(),
        },
    ));
    assert_eq!(
        duplicate.outcome,
        VoiceOutcome::Rejected(ai::VoiceRejection::InvalidState)
    );
    assert!(duplicate.effects.is_empty());
    assert!(
        runtime
            .request_voice_refinement("原始".into(), ai::SessionId::new(1), "und".into())
            .is_empty()
    );

    let frame = runtime
        .deliver_voice(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("精炼后".into())),
            ProviderUsage::default(),
        ))
        .expect("duplicate must not cancel the original request");
    assert_eq!(frame.final_text.unwrap().text, "精炼后");
    assert!(
        runtime
            .request_voice_refinement("原始".into(), ai::SessionId::new(1), "und".into())
            .is_empty()
    );
}

#[test]
fn cancelled_final_refinement_cannot_restart_until_a_new_session() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("原始".into())));
    let request = explicit_voice_request(&mut runtime, "原始");
    let cancelled = runtime.apply_voice(voice_input(1, 3, 0, VoicePayload::Cancel));
    assert!(cancelled.effects.iter().any(|effect| {
        matches!(effect, VoiceEffect::CancelRequest { request_id, .. }
            if *request_id == request.request_id())
    }));
    assert!(
        runtime
            .request_voice_refinement("原始".into(), ai::SessionId::new(1), "und".into())
            .is_empty()
    );

    runtime.apply_voice(start(2));
    runtime.apply_voice(voice_input(2, 2, 0, VoicePayload::Final("原始".into())));
    let effects =
        runtime.request_voice_refinement("原始".into(), ai::SessionId::new(2), "und".into());
    assert_eq!(effects.len(), 1);
    assert!(matches!(&effects[0], SchedulerEffect::ProviderRequest(next)
        if next.track() == Track::C && next.request_id() != request.request_id()));
}

#[test]
fn voice_final_replaces_issued_track_c_and_emits_cancel() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    let scheduled = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "旧请求".into(),
        },
        Generation::new(2),
        0,
    );
    let (generation, deadline_ms) = scheduled
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("old Track C must schedule");
    let old_request = runtime
        .timer_fired(generation, deadline_ms)
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("old Track C must issue");

    runtime.apply_voice(voice_input(
        1,
        2,
        deadline_ms,
        VoicePayload::Final("新 final".into()),
    ));
    let effects = runtime.request_voice_refinement(
        "新 final".into(),
        ai::SessionId::new(1),
        "und".to_owned(),
    );
    let replacement = effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit refinement must issue Track C");

    assert_eq!(replacement.track(), Track::C);
    assert!(effects.iter().any(|effect| {
        matches!(effect, SchedulerEffect::Cancel { request_id, .. }
            if *request_id == old_request.request_id())
    }));
}

#[test]
fn voice_final_local_only_skips_refinement_and_is_recognized() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));

    let frame = runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("本地文本".into())));

    assert!(voice_provider_request(&frame).is_none());
    let final_text = frame.final_text.as_ref().expect("must carry FinalText");
    assert_eq!(final_text.origin, FinalOrigin::Recognized);
    assert_eq!(final_text.text, "本地文本");
}

#[test]
fn voice_track_c_result_yields_final_ready_with_refined_origin() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("原始".into())));
    let request = explicit_voice_request(&mut runtime, "原始");

    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("精炼后".into())),
            ProviderUsage::default(),
        ))
        .expect("deliver must succeed");

    assert_eq!(
        delivery.outcome,
        ai::DeliveryOutcome::Voice(VoiceOutcome::Applied)
    );
    let final_text = final_ready(&delivery).expect("must emit FinalReady");
    assert_eq!(final_text.origin, FinalOrigin::Refined);
    assert_eq!(final_text.text, "精炼后");
}

#[test]
fn voice_track_c_failure_restores_phone_before_privacy_sanitization() {
    let original = "请联系 13800000000";
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final(original.into())));
    let request = explicit_voice_request(&mut runtime, original);

    assert!(!request.input().unwrap().contains("13800000000"));
    assert!(request.input().unwrap().contains("[REDACTED]"));

    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Track::C,
            ProviderStatus::Failed(FailureCode::new("model_error")),
            None,
            ProviderUsage::default(),
        ))
        .expect("failed result must be delivered");

    let final_text = final_ready(&delivery).expect("must emit fallback FinalReady");
    assert_eq!(final_text.origin, FinalOrigin::RefineFallback);
    assert_eq!(final_text.text, original);
}

#[test]
fn voice_track_c_timeout_restores_phone_before_privacy_sanitization() {
    let original = "请联系 13800000000";
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Final(original.into())));
    let request = explicit_voice_request(&mut runtime, original);

    assert!(!request.input().unwrap().contains("13800000000"));
    assert!(request.input().unwrap().contains("[REDACTED]"));

    let delivery = runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            Track::C,
            ProviderStatus::TimedOut,
            None,
            ProviderUsage::default(),
        ))
        .expect("timed-out result must be delivered");

    let final_text = final_ready(&delivery).expect("must emit fallback FinalReady");
    assert_eq!(final_text.origin, FinalOrigin::RefineFallback);
    assert_eq!(final_text.text, original);
}

#[test]
fn voice_track_c_pending_blocks_track_b_wakeup_without_blocking_preview() {
    let mut runtime = cloud_rt();
    runtime.apply_voice(start(1));
    let scheduled = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "待处理".into(),
        },
        Generation::new(2),
        0,
    );
    assert!(
        scheduled
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. }))
    );

    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        50,
        VoicePayload::Hypothesis("仍更新 preview".into()),
    ));

    assert_eq!(frame.preview.as_deref(), Some("仍更新 preview"));
    assert!(
        !frame
            .effects
            .iter()
            .any(|effect| matches!(effect, VoiceEffect::WakeAt { .. }))
    );
}
