#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use ai::{
    AiError, AiRuntime, DropReason, Generation, Intent, PrivacyContext, ProviderOutput,
    ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage, RequestPrivacy,
    SchedulerEffect, Source, Track, VoicePayload, VoiceState,
};
use common::*;

fn cloud_ctx() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    }
}

fn secure_ctx() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: false,
        secure_input: true,
        full_access: false,
    }
}

fn local_ctx() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: false,
        secure_input: false,
        full_access: false,
    }
}

fn rewrite(text: &str) -> Intent {
    Intent::Rewrite {
        source: Source::Keyboard,
        text: text.to_owned(),
    }
}

fn wake(effects: &[SchedulerEffect]) -> (Generation, u64) {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("dispatch must schedule a timer")
}

fn request(effects: &[SchedulerEffect]) -> &ProviderRequest {
    effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("timer must issue a provider request")
}

#[test]
fn dispatch_then_tighten_then_timer_emits_no_cloud_request() {
    let mut runtime = AiRuntime::default().with_privacy_context(cloud_ctx());
    let scheduled = runtime.dispatch_at(rewrite("云端改写"), Generation::new(1), 10);
    let (generation, deadline_ms) = wake(&scheduled);

    let cancel = runtime.update_privacy(secure_ctx());
    assert!(cancel.is_empty(), "an unissued slot must not emit Cancel");
    assert!(runtime.active_requests().next().is_none());

    let first = runtime.timer_fired(generation, deadline_ms);
    let duplicate = runtime.timer_fired(generation, deadline_ms);
    assert!(first.is_empty(), "invalidated cloud timer must be silent");
    assert!(
        duplicate.is_empty(),
        "duplicate invalidated timer must be silent"
    );
    assert!(runtime.active_requests().next().is_none());
}

#[test]
fn timer_rechecks_privacy_without_update_privacy_cleanup() {
    let mut runtime = AiRuntime::default().with_privacy_context(cloud_ctx());
    let scheduled = runtime.dispatch_at(rewrite("防御复检"), Generation::new(1), 20);
    let (generation, deadline_ms) = wake(&scheduled);

    runtime = runtime.with_privacy_context(secure_ctx());
    let fired = runtime.timer_fired(generation, deadline_ms);

    assert!(
        fired.is_empty(),
        "timer must recheck current privacy itself"
    );
    assert!(runtime.active_requests().next().is_none());
    assert!(runtime.timer_fired(generation, deadline_ms).is_empty());
}

#[test]
fn secure_input_cancels_preparing_session() {
    let mut runtime = AiRuntime::default();
    let started = runtime.apply_voice(start(1));
    let before = started.generation;
    assert_eq!(frame_state(&started), &VoiceState::Preparing);

    let effects = runtime.update_privacy(secure_ctx());
    assert!(effects.is_empty());
    assert!(runtime.current_generation() > before);

    let after = runtime.apply_voice(ready(1, 2));
    assert_eq!(frame_state(&after), &VoiceState::Cancelled);
    assert!(is_dropped(&after, DropReason::AfterTerminal));
}

#[test]
fn secure_input_cancels_finalizing_session() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let finalizing = runtime.apply_voice(voice_input(1, 2, 50, VoicePayload::Finish));
    assert_eq!(frame_state(&finalizing), &VoiceState::Finalizing);

    assert!(runtime.update_privacy(secure_ctx()).is_empty());
    let after = runtime.apply_voice(voice_input(
        1,
        3,
        2_050,
        VoicePayload::TimerFired {
            generation: finalizing.generation,
        },
    ));
    assert_eq!(frame_state(&after), &VoiceState::Cancelled);
    assert!(is_dropped(&after, DropReason::AfterTerminal));
}

