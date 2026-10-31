#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;

use ai::{
    AiRuntime, DropReason, FailureCode, Generation, Intent, PrivacyContext, ProviderOutput,
    ProviderResult, ProviderStatus, ProviderUsage, SchedulerEffect, Source, Track, VoiceFailure,
    VoicePayload, VoiceRejection, VoiceStage, VoiceState,
};
use common::*;

#[test]
fn start_opens_preparing_state() {
    let mut runtime = AiRuntime::default();
    let frame = runtime.apply_voice(start(1));

    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
    assert_eq!(frame.session_id.map(|id| id.get()), Some(1));
    assert_eq!(frame.generation, Generation::new(1));
}

#[test]
fn second_start_while_active_is_session_busy() {
    let mut runtime = AiRuntime::default();
    let started = runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(start(2));

    assert!(is_rejected(&frame, VoiceRejection::SessionBusy));
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
    assert_eq!(frame.session_id.map(|id| id.get()), Some(1));
    assert_eq!(frame.generation, started.generation);
}

#[test]
fn repeated_start_for_active_session_checks_sequence_first() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));

    let duplicate = runtime.apply_voice(start(1));
    assert!(is_dropped(&duplicate, DropReason::DuplicateSequence));

    let newer = runtime.apply_voice(voice_input(1, 2, 0, VoicePayload::Start));
    assert!(is_rejected(&newer, VoiceRejection::InvalidState));
}

#[test]
fn same_and_lower_ids_after_terminal_are_stale() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(5));
    runtime.apply_voice(cancel(5, 2));

    let same = runtime.apply_voice(start(5));
    assert!(is_dropped(&same, DropReason::AfterTerminal));
    let lower = runtime.apply_voice(start(3));
    assert!(is_dropped(&lower, DropReason::StaleSession));
}

#[test]
fn larger_start_replaces_tombstone_without_reusing_id() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(cancel(1, 2));

    let frame = runtime.apply_voice(start(2));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
    assert_eq!(frame.session_id.map(|id| id.get()), Some(2));
}

#[test]
fn dispose_releases_tombstone_and_returns_idle() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(cancel(1, 2));

    let duplicate = runtime.apply_voice(dispose(1, 2));
    assert!(is_dropped(&duplicate, DropReason::DuplicateSequence));

    let frame = runtime.apply_voice(dispose(1, 3));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Idle));
    assert_eq!(frame.session_id, None);

    let stale = runtime.apply_voice(ready(1, 4));
    assert!(is_dropped(&stale, DropReason::StaleSession));
}

#[test]
fn dispose_on_active_session_is_invalid_state() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(dispose(1, 2));

    assert!(is_rejected(&frame, VoiceRejection::InvalidState));
    assert!(matches!(frame_state(&frame), VoiceState::Preparing));
}

#[test]
fn duplicate_and_out_of_order_sequences_are_dropped() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));

    let duplicate = runtime.apply_voice(ready(1, 1));
    assert!(is_dropped(&duplicate, DropReason::DuplicateSequence));
    assert!(matches!(frame_state(&duplicate), VoiceState::Preparing));

    let ready_frame = runtime.apply_voice(ready(1, 3));
    assert!(is_applied(&ready_frame));
    assert!(matches!(frame_state(&ready_frame), VoiceState::Capturing));

    let out_of_order = runtime.apply_voice(ready(1, 2));
    assert!(is_dropped(&out_of_order, DropReason::DuplicateSequence));
    assert!(matches!(frame_state(&out_of_order), VoiceState::Capturing));
}

#[test]
fn rejected_event_does_not_consume_sequence() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(ready(1, 2));

    let rejected = runtime.apply_voice(ready(1, 3));
    assert!(is_rejected(&rejected, VoiceRejection::InvalidState));

    let cancelled = runtime.apply_voice(cancel(1, 3));
    assert!(is_applied(&cancelled));
    assert!(matches!(frame_state(&cancelled), VoiceState::Cancelled));
}

