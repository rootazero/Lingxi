#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use ai::{
    AiRuntime, DropReason, FailureCode, FinalOrigin, Generation, Intent, MAX_VOICE_TEXT_BYTES,
    PrivacyContext, ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus, ProviderUsage,
    SchedulerEffect, Source, Track, VoiceEffect, VoiceFailure, VoiceOutcome, VoicePayload,
    VoiceRejection, VoiceResource, VoiceStage, VoiceState, VoiceStats,
};
use common::*;

fn cloud_runtime() -> AiRuntime {
    AiRuntime::default().with_privacy_context(PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    })
}

fn secure_context() -> PrivacyContext {
    PrivacyContext {
        allow_cloud: false,
        secure_input: true,
        full_access: false,
    }
}

fn wake(frame: &ai::VoiceFrame) -> (Generation, u64) {
    frame
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("frame must contain WakeAt")
}

fn request(frame: &ai::VoiceFrame) -> ProviderRequest {
    frame
        .effects
        .iter()
        .find_map(|effect| match effect {
            VoiceEffect::ProviderRequest(request) => Some(request.clone()),
            _ => None,
        })
        .expect("frame must contain ProviderRequest")
}

fn explicit_request(runtime: &mut AiRuntime, text: &str, session: u64) -> ProviderRequest {
    runtime
        .request_voice_refinement(text.to_owned(), ai::SessionId::new(session))
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit voice refinement must issue ProviderRequest")
}

fn deliver(
    runtime: &mut AiRuntime,
    request: &ProviderRequest,
    status: ProviderStatus,
    output: Option<ProviderOutput>,
) {
    runtime
        .deliver(ProviderResult::new(
            request.request_id(),
            request.generation(),
            request.track(),
            status,
            output,
            ProviderUsage::default(),
        ))
        .expect("provider result must be accepted");
}

#[test]
fn voice_stats_counts_started_and_each_terminal_state() {
    let mut completed = AiRuntime::default();
    completed.apply_voice(start(1));
    completed.apply_voice(voice_input(1, 2, 10, VoicePayload::Final("完成".into())));
    let stats = completed.voice_stats();
    assert_eq!(stats.sessions_started, 1);
    assert_eq!(stats.sessions_completed, 1);
    assert_eq!(stats.sessions_cancelled, 0);
    assert_eq!(stats.sessions_failed, 0);

    let mut cancelled = AiRuntime::default();
    cancelled.apply_voice(start(1));
    cancelled.apply_voice(voice_input(1, 2, 10, VoicePayload::Cancel));
    let stats = cancelled.voice_stats();
    assert_eq!(stats.sessions_started, 1);
    assert_eq!(stats.sessions_cancelled, 1);

    let mut failed = AiRuntime::default();
    failed.apply_voice(start(1));
    failed.apply_voice(voice_input(
        1,
        2,
        10,
        VoicePayload::Fail(VoiceFailure::new(
            VoiceStage::Recognition,
            FailureCode::new("recognition_failed"),
            true,
        )),
    ));
    let stats = failed.voice_stats();
    assert_eq!(stats.sessions_started, 1);
    assert_eq!(stats.sessions_failed, 1);
}

#[test]
fn voice_stats_counts_all_final_origins() {
    let mut recognized = AiRuntime::default();
    recognized.apply_voice(start(1));
    recognized.apply_voice(voice_input(
        1,
        2,
        10,
        VoicePayload::Final("识别文本".into()),
    ));
    assert_eq!(recognized.voice_stats().finals_recognized, 1);

    let mut preview_fallback = AiRuntime::default();
    preview_fallback.apply_voice(voice_input(1, 1, 100, VoicePayload::Start));
    preview_fallback.apply_voice(voice_input(
        1,
        2,
        150,
        VoicePayload::Hypothesis("预览".into()),
    ));
    let finishing = preview_fallback.apply_voice(voice_input(1, 3, 200, VoicePayload::Finish));
    let (generation, deadline_ms) = wake(&finishing);
    preview_fallback.apply_voice(voice_input(
        1,
        4,
        deadline_ms,
        VoicePayload::TimerFired { generation },
    ));
    let stats = preview_fallback.voice_stats();
    assert_eq!(stats.finals_preview_fallback, 1);
    assert_eq!(stats.provider_timeouts, 1);

    let mut refined = cloud_runtime();
    refined.apply_voice(start(1));
    refined.apply_voice(voice_input(1, 2, 10, VoicePayload::Final("原文".into())));
    let refine_request = explicit_request(&mut refined, "原文", 1);
    deliver(
        &mut refined,
        &refine_request,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("精炼".into())),
    );
    assert_eq!(refined.voice_stats().finals_refined, 1);

    let mut fallback = cloud_runtime();
    fallback.apply_voice(start(1));
    fallback.apply_voice(voice_input(1, 2, 10, VoicePayload::Final("原文".into())));
    let fallback_request = explicit_request(&mut fallback, "原文", 1);
    deliver(
        &mut fallback,
        &fallback_request,
        ProviderStatus::Failed(FailureCode::new("model_failed")),
        None,
    );
    assert_eq!(fallback.voice_stats().refine_fallbacks, 1);
}