#[test]
fn unissued_cloud_slot_is_dropped_silently() {
    let mut runtime = AiRuntime::default().with_privacy_context(cloud_ctx());
    let scheduled = runtime.dispatch_at(rewrite("尚未发出"), Generation::new(1), 30);
    let (generation, deadline_ms) = wake(&scheduled);

    let effects = runtime.update_privacy(local_ctx());
    assert!(
        effects.is_empty(),
        "unissued cloud slot must be removed silently"
    );
    assert!(runtime.timer_fired(generation, deadline_ms).is_empty());
    assert!(runtime.active_requests().next().is_none());
}

#[test]
fn privacy_loosening_does_not_cancel_session() {
    let mut runtime = AiRuntime::default().with_privacy_context(secure_ctx());
    let started = runtime.apply_voice(start(1));

    let effects = runtime.update_privacy(cloud_ctx());
    assert!(effects.is_empty());
    assert_eq!(runtime.current_generation(), started.generation);

    let ready_frame = runtime.apply_voice(ready(1, 2));
    assert!(is_applied(&ready_frame));
    assert_eq!(frame_state(&ready_frame), &VoiceState::Capturing);
}

#[test]
fn local_only_request_survives_privacy_tightening() {
    let mut runtime = AiRuntime::default().with_privacy_context(local_ctx());
    let scheduled = runtime.dispatch_at(rewrite("本地改写"), Generation::new(1), 40);
    let (generation, deadline_ms) = wake(&scheduled);
    let issued = request(&runtime.timer_fired(generation, deadline_ms)).clone();
    assert_eq!(issued.privacy(), RequestPrivacy::LocalOnly);

    let effects = runtime.update_privacy(secure_ctx());
    assert!(!effects.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::Cancel { request_id, .. } if *request_id == issued.request_id()
    )));
    assert!(
        runtime
            .active_requests()
            .any(|request| request.request_id() == issued.request_id())
    );
    let delivered = runtime.deliver(ProviderResult::new(
        issued.request_id(),
        issued.generation(),
        issued.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("本地结果".to_owned())),
        ProviderUsage::default(),
    ));
    assert!(
        delivered.is_ok(),
        "LocalOnly request must remain deliverable"
    );
}

#[test]
fn privacy_tightening_cancels_issued_cloud_requests() {
    let mut runtime = AiRuntime::default().with_privacy_context(cloud_ctx());
    let scheduled = runtime.dispatch_at(rewrite("已发云请求"), Generation::new(1), 50);
    let (generation, deadline_ms) = wake(&scheduled);
    let issued = request(&runtime.timer_fired(generation, deadline_ms)).clone();
    assert_eq!(issued.privacy(), RequestPrivacy::CloudAllowed);

    let effects = runtime.update_privacy(local_ctx());
    assert_eq!(
        effects,
        vec![SchedulerEffect::Cancel {
            request_id: issued.request_id(),
            generation: issued.generation(),
        }]
    );
    assert!(runtime.active_requests().next().is_none());

    let result = ProviderResult::new(
        issued.request_id(),
        issued.generation(),
        issued.track(),
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("不应接收".to_owned())),
        ProviderUsage::default(),
    );
    assert_eq!(
        runtime.deliver(result),
        Err(AiError::ProviderRequestNotFound {
            request_id: issued.request_id().get(),
        })
    );
}

#[test]
fn local_voice_refinement_uses_existing_track_c_and_delivers_same_session() {
    let mut runtime = AiRuntime::default().with_privacy_context(local_ctx());
    runtime.apply_voice(start(1));
    let final_frame = runtime.apply_voice(voice_input(
        1,
        2,
        60,
        VoicePayload::Final("本机语音终稿".to_owned()),
    ));
    assert!(
        final_frame.effects.is_empty(),
        "final alone must not refine"
    );
    let effects = runtime.request_voice_refinement(
        "本机语音终稿".to_owned(),
        ai::SessionId::new(1),
        "zh-CN".to_owned(),
    );
    let issued = request(&effects).clone();
    assert_eq!(issued.privacy(), RequestPrivacy::LocalOnly);
    assert_eq!(issued.track(), Track::C);
    assert_eq!(issued.generation(), final_frame.generation);
    assert_eq!(issued.input(), Some("本机语音终稿"));
    assert_eq!(issued.locale(), Some("zh-CN"));
    assert_eq!(runtime.active_requests().count(), 1);
    assert!(
        runtime
            .request_voice_refinement(
                "本机语音终稿".to_owned(),
                ai::SessionId::new(1),
                "zh-CN".to_owned(),
            )
            .is_empty()
    );
    let delivered = runtime
        .deliver_voice(ProviderResult::new(
            issued.request_id(),
            issued.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("本机精炼终稿".to_owned())),
            ProviderUsage::default(),
        ))
        .unwrap();
    assert_eq!(delivered.session_id, Some(ai::SessionId::new(1)));
    assert_eq!(delivered.final_text.unwrap().text, "本机精炼终稿");
}

