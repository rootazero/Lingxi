#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    Generation, ProviderKind, ProviderRequest, ProviderResult, RequestId, Sequence, SessionId,
    Source, Track, VoiceEvent, VoicePhase,
};

#[test]
fn valid_voice_events_keep_session_sequence_and_text() {
    let session_id = SessionId::new(42);
    let sequence = Sequence::new(7);

    let event = VoiceEvent::new(
        session_id,
        sequence,
        VoicePhase::Partial,
        Some("今天下雨".to_owned()),
        1234,
    )
    .unwrap();

    assert_eq!(event.session_id(), session_id);
    assert_eq!(event.sequence(), sequence);
    assert_eq!(event.phase(), &VoicePhase::Partial);
    assert_eq!(event.text(), Some("今天下雨"));
    assert_eq!(event.now_ms(), 1234);
}

#[test]
fn voice_event_rejects_text_required_phases_without_text() {
    for phase in [
        VoicePhase::Partial,
        VoicePhase::Committed,
        VoicePhase::Final,
    ] {
        let error = VoiceEvent::new(SessionId::new(1), Sequence::new(1), phase, None, 10)
            .expect_err("phase should require text or structured error code");

        assert_eq!(error.code(), "voice_event_missing_text");
    }
}

#[test]
fn voice_event_allows_lifecycle_phases_without_text() {
    for phase in [
        VoicePhase::Started,
        VoicePhase::Cancelled,
        VoicePhase::Failed {
            code: "asr_timeout".to_owned(),
        },
    ] {
        let event = VoiceEvent::new(SessionId::new(3), Sequence::new(9), phase, None, 22).unwrap();
        assert_eq!(event.session_id(), SessionId::new(3));
        assert_eq!(event.sequence(), Sequence::new(9));
        assert_eq!(event.text(), None);
    }
}

#[test]
fn voice_event_rejects_failed_phase_without_structured_code() {
    let error = VoiceEvent::new(
        SessionId::new(4),
        Sequence::new(10),
        VoicePhase::Failed {
            code: String::new(),
        },
        None,
        33,
    )
    .expect_err("failed phase should require a structured code");

    assert_eq!(error.code(), "voice_event_missing_code");
}

#[test]
fn provider_request_and_result_keep_generation_and_request_id() {
    let request = ProviderRequest::new(
        RequestId::new(100),
        Generation::new(11),
        Track::B,
        ProviderKind::LanguageModel,
        Source::Voice,
        "候选重排".to_owned(),
    );

    assert_eq!(request.request_id(), RequestId::new(100));
    assert_eq!(request.generation(), Generation::new(11));
    assert_eq!(request.track(), Track::B);
    assert_eq!(request.provider_kind(), ProviderKind::LanguageModel);

    let result = ProviderResult::new(
        request.request_id(),
        request.generation(),
        request.provider_kind(),
        Ok("结果".to_owned()),
    );

    assert_eq!(result.request_id(), request.request_id());
    assert_eq!(result.generation(), request.generation());
    assert_eq!(result.provider_kind(), request.provider_kind());
    assert_eq!(result.output().unwrap(), "结果");
}