#[test]
fn voice_stats_saturating_add_does_not_overflow() {
    let mut stats = VoiceStats {
        sessions_started: u64::MAX,
        audio_frames: u64::MAX,
        ..VoiceStats::default()
    };

    stats.sessions_started = stats.sessions_started.saturating_add(1);
    stats.audio_frames = stats.audio_frames.saturating_add(u64::from(u32::MAX));

    assert_eq!(stats.sessions_started, u64::MAX);
    assert_eq!(stats.audio_frames, u64::MAX);
}

#[test]
fn voice_stats_counts_hypotheses_audio_and_drop_classes() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        10,
        VoicePayload::Hypothesis("你好".into()),
    ));
    runtime.apply_voice(voice_input(
        1,
        3,
        20,
        VoicePayload::Committed("你好".into()),
    ));
    let diverged = runtime.apply_voice(voice_input(
        1,
        4,
        30,
        VoicePayload::Hypothesis("世界".into()),
    ));
    assert_eq!(
        diverged.outcome,
        VoiceOutcome::Dropped(DropReason::HypothesisDiverged)
    );
    runtime.apply_voice(voice_input(
        1,
        5,
        40,
        VoicePayload::AudioProgress {
            frames: 100,
            dropped_frames: 3,
        },
    ));
    runtime.apply_voice(voice_input(
        1,
        6,
        50,
        VoicePayload::AudioProgress {
            frames: 50,
            dropped_frames: 0,
        },
    ));
    let duplicate = runtime.apply_voice(voice_input(1, 6, 60, VoicePayload::Ready));
    assert_eq!(
        duplicate.outcome,
        VoiceOutcome::Dropped(DropReason::DuplicateSequence)
    );

    let oversized = "字".repeat(MAX_VOICE_TEXT_BYTES + 1);
    let rejected = runtime.apply_voice(voice_input(1, 7, 70, VoicePayload::Hypothesis(oversized)));
    assert_eq!(
        rejected.outcome,
        VoiceOutcome::Rejected(VoiceRejection::Backpressure {
            resource: VoiceResource::VoiceText,
            limit: MAX_VOICE_TEXT_BYTES,
        })
    );

    runtime.apply_voice(voice_input(1, 8, 80, VoicePayload::Cancel));
    let stale = runtime.apply_voice(voice_input(1, 9, 90, VoicePayload::Ready));
    assert_eq!(
        stale.outcome,
        VoiceOutcome::Dropped(DropReason::AfterTerminal)
    );

    let stats = runtime.voice_stats();
    assert_eq!(stats.hypotheses_applied, 1);
    assert_eq!(stats.hypotheses_diverged, 1);
    assert_eq!(stats.audio_frames, 150);
    assert_eq!(stats.audio_frames_dropped, 3);
    assert_eq!(stats.duplicates_dropped, 1);
    assert_eq!(stats.backpressure_rejections, 1);
    assert_eq!(stats.stale_dropped, 1);
}

