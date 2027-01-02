#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use ai::{
    AiRuntime, DropReason, FinalOrigin, Generation, Intent, Source, VOICE_FINAL_TIMEOUT_MS,
    VoiceEffect, VoicePayload, VoiceState,
};
use common::*;

fn finish(session_id: u64, seq: u64, now_ms: u64) -> ai::VoiceInput {
    voice_input(session_id, seq, now_ms, VoicePayload::Finish)
}
fn timer_fired(session_id: u64, seq: u64, now_ms: u64, r#gen: Generation) -> ai::VoiceInput {
    voice_input(
        session_id,
        seq,
        now_ms,
        VoicePayload::TimerFired { generation: r#gen },
    )
}
fn wake_info(frame: &ai::VoiceFrame) -> Option<(Generation, u64)> {
    frame.effects.iter().find_map(|e| {
        if let VoiceEffect::WakeAt {
            generation,
            deadline_ms,
        } = e
        {
            Some((*generation, *deadline_ms))
        } else {
            None
        }
    })
}

#[test]
fn finish_emits_wake_at_with_correct_deadline() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let frame = rt.apply_voice(finish(1, 2, 1000));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Finalizing));
    let (wake_gen, deadline) = wake_info(&frame).expect("Finish must emit WakeAt");
    // Finish does not advance generation; the wake carries the current generation.
    // start(1) advances gen 0→1 and Finish preserves gen 1.
    assert_eq!(wake_gen.get(), 1);
    assert_eq!(frame.generation, wake_gen);
    assert_eq!(deadline, 1000 + VOICE_FINAL_TIMEOUT_MS);
}

#[test]
fn repeated_finish_keeps_the_first_deadline() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("原始预览".into()),
    ));
    let first = rt.apply_voice(finish(1, 3, 100));
    let (wake_gen, deadline) = wake_info(&first).unwrap();
    let repeated = rt.apply_voice(finish(1, 4, 500));
    assert!(is_applied(&repeated));
    assert!(repeated.effects.is_empty());
    assert!(repeated.preview.is_none());
    assert!(matches!(frame_state(&repeated), VoiceState::Finalizing));
    assert_eq!(repeated.generation, first.generation);
    let duplicate = rt.apply_voice(finish(1, 4, 501));
    assert!(is_dropped(&duplicate, DropReason::DuplicateSequence));
    let old = rt.apply_voice(finish(1, 2, 502));
    assert!(is_dropped(&old, DropReason::DuplicateSequence));

    let terminal = rt.apply_voice(timer_fired(1, 5, deadline, wake_gen));
    assert!(is_applied(&terminal));
    assert_eq!(terminal.final_text.as_ref().unwrap().text, "原始预览");
    assert_eq!(
        terminal.final_text.as_ref().unwrap().origin,
        FinalOrigin::PreviewFallback
    );
    assert_eq!(
        terminal.summary.as_ref().unwrap().finish_to_final_ms,
        Some(VOICE_FINAL_TIMEOUT_MS)
    );
    let late = rt.apply_voice(voice_input(
        1,
        6,
        deadline + 1,
        VoicePayload::Final("迟到".into()),
    ));
    assert!(is_dropped(&late, DropReason::AfterTerminal));
    assert!(late.final_text.is_none());

    // A preview arriving before the original deadline may advance generation, but never moves
    // the deadline or causes a repeated Finish to emit another wake.
    let mut with_preview = AiRuntime::default();
    with_preview.apply_voice(start(2));
    let first = with_preview.apply_voice(finish(2, 2, 100));
    let (first_gen, first_deadline) = wake_info(&first).unwrap();
    let preview = with_preview.apply_voice(voice_input(
        2,
        3,
        200,
        VoicePayload::Hypothesis("补充预览".into()),
    ));
    let (preview_gen, preview_deadline) = wake_info(&preview).unwrap();
    assert!(preview_gen > first_gen);
    assert_eq!(preview_deadline, first_deadline);
    let repeated = with_preview.apply_voice(finish(2, 4, 300));
    assert!(is_applied(&repeated));
    assert!(repeated.effects.is_empty());
    assert_eq!(wake_info(&repeated), None);
}

fn runtime_with_preview() -> AiRuntime {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("预览".into()),
    ));
    rt
}

fn assert_final_timeout(frame: &ai::VoiceFrame) {
    assert!(is_applied(frame));
    assert!(
        matches!(frame_state(frame), VoiceState::Failed(f) if f.code.as_str() == "final_timeout")
    );
    assert!(frame.final_text.is_none());
    assert!(frame.summary.as_ref().unwrap().final_origin.is_none());
}