#[test]
fn audio_progress_moves_preparing_to_capturing_without_generation_bump() {
    let mut runtime = AiRuntime::default();
    let started = runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        25,
        VoicePayload::AudioProgress {
            frames: 480,
            dropped_frames: 3,
        },
    ));

    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Capturing));
    assert_eq!(frame.generation, started.generation);
}

#[test]
fn cancel_is_terminal_and_carries_summary() {
    let mut runtime = AiRuntime::default();
    let started = runtime.apply_voice(voice_input(1, 1, 10, VoicePayload::Start));
    let frame = runtime.apply_voice(voice_input(1, 2, 35, VoicePayload::Cancel));

    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Cancelled));
    assert_eq!(frame.generation.get(), started.generation.get() + 1);
    assert_eq!(
        frame
            .summary
            .expect("terminal frame needs summary")
            .duration_ms,
        25
    );
    assert!(frame.final_text.is_none());

    let late = runtime.apply_voice(voice_input(1, 3, 40, VoicePayload::Final("迟到".into())));
    assert!(is_dropped(&late, DropReason::AfterTerminal));
}

#[test]
fn invalid_failure_is_rejected_without_consuming_sequence() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let invalid = VoiceFailure::new(VoiceStage::Host, FailureCode::new("Bad Code"), false);
    let rejected = runtime.apply_voice(voice_input(1, 2, 10, VoicePayload::Fail(invalid)));
    assert!(is_rejected(&rejected, VoiceRejection::InvalidFailure));
    assert!(matches!(frame_state(&rejected), VoiceState::Preparing));

    let valid = VoiceFailure::new(VoiceStage::Host, FailureCode::new("host_error"), true);
    let failed = runtime.apply_voice(voice_input(1, 2, 15, VoicePayload::Fail(valid.clone())));
    assert!(is_applied(&failed));
    assert_eq!(frame_state(&failed), &VoiceState::Failed(valid));
    assert!(failed.summary.is_some());
    assert!(failed.final_text.is_none());
}

#[test]
fn committed_regression_is_rejected_without_state_change() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        5,
        VoicePayload::Committed("你好世界".into()),
    ));
    let before = runtime.current_generation();
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        10,
        VoicePayload::Committed("你好".into()),
    ));

    assert!(is_rejected(&frame, VoiceRejection::CommittedRegression));
    assert!(matches!(frame_state(&frame), VoiceState::Capturing));
    assert_eq!(frame.generation, before);
    assert!(frame.preview.is_none());
}

#[test]
fn equal_committed_is_applied_without_generation_bump() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let first = runtime.apply_voice(voice_input(1, 2, 5, VoicePayload::Committed("你好".into())));
    let repeated =
        runtime.apply_voice(voice_input(1, 3, 8, VoicePayload::Committed("你好".into())));

    assert!(is_applied(&repeated));
    assert_eq!(repeated.generation, first.generation);
    assert!(repeated.preview.is_none());
}

#[test]
fn divergent_hypothesis_is_dropped_without_consuming_sequence() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(1, 2, 5, VoicePayload::Committed("你好".into())));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        10,
        VoicePayload::Hypothesis("世界".into()),
    ));
    assert!(is_dropped(&frame, DropReason::HypothesisDiverged));

    let corrected = runtime.apply_voice(voice_input(
        1,
        3,
        12,
        VoicePayload::Hypothesis("你好世界".into()),
    ));
    assert!(is_applied(&corrected));
    assert_eq!(corrected.preview.as_deref(), Some("你好世界"));
}

#[test]
fn changed_hypothesis_advances_generation_and_sets_preview() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let first = runtime.apply_voice(voice_input(
        1,
        2,
        5,
        VoicePayload::Hypothesis("你好世界".into()),
    ));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        8,
        VoicePayload::Hypothesis("你好世界啊".into()),
    ));

    assert!(is_applied(&frame));
    assert!(frame.generation > first.generation);
    assert_eq!(frame.preview.as_deref(), Some("你好世界啊"));
}

