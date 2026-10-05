#![allow(dead_code)]

use lingxi_ai::{
    DropReason, Sequence, SessionId, VoiceFrame, VoiceInput, VoiceOutcome, VoicePayload,
    VoiceRejection, VoiceState,
};

pub fn voice_input(
    session_id: u64,
    sequence: u64,
    now_ms: u64,
    payload: VoicePayload,
) -> VoiceInput {
    VoiceInput::new(
        SessionId::new(session_id),
        Sequence::new(sequence),
        now_ms,
        payload,
    )
}

pub fn start(session_id: u64) -> VoiceInput {
    voice_input(session_id, 1, 0, VoicePayload::Start)
}

pub fn cancel(session_id: u64, sequence: u64) -> VoiceInput {
    voice_input(session_id, sequence, 0, VoicePayload::Cancel)
}

pub fn ready(session_id: u64, sequence: u64) -> VoiceInput {
    voice_input(session_id, sequence, 0, VoicePayload::Ready)
}

pub fn dispose(session_id: u64, sequence: u64) -> VoiceInput {
    voice_input(session_id, sequence, 0, VoicePayload::Dispose)
}

pub fn frame_state(frame: &VoiceFrame) -> &VoiceState {
    &frame.state
}

pub fn is_applied(frame: &VoiceFrame) -> bool {
    frame.outcome == VoiceOutcome::Applied
}

pub fn is_dropped(frame: &VoiceFrame, reason: DropReason) -> bool {
    frame.outcome == VoiceOutcome::Dropped(reason)
}

pub fn is_rejected(frame: &VoiceFrame, rejection: VoiceRejection) -> bool {
    frame.outcome == VoiceOutcome::Rejected(rejection)
}
