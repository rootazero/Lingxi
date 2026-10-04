#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiError, Generation, Sequence, SessionId, SessionOutput, SessionState, VoiceEvent, VoicePhase,
};

fn event(
    session_id: SessionId,
    sequence: u64,
    phase: VoicePhase,
    text: Option<&str>,
) -> VoiceEvent {
    VoiceEvent::new(
        session_id,
        Sequence::new(sequence),
        phase,
        text.map(str::to_owned),
        sequence * 10,
    )
    .unwrap()
}

fn start(state: &mut SessionState, session_id: SessionId) -> Generation {
    match state
        .apply_voice(event(session_id, 1, VoicePhase::Started, None))
        .unwrap()
    {
        SessionOutput::Noop { generation } => generation,
        other => panic!("started should be a noop, got {other:?}"),
    }
}

#[test]
fn partial_replaces_preview_and_advances_generation() {
    let session_id = SessionId::new(10);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    let first = state
        .apply_voice(event(session_id, 2, VoicePhase::Partial, Some("今")))
        .unwrap();
    assert_eq!(
        first,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 1),
            text: "今".to_owned(),
        }
    );

    let second = state
        .apply_voice(event(session_id, 3, VoicePhase::Partial, Some("今天")))
        .unwrap();
    assert_eq!(
        second,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 2),
            text: "今天".to_owned(),
        }
    );
}

#[test]
fn committed_text_merges_with_partial_preview_as_stable_prefix() {
    let session_id = SessionId::new(11);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    let committed = state
        .apply_voice(event(session_id, 2, VoicePhase::Committed, Some("今天")))
        .unwrap();
    assert_eq!(
        committed,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 1),
            text: "今天".to_owned(),
        }
    );

    let partial = state
        .apply_voice(event(session_id, 3, VoicePhase::Partial, Some("下雨")))
        .unwrap();
    assert_eq!(
        partial,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 2),
            text: "今天下雨".to_owned(),
        }
    );

    let advanced_commit = state
        .apply_voice(event(session_id, 4, VoicePhase::Committed, Some("今天下")))
        .unwrap();
    assert_eq!(
        advanced_commit,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 3),
            text: "今天下雨".to_owned(),
        }
    );

    let error = state
        .apply_voice(event(session_id, 5, VoicePhase::Committed, Some("今")))
        .expect_err("committed text must not move the stable prefix backward");
    assert_eq!(error.code(), "voice_committed_prefix_regression");
}

#[test]
fn committed_after_full_preview_partial_preserves_suffix() {
    let session_id = SessionId::new(16);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    state
        .apply_voice(event(session_id, 2, VoicePhase::Partial, Some("今天下雨")))
        .unwrap();

    let committed = state
        .apply_voice(event(session_id, 3, VoicePhase::Committed, Some("今天")))
        .unwrap();
    assert_eq!(
        committed,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 2),
            text: "今天下雨".to_owned(),
        }
    );

    let final_output = state
        .apply_voice(event(session_id, 4, VoicePhase::Final, Some("今天下雨")))
        .unwrap();
    assert_eq!(
        final_output,
        SessionOutput::FinalReady {
            generation: Generation::new(start_generation.get() + 3),
            text: "今天下雨".to_owned(),
        }
    );
}

#[test]
fn rejected_regression_sequence_blocks_older_events() {
    let session_id = SessionId::new(17);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    state
        .apply_voice(event(session_id, 2, VoicePhase::Committed, Some("今天")))
        .unwrap();
    state
        .apply_voice(event(session_id, 3, VoicePhase::Partial, Some("下雨")))
        .unwrap();

    let error = state
        .apply_voice(event(session_id, 5, VoicePhase::Committed, Some("今")))
        .expect_err("regression should be rejected");
    assert_eq!(error.code(), "voice_committed_prefix_regression");

    let older_cancel = state
        .apply_voice(event(session_id, 4, VoicePhase::Cancelled, None))
        .unwrap();
    assert_eq!(
        older_cancel,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 2),
        }
    );

    let next = state
        .apply_voice(event(session_id, 6, VoicePhase::Partial, Some("下雨了")))
        .unwrap();
    assert_eq!(
        next,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 3),
            text: "今天下雨了".to_owned(),
        }
    );
}