#[test]
fn dispatch_after_voice_bump_uses_host_key_only_for_dedup() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let voice_frame = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("语音先推进".into()),
    ));
    assert_eq!(voice_frame.generation, Generation::new(2));

    let first = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "第一版".into(),
        },
        Generation::new(1),
        0,
    );
    assert!(first.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::WakeAt { generation, .. } if *generation == Generation::new(3)
    )));
    assert_eq!(runtime.current_generation(), Generation::new(3));

    let duplicate = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "重复键".into(),
        },
        Generation::new(1),
        1,
    );
    assert_eq!(
        duplicate,
        vec![SchedulerEffect::Noop {
            generation: Generation::new(3),
        }]
    );
    assert_eq!(runtime.current_generation(), Generation::new(3));

    let next = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "第二版".into(),
        },
        Generation::new(2),
        2,
    );
    assert!(next.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::WakeAt { generation, .. } if *generation == Generation::new(4)
    )));
    assert_eq!(runtime.current_generation(), Generation::new(4));
}

#[test]
fn keyboard_timer_survives_voice_generation_bump() {
    let mut runtime = AiRuntime::default();
    let effects = runtime.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "原文".into(),
        },
        Generation::new(1),
        0,
    );
    let (keyboard_generation, deadline_ms) = effects
        .iter()
        .find_map(|effect| match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => Some((*generation, *deadline_ms)),
            _ => None,
        })
        .expect("rewrite should schedule a wake");

    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("语音测试".into()),
    ));
    let global_generation = runtime
        .apply_voice(voice_input(
            1,
            3,
            0,
            VoicePayload::Hypothesis("语音测试扩展".into()),
        ))
        .generation;
    assert!(global_generation > keyboard_generation);

    let fired = runtime.timer_fired(keyboard_generation, deadline_ms);
    assert!(fired.iter().any(|effect| matches!(
        effect,
        SchedulerEffect::ProviderRequest(request) if request.track() == Track::C
    )));
}

// ─── Task 9: Stale session delivery ───────────────────────────────────────

#[test]
fn voice_rewrite_result_after_new_session_is_stale_session() {
    use ai::{DeliveryOutcome, VoiceOutcome};
    // 旧会话 Track C 精炼已发出，新会话 Start 后结果到达 → Dropped(StaleSession)
    let ctx = PrivacyContext {
        allow_cloud: true,
        secure_input: false,
        full_access: true,
    };
    let mut rt = AiRuntime::default().with_privacy_context(ctx);
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(1, 2, 0, VoicePayload::Final("识别文本".into())));
    let refine_req = rt
        .request_voice_refinement("识别文本".into(), ai::SessionId::new(1), "und".to_owned())
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("explicit refinement must issue request");

    // 开启新会话
    rt.apply_voice(dispose(1, 3));
    rt.apply_voice(start(2));

    // 旧请求结果到达
    let result = ProviderResult::new(
        refine_req.request_id(),
        refine_req.generation(),
        Track::C,
        ProviderStatus::Succeeded,
        Some(ProviderOutput::Text("精炼后".into())),
        ProviderUsage::default(),
    );
    let delivery = rt.deliver(result).expect("must return Ok(Dropped)");
    assert!(
        matches!(
            delivery.outcome,
            DeliveryOutcome::Voice(VoiceOutcome::Dropped(DropReason::StaleSession))
        ),
        "old session result must be StaleSession, got {:?}",
        delivery.outcome
    );
    assert!(
        !delivery.effects.iter().any(|e| matches!(
            e,
            SchedulerEffect::ProviderRequest(r) if r.request_id() == refine_req.request_id()
        )),
        "stale result must not re-emit ProviderRequest"
    );
}