#[test]
fn cloud_first_finish_owns_deadline() {
    let mut rt = runtime_with_preview();
    let first = rt.apply_voice(voice_input(1, 3, 100, VoicePayload::FinishCloud));
    let (generation, deadline) = wake_info(&first).unwrap();
    assert_eq!(deadline, 20100);
    let repeated = rt.apply_voice(finish(1, 4, 500));
    assert!(is_applied(&repeated));
    assert!(repeated.effects.is_empty());
    let early = rt.apply_voice(timer_fired(1, 5, 2100, generation));
    assert!(is_dropped(&early, DropReason::TimerEarlyOrStale));
    let terminal = rt.apply_voice(timer_fired(1, 6, deadline, generation));
    assert_final_timeout(&terminal);
    assert_eq!(terminal.summary.unwrap().finish_to_final_ms, Some(20000));

    rt.apply_voice(start(2));
    let next = rt.apply_voice(voice_input(2, 2, 20200, VoicePayload::FinishCloud));
    let (next_generation, next_deadline) = wake_info(&next).unwrap();
    assert_ne!(next_generation, generation);
    let old = rt.apply_voice(timer_fired(1, 7, next_deadline, generation));
    assert!(is_dropped(&old, DropReason::StaleSession));
    let stale = rt.apply_voice(timer_fired(2, 3, next_deadline, generation));
    assert!(is_dropped(&stale, DropReason::TimerEarlyOrStale));
    assert_final_timeout(&rt.apply_voice(timer_fired(2, 4, next_deadline, next_generation)));
}

#[test]
fn local_model_timeout_rejects_preview_while_system_keeps_it() {
    for policy in [VoicePayload::FinishLocalModel, VoicePayload::Finish] {
        let mut rt = runtime_with_preview();
        let first = rt.apply_voice(voice_input(1, 3, 100, policy.clone()));
        let (generation, deadline) = wake_info(&first).unwrap();
        assert_eq!(deadline, 2100);
        let repeated = rt.apply_voice(voice_input(1, 4, 500, VoicePayload::FinishCloud));
        assert!(repeated.effects.is_empty());
        let terminal = rt.apply_voice(timer_fired(1, 5, deadline, generation));
        if policy == VoicePayload::Finish {
            let text = terminal.final_text.unwrap();
            assert_eq!(text.origin, FinalOrigin::PreviewFallback);
            assert_eq!(text.text, "预览");
        } else {
            assert_final_timeout(&terminal);
        }
    }
}

#[test]
fn final_before_timer_respects_first_deadline() {
    for (policy, deadline) in [
        (VoicePayload::Finish, 2100),
        (VoicePayload::FinishLocalModel, 2100),
        (VoicePayload::FinishCloud, 20100),
    ] {
        for now in [deadline - 1, deadline, deadline + 1] {
            let mut rt = runtime_with_preview();
            let first = rt.apply_voice(voice_input(1, 3, 100, policy.clone()));
            let (generation, _) = wake_info(&first).unwrap();
            let terminal =
                rt.apply_voice(voice_input(1, 4, now, VoicePayload::Final("终稿".into())));
            if now < deadline {
                let text = terminal.final_text.unwrap();
                assert_eq!(text.origin, FinalOrigin::Recognized);
                assert_eq!(text.text, "终稿");
            } else if policy == VoicePayload::Finish {
                assert_eq!(
                    terminal.final_text.unwrap().origin,
                    FinalOrigin::PreviewFallback
                );
            } else {
                assert_final_timeout(&terminal);
            }
            let late = rt.apply_voice(timer_fired(1, 5, now.max(deadline), generation));
            assert!(is_dropped(&late, DropReason::AfterTerminal));
            assert!(late.final_text.is_none());
        }
    }
}

#[test]
fn cloud_deadline_saturates() {
    let mut rt = runtime_with_preview();
    let first = rt.apply_voice(voice_input(1, 3, u64::MAX - 1, VoicePayload::FinishCloud));
    assert_eq!(wake_info(&first).unwrap().1, u64::MAX);
}

