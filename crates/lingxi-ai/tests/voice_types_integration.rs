#![allow(clippy::unwrap_used, clippy::expect_used)]

mod common;
use common::*;
use lingxi_ai::{
    AiRuntime, DropReason, FinalOrigin, Generation, VoicePayload, VoiceRejection, VoiceResource,
    VoiceState, MAX_VOICE_TEXT_BYTES,
};

fn over_limit_text() -> String {
    "中".repeat(MAX_VOICE_TEXT_BYTES / '中'.len_utf8() + 1)
}

#[test]
fn text_limit_counts_utf8_bytes_not_chars() {
    let ch = '中';
    let count_at_limit = MAX_VOICE_TEXT_BYTES / ch.len_utf8();
    let mut at_limit: String = std::iter::repeat_n(ch, count_at_limit).collect();
    at_limit.push_str(&"a".repeat(MAX_VOICE_TEXT_BYTES - at_limit.len()));
    assert_eq!(at_limit.len(), MAX_VOICE_TEXT_BYTES);

    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis(at_limit.clone()),
    ));
    assert!(is_applied(&frame), "text at limit must be accepted");

    let over = at_limit + "中";
    assert!(over.len() > MAX_VOICE_TEXT_BYTES);
    let mut second = AiRuntime::default();
    let started = second.apply_voice(start(1));
    let rejected = second.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis(over),
    ));
    assert!(is_rejected(
        &rejected,
        VoiceRejection::Backpressure {
            resource: VoiceResource::VoiceText,
            limit: MAX_VOICE_TEXT_BYTES,
        },
    ));
    assert_eq!(rejected.generation, started.generation);
    assert!(matches!(frame_state(&rejected), VoiceState::Preparing));

    let retry = second.apply_voice(voice_input(
        1,
        2,
        1,
        VoicePayload::Hypothesis("可重试".into()),
    ));
    assert!(is_applied(&retry), "rejection must not consume sequence");
}

#[test]
fn committed_and_final_also_enforce_text_limit_without_side_effects() {
    let over = over_limit_text();
    let rejection = VoiceRejection::Backpressure {
        resource: VoiceResource::VoiceText,
        limit: MAX_VOICE_TEXT_BYTES,
    };

    let mut committed_runtime = AiRuntime::default();
    let started = committed_runtime.apply_voice(start(1));
    let committed = committed_runtime.apply_voice(voice_input(
        1,
        2,
        10,
        VoicePayload::Committed(over.clone()),
    ));
    assert!(is_rejected(&committed, rejection));
    assert_eq!(committed.generation, started.generation);
    assert!(matches!(frame_state(&committed), VoiceState::Preparing));
    assert!(is_applied(&committed_runtime.apply_voice(voice_input(
        1,
        2,
        11,
        VoicePayload::Committed("有效".into()),
    ))));

    let mut final_runtime = AiRuntime::default();
    let started = final_runtime.apply_voice(start(1));
    let final_frame = final_runtime.apply_voice(voice_input(
        1,
        2,
        20,
        VoicePayload::Final(over),
    ));
    assert!(is_rejected(&final_frame, rejection));
    assert_eq!(final_frame.generation, started.generation);
    assert!(matches!(frame_state(&final_frame), VoiceState::Preparing));
    let retry = final_runtime.apply_voice(voice_input(
        1,
        2,
        21,
        VoicePayload::Final("最终文本".into()),
    ));
    assert!(is_applied(&retry));
    assert!(matches!(frame_state(&retry), VoiceState::Completed));
}

#[test]
fn empty_final_after_normalization_yields_failed() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        25,
        VoicePayload::Final("\r\n \t".into()),
    ));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Failed(_)));
    assert!(
        frame.final_text.is_none(),
        "failed final must not carry FinalText"
    );
    if let VoiceState::Failed(failure) = frame_state(&frame) {
        assert_eq!(failure.code.as_str(), "empty_final");
        assert_eq!(failure.stage, lingxi_ai::VoiceStage::Recognition);
        assert!(failure.recoverable);
    }
    let summary = frame.summary.expect("terminal frame needs summary");
    assert_eq!(summary.duration_ms, 25);
    assert_eq!(summary.final_origin, None);
}

#[test]
fn valid_final_yields_completed_with_recognized_origin() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(voice_input(1, 1, 10, VoicePayload::Start));
    let preview = runtime.apply_voice(voice_input(
        1,
        2,
        20,
        VoicePayload::Hypothesis("旧假设".into()),
    ));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        40,
        VoicePayload::Final(" 你好世界 ".into()),
    ));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    assert_eq!(frame.generation.get(), preview.generation.get() + 1);
    assert!(frame.preview.is_none());
    let final_text = frame.final_text.as_ref().expect("must carry FinalText");
    assert_eq!(final_text.text, "你好世界");
    assert_eq!(final_text.origin, FinalOrigin::Recognized);
    let summary = frame.summary.expect("terminal frame needs summary");
    assert_eq!(summary.first_preview_ms, Some(10));
    assert_eq!(summary.finish_to_final_ms, None);
    assert_eq!(summary.duration_ms, 30);
    assert_eq!(summary.final_origin, Some(FinalOrigin::Recognized));
}

#[test]
fn second_final_on_same_session_is_dropped_after_terminal() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Final("完成".into()),
    ));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Final("重复".into()),
    ));
    assert!(is_dropped(&frame, DropReason::AfterTerminal));
    assert!(frame.final_text.is_none());
    assert!(frame.summary.is_none());
}

#[test]
fn hypothesis_preview_none_when_unchanged() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    let first = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("你好".into()),
    ));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Hypothesis("你好".into()),
    ));
    assert!(is_applied(&frame));
    assert_eq!(frame.generation, first.generation);
    assert!(
        frame.preview.is_none(),
        "unchanged preview must be None in frame"
    );
}

#[test]
fn committed_growth_clears_diverged_hypothesis_and_sets_preview_to_committed() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Hypothesis("ABC".into()),
    ));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        0,
        VoicePayload::Committed("ABCD".into()),
    ));
    assert!(is_applied(&frame));
    assert_eq!(frame.preview.as_deref(), Some("ABCD"));
}

#[test]
fn final_in_capturing_may_replace_committed_without_prefix_check() {
    let mut runtime = AiRuntime::default();
    runtime.apply_voice(start(1));
    runtime.apply_voice(voice_input(
        1,
        2,
        5,
        VoicePayload::Committed("错误前缀".into()),
    ));
    let frame = runtime.apply_voice(voice_input(
        1,
        3,
        10,
        VoicePayload::Final("权威结果".into()),
    ));
    assert!(is_applied(&frame));
    assert!(matches!(frame_state(&frame), VoiceState::Completed));
    assert_eq!(
        frame.final_text.as_ref().map(|text| text.text.as_str()),
        Some("权威结果")
    );
}

#[test]
fn backpressure_uses_utf8_byte_length_and_fixed_generation() {
    let mut runtime = AiRuntime::default();
    let started = runtime.apply_voice(start(1));
    let frame = runtime.apply_voice(voice_input(
        1,
        2,
        0,
        VoicePayload::Final(over_limit_text()),
    ));
    assert_eq!(frame.generation, Generation::new(1));
    assert_eq!(frame.generation, started.generation);
}
