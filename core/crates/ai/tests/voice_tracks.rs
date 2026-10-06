#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use ai::{
    AiRuntime, DropReason, FailureCode, FinalOrigin, Generation, Intent, IntentKind,
    PrivacyContext, ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage,
    RequestPrivacy, SchedulerEffect, Source, Track, VoiceEffect, VoiceFailure, VoiceOutcome,
    VoicePayload, VoiceStage, VoiceState,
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
            Some(request.clone())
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
        .request_voice_refinement(text.to_owned(), ai::SessionId::new(1))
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
    let effects = runtime.request_voice_refinement("新 final".into(), ai::SessionId::new(1));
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
fn voice_hypothesis_and_committed_schedule_track_b_wakeups() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));

    let hypothesis = runtime.apply_voice(voice_input(
        1,
        2,
        100,
        VoicePayload::Hypothesis("假说".into()),
    ));
    assert!(
        hypothesis
            .effects
            .iter()
            .any(|effect| matches!(effect, VoiceEffect::WakeAt { .. }))
    );

    let committed = runtime.apply_voice(voice_input(
        1,
        3,
        200,
        VoicePayload::Committed("已确认".into()),
    ));
    assert!(
        committed
            .effects
            .iter()
            .any(|effect| matches!(effect, VoiceEffect::WakeAt { .. }))
    );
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

#[test]
fn voice_track_b_cancel_reclaims_issued_request_and_rejects_late_result() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let scheduled = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("取消前预览".into()),
    ));
    let (generation, deadline_ms) = scheduled
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .unwrap();
    let issued = voice_provider_request(&runtime.apply_voice(voice_input(
        1,
        3,
        deadline_ms,
        VoicePayload::TimerFired { generation },
    )))
    .unwrap();

    let cancelled = runtime.apply_voice(voice_input(1, 4, deadline_ms, VoicePayload::Cancel));
    assert!(cancelled.effects.iter().any(|effect| matches!(
        effect,
        VoiceEffect::CancelRequest { request_id, .. } if *request_id == issued.request_id()
    )));
    assert!(runtime.active_requests().next().is_none());
    assert_eq!(
        runtime.deliver(ProviderResult::new(
            issued.request_id(),
            issued.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("迟到结果".into())),
            ProviderUsage::default(),
        )),
        Err(ai::AiError::ProviderRequestNotFound {
            request_id: issued.request_id().get(),
        })
    );

    runtime.apply_voice(start(2));
    let next = runtime.apply_voice(voice_input(
        2,
        2,
        deadline_ms,
        VoicePayload::Hypothesis("下一会话".into()),
    ));
    assert!(
        next.effects
            .iter()
            .any(|effect| matches!(effect, VoiceEffect::WakeAt { .. }))
    );
}

#[test]
fn voice_track_b_failure_reclaims_issued_request_and_rejects_late_result() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let scheduled = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("失败前预览".into()),
    ));
    let (generation, deadline_ms) = scheduled
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .unwrap();
    let issued = voice_provider_request(&runtime.apply_voice(voice_input(
        1,
        3,
        deadline_ms,
        VoicePayload::TimerFired { generation },
    )))
    .unwrap();

    let failed = runtime.apply_voice(voice_input(
        1,
        4,
        deadline_ms,
        VoicePayload::Fail(VoiceFailure::new(
            VoiceStage::Host,
            FailureCode::new("host_error"),
            true,
        )),
    ));
    assert!(failed.effects.iter().any(|effect| matches!(
        effect,
        VoiceEffect::CancelRequest { request_id, .. } if *request_id == issued.request_id()
    )));
    assert!(runtime.active_requests().next().is_none());
    assert_eq!(
        runtime.deliver(ProviderResult::new(
            issued.request_id(),
            issued.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("迟到结果".into())),
            ProviderUsage::default(),
        )),
        Err(ai::AiError::ProviderRequestNotFound {
            request_id: issued.request_id().get(),
        })
    );
}