#[test]
fn final_is_returned_once_and_ends_the_session() {
    let session_id = SessionId::new(12);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    state
        .apply_voice(event(session_id, 2, VoicePhase::Committed, Some("今天")))
        .unwrap();
    state
        .apply_voice(event(session_id, 3, VoicePhase::Partial, Some("下雨")))
        .unwrap();

    let final_output = state
        .apply_voice(event(session_id, 4, VoicePhase::Final, Some("今天下雨了")))
        .unwrap();
    assert_eq!(
        final_output,
        SessionOutput::FinalReady {
            generation: Generation::new(start_generation.get() + 3),
            text: "今天下雨了".to_owned(),
        }
    );

    let duplicate = state
        .apply_voice(event(session_id, 4, VoicePhase::Final, Some("今天下雨了")))
        .unwrap();
    assert_eq!(
        duplicate,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 3),
        }
    );

    let late_final = state
        .apply_voice(event(
            session_id,
            5,
            VoicePhase::Final,
            Some("不能二次提交"),
        ))
        .unwrap();
    assert_eq!(
        late_final,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 3),
        }
    );
}

#[test]
fn duplicate_and_out_of_order_sequences_are_noop() {
    let session_id = SessionId::new(13);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    state
        .apply_voice(event(session_id, 2, VoicePhase::Partial, Some("今天")))
        .unwrap();

    let duplicate = state
        .apply_voice(event(session_id, 2, VoicePhase::Partial, Some("明天")))
        .unwrap();
    assert_eq!(
        duplicate,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 1),
        }
    );

    let out_of_order = state
        .apply_voice(event(session_id, 1, VoicePhase::Cancelled, None))
        .unwrap();
    assert_eq!(
        out_of_order,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 1),
        }
    );

    let next = state
        .apply_voice(event(session_id, 3, VoicePhase::Partial, Some("今天下雨")))
        .unwrap();
    assert_eq!(
        next,
        SessionOutput::PreviewChanged {
            generation: Generation::new(start_generation.get() + 2),
            text: "今天下雨".to_owned(),
        }
    );
}

#[test]
fn unknown_session_is_rejected_for_non_started_phase() {
    let mut state = SessionState::new();

    let error = state
        .apply_voice(event(
            SessionId::new(99),
            1,
            VoicePhase::Partial,
            Some("孤立事件"),
        ))
        .expect_err("partial without a started session should be rejected");

    assert_eq!(error, AiError::VoiceSessionNotFound { session_id: 99 });
}

#[test]
fn cancel_invalidates_generation_and_old_events_have_no_effect() {
    let session_id = SessionId::new(14);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    state
        .apply_voice(event(session_id, 2, VoicePhase::Partial, Some("今天")))
        .unwrap();

    let cancelled = state
        .apply_voice(event(session_id, 3, VoicePhase::Cancelled, None))
        .unwrap();
    assert_eq!(
        cancelled,
        SessionOutput::Cancelled {
            generation: Generation::new(start_generation.get() + 2),
        }
    );

    let stale_final = state
        .apply_voice(event(session_id, 2, VoicePhase::Final, Some("不应提交")))
        .unwrap();
    assert_eq!(
        stale_final,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 2),
        }
    );

    let late_final = state
        .apply_voice(event(session_id, 4, VoicePhase::Final, Some("也不应提交")))
        .unwrap();
    assert_eq!(
        late_final,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 2),
        }
    );
}

#[test]
fn failed_event_invalidates_generation_and_clears_preview() {
    let session_id = SessionId::new(15);
    let mut state = SessionState::new();
    let start_generation = start(&mut state, session_id);

    state
        .apply_voice(event(session_id, 2, VoicePhase::Partial, Some("旧预览")))
        .unwrap();

    let failed = state
        .apply_voice(event(
            session_id,
            3,
            VoicePhase::Failed {
                code: "asr_timeout".to_owned(),
            },
            None,
        ))
        .unwrap();
    assert_eq!(
        failed,
        SessionOutput::Failed {
            generation: Generation::new(start_generation.get() + 2),
            code: "asr_timeout".to_owned(),
        }
    );

    let late_final = state
        .apply_voice(event(session_id, 4, VoicePhase::Final, Some("旧 final")))
        .unwrap();
    assert_eq!(
        late_final,
        SessionOutput::Noop {
            generation: Generation::new(start_generation.get() + 2),
        }
    );
}