#[test]
fn finalizing_timeout_with_preview_yields_preview_fallback() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("语音识别文本".into()),
    ));
    let f = rt.apply_voice(finish(1, 3, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    // start: gen 0→1; Hypothesis: gen 1→2; Finish preserves gen 2.
    assert_eq!(wake_gen.get(), 2);
    assert_eq!(f.generation, wake_gen);
    // Timeout at deadline; timer carries wake_gen=2, matching session.wake_generation.
    let frame = rt.apply_voice(timer_fired(1, 4, deadline, r#wake_gen));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    let ft = frame
        .final_text
        .as_ref()
        .expect("PreviewFallback must carry FinalText");
    assert_eq!(ft.origin, FinalOrigin::PreviewFallback);
    assert_eq!(ft.text, "语音识别文本"); // normalize_final 后
    assert!(frame.summary.is_some(), "terminal frame must carry summary");
}

#[test]
fn finalizing_timeout_without_preview_yields_failed_final_timeout() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1)); // 无 Hypothesis，preview = committed = ""
    let f = rt.apply_voice(finish(1, 2, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    let frame = rt.apply_voice(timer_fired(1, 3, deadline, r#wake_gen));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Failed(_)));
    assert!(frame.final_text.is_none());
    if let VoiceState::Failed(vf) = frame_state(&frame) {
        assert_eq!(vf.code.as_str(), "final_timeout");
        assert!(vf.recoverable);
    }
}

#[test]
fn deadline_does_not_extend_when_preview_changes_in_finalizing() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let f = rt.apply_voice(finish(1, 2, 0));
    let (_, original_deadline) = wake_info(&f).unwrap();
    // Finalizing 中收到 Hypothesis，preview 变化，发出新 WakeAt，但 deadline 不变
    let f2 = rt.apply_voice(voice_input(
        1,
        3,
        100,
        VoicePayload::Hypothesis("新内容".into()),
    ));
    let (_, new_deadline) = wake_info(&f2).expect("new WakeAt must be emitted");
    assert_eq!(
        new_deadline, original_deadline,
        "deadline must not extend on preview change"
    );
}

#[test]
fn early_timer_is_dropped_timer_early_or_stale() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    let f = rt.apply_voice(finish(1, 2, 1000));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    // 提早触发（now_ms < deadline）
    let frame = rt.apply_voice(timer_fired(1, 3, deadline - 1, wake_gen));
    assert!(is_dropped(&frame, DropReason::TimerEarlyOrStale));
    assert!(
        matches!(frame_state(&frame), VoiceState::Finalizing),
        "state must not change"
    );
}

#[test]
fn duplicate_timer_after_completion_is_dropped() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("完成内容".into()),
    ));
    let f = rt.apply_voice(finish(1, 3, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();
    // Final 先到达，会话已完成
    rt.apply_voice(voice_input(1, 4, 0, VoicePayload::Final("真实结果".into())));
    // 迟到的 timer 应 Dropped(AfterTerminal) 或 Dropped(TimerEarlyOrStale)
    let frame = rt.apply_voice(timer_fired(1, 5, deadline, r#wake_gen));
    assert!(
        is_dropped(&frame, DropReason::AfterTerminal)
            || is_dropped(&frame, DropReason::TimerEarlyOrStale),
        "late timer after Final must be dropped"
    );
}

#[test]
fn keyboard_bump_does_not_block_final_timeout() {
    // 语音进入 Finalizing，WakeAt{generation: G_voice}；
    // 键盘操作推进全局 generation；
    // timer_fired(G_voice, deadline) 仍应触发超时降级。
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("等待 final".into()),
    ));
    let f = rt.apply_voice(finish(1, 3, 0));
    let (wake_gen, deadline) = wake_info(&f).unwrap();

    // start: gen 0→1; Hypothesis: gen 1→2; Finish preserves gen 2.
    assert_eq!(wake_gen.get(), 2);
    assert_eq!(f.generation, wake_gen);

    // 键盘 dispatch_at 推进全局 generation（键盘 generation > wake_gen）
    rt.dispatch_at(
        Intent::Rewrite {
            source: Source::Keyboard,
            text: "键盘输入".into(),
        },
        Generation::new(wake_gen.get() + 1),
        50,
    );

    // 以原 wake_gen 触发语音超时 timer，仍应降级为 PreviewFallback
    let frame = rt.apply_voice(timer_fired(1, 4, deadline, r#wake_gen));
    assert!(
        is_applied(&frame),
        "voice timeout must fire despite keyboard generation bump"
    );
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    let ft = frame
        .final_text
        .as_ref()
        .expect("must carry PreviewFallback");
    assert_eq!(ft.origin, FinalOrigin::PreviewFallback);

    // Timer firing is a generation point; Finish itself was not.
    assert_eq!(
        frame.generation.get(),
        wake_gen.get() + 2,
        "timeout frame must advance once beyond the keyboard-adjusted generation"
    );
}

// D3: Seriously-late timer — now_ms >> deadline_ms, generation correct, session still
// in Finalizing (no Final and no prior timer has sealed the session).
// The timer must fire normally and yield PreviewFallback, with no side effects.
#[test]
fn seriously_late_timer_in_finalizing_fires_preview_fallback() {
    let mut rt = AiRuntime::default();
    rt.apply_voice(start(1));
    rt.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("语音预览".into()),
    ));
    let f = rt.apply_voice(finish(1, 3, 500));
    let (wake_gen, deadline) = wake_info(&f).expect("Finish must emit WakeAt");

    // now_ms is 1000 ms AFTER deadline — session is still in Finalizing.
    let very_late_now = deadline + 1000;
    let frame = rt.apply_voice(timer_fired(1, 4, very_late_now, r#wake_gen));

    assert!(
        is_applied(&frame),
        "correct-generation but seriously-late timer must fire"
    );
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    let ft = frame
        .final_text
        .as_ref()
        .expect("PreviewFallback must be present");
    assert_eq!(ft.origin, FinalOrigin::PreviewFallback);
    assert_eq!(ft.text, "语音预览");
    assert!(frame.summary.is_some(), "terminal frame must carry summary");
}