#[test]
fn voice_stats_counts_voice_provider_requests_cancels_failures_and_timeouts() {
    let mut cancelled = cloud_runtime();
    cancelled.apply_voice(start(1));
    let hypothesis = cancelled.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("预览".into()),
    ));
    let (generation, deadline_ms) = wake(&hypothesis);
    let issued = cancelled.apply_voice(voice_input(
        1,
        3,
        deadline_ms,
        VoicePayload::TimerFired { generation },
    ));
    assert_eq!(request(&issued).track(), Track::B);
    cancelled.apply_voice(voice_input(
        1,
        4,
        deadline_ms,
        VoicePayload::Final("终稿".into()),
    ));
    let _ = explicit_request(&mut cancelled, "终稿", 1);
    let stats = cancelled.voice_stats();
    assert_eq!(stats.provider_requests, 2);
    assert_eq!(stats.provider_cancels, 1);

    let mut failed = cloud_runtime();
    failed.apply_voice(start(1));
    failed.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("终稿".into())));
    let provider_request = explicit_request(&mut failed, "终稿", 1);
    deliver(
        &mut failed,
        &provider_request,
        ProviderStatus::Failed(FailureCode::new("provider_failed")),
        None,
    );
    assert_eq!(failed.voice_stats().provider_failures, 1);

    let mut timed_out = cloud_runtime();
    timed_out.apply_voice(start(1));
    timed_out.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("终稿".into())));
    let provider_request = explicit_request(&mut timed_out, "终稿", 1);
    deliver(
        &mut timed_out,
        &provider_request,
        ProviderStatus::TimedOut,
        None,
    );
    assert_eq!(timed_out.voice_stats().provider_timeouts, 1);
}

#[test]
fn non_voice_provider_activity_is_not_counted() {
    let mut runtime = cloud_runtime();
    let scheduled = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "键盘改写".into(),
        },
        Generation::new(1),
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
        .expect("rewrite must schedule");
    let request = runtime
        .timer_fired(generation, deadline_ms)
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("timer must issue request");
    deliver(&mut runtime, &request, ProviderStatus::TimedOut, None);

    let stats = runtime.voice_stats();
    assert_eq!(stats.provider_requests, 0);
    assert_eq!(stats.provider_timeouts, 0);
}

#[test]
fn privacy_tightening_counts_blocked_session_and_voice_cancel() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 10, VoicePayload::Final("终稿".into())));
    let issued = explicit_request(&mut runtime, "终稿", 1);
    assert_eq!(issued.source(), Source::Voice);

    let effects = runtime.update_privacy(secure_context());
    assert!(effects.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::Cancel { request_id, .. } if *request_id == issued.request_id()
    )));

    let stats = runtime.voice_stats();
    assert_eq!(
        stats.privacy_blocked, 0,
        "completed session is no longer blocked"
    );
    assert_eq!(stats.provider_cancels, 1);

    let mut active = AiRuntime::default();
    active.apply_voice(start(1));
    active.update_privacy(secure_context());
    let stats = active.voice_stats();
    assert_eq!(stats.privacy_blocked, 1);
    assert_eq!(stats.sessions_cancelled, 1);
}

#[test]
fn session_summary_reports_relative_timing_and_origin() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(voice_input(1, 1, 100, VoicePayload::Start));
    runtime.apply_voice(voice_input(
        1,
        2,
        200,
        VoicePayload::Hypothesis("文字".into()),
    ));
    runtime.apply_voice(voice_input(1, 3, 300, VoicePayload::Finish));
    let frame = runtime.apply_voice(voice_input(
        1,
        4,
        500,
        VoicePayload::Final("文字完成".into()),
    ));

    let summary = frame.summary.expect("terminal frame must have summary");
    assert_eq!(summary.duration_ms, 400);
    assert_eq!(summary.first_preview_ms, Some(100));
    assert_eq!(summary.finish_to_final_ms, Some(200));
    assert_eq!(summary.final_origin, Some(FinalOrigin::Recognized));
    assert_eq!(frame.state, VoiceState::Completed);
}

#[test]
fn voice_stats_debug_never_contains_user_text() {
    let secret = "用户秘密内容";
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis(secret.into()),
    ));

    assert!(!format!("{:?}", runtime.voice_stats()).contains(secret));
}

#[test]
fn voice_stats_tracks_peak_active_requests_across_tracks() {
    let mut runtime = cloud_runtime();
    runtime.apply_voice(start(1));

    let scheduled = runtime.dispatch_at(
        Intent::TextEntry {
            source: Source::Clipboard,
            text: "剪贴板上下文".into(),
        },
        Generation::new(1),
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
        .expect("clipboard TextEntry must schedule Track B");
    let issued = runtime.timer_fired(generation, deadline_ms);
    assert!(
        issued
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(_)))
    );

    runtime.apply_voice(voice_input(
        1,
        2,
        deadline_ms,
        VoicePayload::Final("语音终稿".into()),
    ));
    let issued_voice = explicit_request(&mut runtime, "语音终稿", 1);
    assert_eq!(issued_voice.track(), Track::C);

    assert_eq!(runtime.voice_stats().peak_active_requests, 2);
}