#[test]
fn voice_track_b_privacy_cancellation_reclaims_issued_request_and_rejects_late_result() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let scheduled = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("隐私前预览".into()),
    ));
    let (generation, deadline_ms) = scheduled
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .unwrap();
    let issued = voice_provider_request(&runtime.apply_voice(voice_input(
        1,
        3,
        deadline_ms,
        VoicePayload::TimerFired { generation },
    )))
    .unwrap();

    let frame = runtime.set_privacy_context(PrivacyContext {
        allow_cloud: false,
        secure_input: true,
        full_access: false,
    });
    assert_eq!(frame_state(&frame), &VoiceState::Cancelled);
    assert!(frame.effects.iter().any(|effect| matches!(
        effect,
        VoiceEffect::CancelRequest { request_id, .. } if *request_id == issued.request_id()
    )));
    assert!(runtime.active_requests().next().is_none());
    assert_eq!(
        runtime.deliver(ProviderResult::new(
            issued.request_id(),
            issued.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("迟到结果".into())),
            ProviderUsage::default(),
        )),
        Err(ai::AiError::ProviderRequestNotFound {
            request_id: issued.request_id().get(),
        })
    );
}
#[test]
fn voice_track_b_preview_replacement_cancels_old_issued_request() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));

    let first = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("第一次预览".into()),
    ));
    let (first_generation, first_deadline) = first
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("first hypothesis must schedule Track B");
    let first_request = voice_provider_request(&runtime.apply_voice(voice_input(
        1,
        3,
        first_deadline,
        VoicePayload::TimerFired {
            generation: first_generation,
        },
    )))
    .expect("first timer must issue Track B");

    let replacement = runtime.apply_voice(voice_input(
        1,
        4,
        first_deadline + 1,
        VoicePayload::Hypothesis("第二次预览".into()),
    ));
    assert!(replacement.effects.iter().any(|effect| {
        matches!(effect, VoiceEffect::CancelRequest { request_id, .. }
            if *request_id == first_request.request_id())
    }));
    assert_eq!(runtime.active_requests().count(), 0);

    let (second_generation, second_deadline) = replacement
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("replacement hypothesis must schedule new Track B");
    let second = runtime.apply_voice(voice_input(
        1,
        5,
        second_deadline,
        VoicePayload::TimerFired {
            generation: second_generation,
        },
    ));
    let second_request = voice_provider_request(&second).expect("new timer must issue Track B");
    assert_ne!(first_request.request_id(), second_request.request_id());
    assert_eq!(
        runtime
            .active_requests()
            .map(|request| request.request_id())
            .collect::<Vec<_>>(),
        vec![second_request.request_id()]
    );

    assert_eq!(
        runtime.deliver(ProviderResult::new(
            first_request.request_id(),
            first_request.generation(),
            Track::B,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("迟到旧结果".into())),
            ProviderUsage::default(),
        )),
        Err(ai::AiError::ProviderRequestNotFound {
            request_id: first_request.request_id().get(),
        })
    );
}

#[test]
fn voice_track_b_timer_issues_one_text_entry_request() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("内容".into()),
    ));
    let (wake_generation, deadline_ms) = frame
        .effects
        .iter()
        .find_map(|effect| {
            if let VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } = effect
            {
                Some((*generation, *deadline_ms))
            } else {
                None
            }
        })
        .expect("Hypothesis must emit WakeAt");

    let fired = runtime.apply_voice(voice_input(
        1,
        3,
        deadline_ms,
        VoicePayload::TimerFired {
            generation: wake_generation,
        },
    ));
    let request = voice_provider_request(&fired).expect("timer must issue Track B request");
    assert_eq!(request.track(), Track::B);
    assert_eq!(request.intent(), Some(IntentKind::TextEntry));
    assert_eq!(request.source(), Source::Voice);
    assert_eq!(request.input(), Some("内容"));
    assert_eq!(request.privacy(), RequestPrivacy::LocalOnly);

    let duplicate = runtime.apply_voice(voice_input(
        1,
        4,
        deadline_ms,
        VoicePayload::TimerFired {
            generation: wake_generation,
        },
    ));
    assert!(voice_provider_request(&duplicate).is_none());

    let stale_generation = Generation::new(wake_generation.get().saturating_sub(1));
    let stale = runtime.apply_voice(voice_input(
        1,
        5,
        deadline_ms,
        VoicePayload::TimerFired {
            generation: stale_generation,
        },
    ));
    assert!(voice_provider_request(&stale).is_none());
    assert_eq!(
        stale.outcome,
        VoiceOutcome::Dropped(DropReason::TimerEarlyOrStale)
    );
}
