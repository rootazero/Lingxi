#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, DropReason, FinalOrigin, Generation, Intent, Source, VOICE_FINAL_TIMEOUT_MS,
    VoiceEffect, VoicePayload, VoiceState,
};

fn finish(session_id: u64, seq: u64, now_ms: u64) -> lingxi_ai::VoiceInput {
    voice_input(session_id, seq, now_ms, VoicePayload::Finish)
}
fn timer_fired(session_id: u64, seq: u64, now_ms: u64, r#gen: Generation) -> lingxi_ai::VoiceInput {
    voice_input(
        session_id,
        seq,
        now_ms,
        VoicePayload::TimerFired { generation: r#gen },
    )
}
fn wake_info(frame: &lingxi_ai::VoiceFrame) -> Option<(Generation, u64)> {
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
    // D1: wake_gen is captured BEFORE advance_generation().
    // start(1) advances gen 0→1; finish captures wake_gen=1 before its own advance 1→2.
    assert_eq!(
        wake_gen.get(),
        1,
        "wake_gen must be the generation before Finish's advance_generation"
    );
    // The frame's generation is post-advance, i.e., wake_gen + 1.
    assert_eq!(
        frame.generation.get(),
        wake_gen.get() + 1,
        "frame.generation must be wake_gen + 1 (post-advance)"
    );
    assert_eq!(deadline, 1000 + VOICE_FINAL_TIMEOUT_MS);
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
    // D1: assert Finish frame's wake_gen matches pre-advance generation.
    // start: gen 0→1; Hypothesis: gen 1→2; Finish captures wake_gen=2 before advance 2→3.
    assert_eq!(
        wake_gen.get(),
        2,
        "wake_gen must be generation before Finish's advance_generation"
    );
    assert_eq!(
        f.generation.get(),
        wake_gen.get() + 1,
        "Finish frame.generation must be wake_gen + 1"
    );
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

    // D2: assert Finish frame's wake_gen and generation before keyboard bump.
    // start: gen 0→1; Hypothesis: gen 1→2; Finish captures wake_gen=2 before advance 2→3.
    assert_eq!(
        wake_gen.get(),
        2,
        "wake_gen must be generation before Finish's advance_generation"
    );
    assert_eq!(
        f.generation.get(),
        wake_gen.get() + 1,
        "Finish frame.generation must be wake_gen + 1"
    );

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

    // D2: assert final frame generation. Keyboard dispatch_at(gen=wake_gen+1) does NOT
    // advance the voice runtime's self.generation (it only updates scheduler.last_dispatch_key).
    // Timer firing advances voice.gen 3→4; terminal_frame then advances 4→5.
    // So final frame.generation = wake_gen + 3 (= 5), not wake_gen + 1 (= 3).
    // The keyboard generation is preserved as the "bumped" baseline for intent deduplication;
    // the final voice frame reflects voice-path advances beyond it.
    assert_eq!(
        frame.generation.get(),
        wake_gen.get() + 3,
        "final frame.generation = wake_gen + 3 (timer + terminal_frame advances)"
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