#[test]
fn secure_voice_refinement_remains_blocked_for_local_and_cloud() {
    for (allow_cloud, full_access) in [(false, false), (false, true), (true, false), (true, true)] {
        let mut runtime = AiRuntime::default().with_privacy_context(PrivacyContext {
            allow_cloud,
            secure_input: true,
            full_access,
        });
        runtime.apply_voice(start(1));
        runtime.apply_voice(voice_input(
            1,
            2,
            60,
            VoicePayload::Final("安全终稿".to_owned()),
        ));
        assert!(
            runtime
                .request_voice_refinement(
                    "安全终稿".to_owned(),
                    ai::SessionId::new(1),
                    "und".to_owned(),
                )
                .is_empty()
        );
        assert!(runtime.active_requests().next().is_none());
    }
}

#[test]
fn secure_tightening_cancels_local_voice_request_without_resurrection() {
    let mut runtime = AiRuntime::default().with_privacy_context(local_ctx());
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        60,
        VoicePayload::Final("本机终稿".to_owned()),
    ));
    let effects = runtime.request_voice_refinement(
        "本机终稿".to_owned(),
        ai::SessionId::new(1),
        "und".to_owned(),
    );
    let issued = request(&effects).clone();
    assert_eq!(issued.privacy(), RequestPrivacy::LocalOnly);
    assert_eq!(
        runtime.update_privacy(secure_ctx()),
        vec![SchedulerEffect::Cancel {
            request_id: issued.request_id(),
            generation: issued.generation(),
        }]
    );
    assert!(runtime.update_privacy(local_ctx()).is_empty());
    assert!(
        runtime
            .request_voice_refinement(
                "本机终稿".to_owned(),
                ai::SessionId::new(1),
                "und".to_owned(),
            )
            .is_empty()
    );
    assert!(matches!(
        runtime.deliver(ProviderResult::new(
            issued.request_id(),
            issued.generation(),
            Track::C,
            ProviderStatus::Succeeded,
            Some(ProviderOutput::Text("迟到".to_owned())),
            ProviderUsage::default(),
        )),
        Err(AiError::ProviderRequestNotFound { .. })
    ));
}

#[test]
fn privacy_tightening_cancels_voice_final_cloud_request() {
    let mut runtime = AiRuntime::default().with_privacy_context(cloud_ctx());
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        60,
        VoicePayload::Final("语音终稿".to_owned()),
    ));
    let issued = runtime
        .request_voice_refinement(
            "语音终稿".to_owned(),
            ai::SessionId::new(1),
            "und".to_owned(),
        )
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit voice refinement must issue Track C");
    assert_eq!(issued.track(), Track::C);
    assert_eq!(issued.privacy(), RequestPrivacy::CloudAllowed);

    let effects = runtime.update_privacy(local_ctx());
    assert!(effects.contains(&SchedulerEffect::Cancel {
        request_id: issued.request_id(),
        generation: issued.generation(),
    }));

    let result = ProviderResult::new(
        issued.request_id(),
        issued.generation(),
        Track::C,
        ProviderStatus::TimedOut,
        None,
        ProviderUsage::default(),
    );
    assert_eq!(
        runtime.deliver(result),
        Err(AiError::ProviderRequestNotFound {
            request_id: issued.request_id().get(),
        })
    );
}
