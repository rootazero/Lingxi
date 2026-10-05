//! 语音类型与 final 规范化的测试。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    FailureCode, FinalOrigin, MAX_FAILURE_CODE_BYTES, SessionSummary, VoiceFailure, VoiceOutcome,
    VoiceRejection, VoiceStage, VoiceState, VoiceStats, normalize_final,
};

#[test]
fn failure_code_accepts_only_short_snake_ascii() {
    assert_eq!(
        FailureCode::new("asr_unavailable").as_str(),
        "asr_unavailable"
    );
    assert!(FailureCode::new("a1_b2").is_valid());
    for bad in ["", "Upper", "has space", "dash-code", "中文", "tab\t"] {
        assert!(!FailureCode::new(bad).is_valid(), "{bad:?}");
    }
    assert!(FailureCode::new("a".repeat(MAX_FAILURE_CODE_BYTES)).is_valid());
    assert!(!FailureCode::new("a".repeat(MAX_FAILURE_CODE_BYTES + 1)).is_valid());
}

#[test]
fn voice_state_partitions_active_and_terminal() {
    let failed = VoiceState::Failed(VoiceFailure {
        stage: VoiceStage::Host,
        code: FailureCode::new("x"),
        recoverable: false,
    });
    let active = [
        VoiceState::Preparing,
        VoiceState::Capturing,
        VoiceState::Finalizing,
    ];
    let terminal = [VoiceState::Completed, VoiceState::Cancelled, failed];
    assert!(active.iter().all(|s| s.is_active() && !s.is_terminal()));
    assert!(terminal.iter().all(|s| s.is_terminal() && !s.is_active()));
    assert!(!VoiceState::Idle.is_active() && !VoiceState::Idle.is_terminal());
}

#[test]
fn normalize_trims_unicode_whitespace_and_unifies_newlines() {
    assert_eq!(
        normalize_final("\u{3000} 你好\r\n世界\r! \u{2003}"),
        "你好\n世界\n!"
    );
}

#[test]
fn normalize_keeps_newline_and_tab_but_drops_other_controls() {
    assert_eq!(normalize_final("a\tb\u{0}c\u{7}d\u{85}e\nf"), "a\tbcde\nf");
}

#[test]
fn normalize_preserves_punctuation_width_case_and_inner_spaces() {
    let text = "Hello,  ＡＢＣ，世界。OK";
    assert_eq!(normalize_final(text), text);
}

#[test]
fn normalize_is_idempotent_and_whitespace_only_becomes_empty() {
    for text in [" \r\n a \u{1}\r\n ", "\u{3000}\t\n", "x"] {
        let once = normalize_final(text);
        assert_eq!(normalize_final(&once), once);
    }
    assert_eq!(normalize_final("\u{3000}\t\r\n\u{0}"), "");
}

// Extra: VoiceStats default
#[test]
fn voice_stats_default_is_zero() {
    let stats = VoiceStats::default();
    assert_eq!(stats.sessions_started, 0);
    assert_eq!(stats.sessions_completed, 0);
    assert_eq!(stats.audio_frames, 0);
    assert_eq!(stats.audio_frames_dropped, 0);
}

// Extra: FinalOrigin is Copy
#[test]
fn final_origin_is_copy() {
    fn _assert_copy<T: Copy>() {}
    _assert_copy::<FinalOrigin>();
}

// Extra: VoiceRejection is Copy (F-1 fix)
#[test]
fn voice_rejection_is_copy() {
    fn _assert_copy<T: Copy>() {}
    _assert_copy::<VoiceRejection>();
}

// Extra: VoiceOutcome is Copy (N-1 fix)
#[test]
fn voice_outcome_is_copy() {
    fn _assert_copy<T: Copy>() {}
    _assert_copy::<VoiceOutcome>();
}

// Extra: SessionSummary does not impl Default
#[test]
fn session_summary_constructs() {
    let s = SessionSummary {
        first_preview_ms: Some(100),
        finish_to_final_ms: Some(50),
        duration_ms: 150,
        final_origin: Some(FinalOrigin::Recognized),
    };
    assert_eq!(s.duration_ms, 150);
}

// Extra: VoiceOutcome variants construct
#[test]
fn voice_outcome_variants() {
    use lingxi_ai::VoiceOutcome;
    let _applied = VoiceOutcome::Applied;
    let _dropped = VoiceOutcome::Dropped(lingxi_ai::DropReason::DuplicateSequence);
    let _rejected = VoiceOutcome::Rejected(lingxi_ai::VoiceRejection::InvalidState);
}

// Extra: VoiceEffect variants
#[test]
fn voice_effect_provider_request() {
    use lingxi_ai::{AiRuntime, Generation, Intent, SchedulerEffect, Source, VoiceEffect};

    let mut runtime = AiRuntime::default();
    let scheduled = runtime.dispatch_at(
        Intent::TextEntry {
            source: Source::Voice,
            text: "hello".to_owned(),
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
        .expect("dispatch should schedule a wake");
    let request = runtime
        .timer_fired(generation, deadline_ms)
        .into_iter()
        .find_map(|effect| match effect {
            SchedulerEffect::ProviderRequest(request) => Some(request),
            _ => None,
        })
        .expect("timer should issue a provider request");
    let effect = VoiceEffect::ProviderRequest(request);
    assert!(matches!(effect, VoiceEffect::ProviderRequest(_)));
}

// Extra: VoiceFrame constructs
#[test]
fn voice_frame_constructs() {
    use lingxi_ai::{Generation, VoiceFrame, VoiceOutcome};
    let frame = VoiceFrame {
        session_id: None,
        generation: Generation::new(1),
        state: VoiceState::Idle,
        preview: None,
        final_text: None,
        effects: vec![],
        outcome: VoiceOutcome::Applied,
        summary: None,
    };
    assert_eq!(frame.generation, Generation::new(1));
}

// Extra: VoiceInput/VoicePayload smoke
#[test]
fn voice_payload_variants() {
    use lingxi_ai::{Generation, Sequence, SessionId, VoiceInput, VoicePayload};
    let _start = VoicePayload::Start;
    let _ready = VoicePayload::Ready;
    let _progress = VoicePayload::AudioProgress {
        frames: 10,
        dropped_frames: 1,
    };
    let _hyp = VoicePayload::Hypothesis("hello".to_string());
    let _commit = VoicePayload::Committed("world".to_string());
    let _finish = VoicePayload::Finish;
    let _final = VoicePayload::Final("final text".to_string());
    let _cancel = VoicePayload::Cancel;
    let _fail = VoicePayload::Fail(VoiceFailure {
        stage: VoiceStage::Provider,
        code: FailureCode::new("asr_unavailable"),
        recoverable: true,
    });
    let _timer = VoicePayload::TimerFired {
        generation: Generation::new(1),
    };
    let _dispose = VoicePayload::Dispose;

    let input = VoiceInput {
        session_id: SessionId::new(1),
        sequence: Sequence::new(1),
        now_ms: 1000,
        payload: VoicePayload::Start,
    };
    assert_eq!(input.now_ms, 1000);
}

// Extra: VoiceFailure and FailureCode integration
#[test]
fn voice_failure_fields() {
    let f = VoiceFailure {
        stage: VoiceStage::Vad,
        code: FailureCode::new("vad_timeout"),
        recoverable: false,
    };
    assert!(!f.recoverable);
    assert!(f.code.is_valid());
}
