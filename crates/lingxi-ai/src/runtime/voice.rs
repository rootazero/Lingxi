//! 语音会话入口与 Task 6 生命周期转移。

use super::AiRuntime;
use crate::voice::session::SessionRoute;
use crate::{
    FinalOrigin, Generation, Sequence, SessionSummary, VoiceFrame, VoiceInput, VoiceOutcome,
    VoicePayload, VoiceRejection, VoiceState,
};

impl AiRuntime {
    /// 应用一条宿主注入的语音事件。
    pub fn apply_voice(&mut self, input: VoiceInput) -> VoiceFrame {
        match self.session_store.route(&input) {
            SessionRoute::Drop(reason) => self.frame(VoiceOutcome::Dropped(reason), None, None),
            SessionRoute::Reject(reason) => self.frame(VoiceOutcome::Rejected(reason), None, None),
            SessionRoute::NewSession => self.start_session(input),
            SessionRoute::Active => self.apply_active(input),
        }
    }

    fn start_session(&mut self, input: VoiceInput) -> VoiceFrame {
        self.session_store
            .open(input.session_id, input.sequence, input.now_ms);
        self.advance_generation();
        self.frame(VoiceOutcome::Applied, None, None)
    }

    fn apply_active(&mut self, input: VoiceInput) -> VoiceFrame {
        let VoiceInput {
            sequence,
            now_ms,
            payload,
            ..
        } = input;
        match payload {
            VoicePayload::Ready => self.apply_ready(sequence),
            VoicePayload::AudioProgress { .. } => self.apply_audio_progress(sequence),
            VoicePayload::Hypothesis(text) => self.apply_hypothesis(sequence, now_ms, text),
            VoicePayload::Committed(text) => self.apply_committed(sequence, now_ms, text),
            VoicePayload::Cancel => self.apply_cancel(sequence, now_ms),
            VoicePayload::Fail(failure) => self.apply_failure(sequence, now_ms, failure),
            VoicePayload::Dispose => self.apply_dispose(),
            VoicePayload::Start => self.frame(
                VoiceOutcome::Rejected(VoiceRejection::InvalidState),
                None,
                None,
            ),
            VoicePayload::Finish | VoicePayload::Final(_) | VoicePayload::TimerFired { .. } => {
                todo!("Task 7/8 implements final and timer transitions")
            }
        }
    }

    fn apply_ready(&mut self, sequence: Sequence) -> VoiceFrame {
        let Some(session) = self.session_store.active_mut() else {
            return self.invalid_state_frame();
        };
        if session.state != VoiceState::Preparing {
            return self.invalid_state_frame();
        }
        session.sequence = sequence;
        session.state = VoiceState::Capturing;
        self.frame(VoiceOutcome::Applied, None, None)
    }

    fn apply_audio_progress(&mut self, sequence: Sequence) -> VoiceFrame {
        let Some(session) = self.session_store.active_mut() else {
            return self.invalid_state_frame();
        };
        if !session.state.is_active() {
            return self.invalid_state_frame();
        }
        session.sequence = sequence;
        if session.state == VoiceState::Preparing {
            session.state = VoiceState::Capturing;
        }
        self.frame(VoiceOutcome::Applied, None, None)
    }

    fn apply_hypothesis(&mut self, sequence: Sequence, now_ms: u64, text: String) -> VoiceFrame {
        let result = {
            let Some(session) = self.session_store.active_mut() else {
                return self.invalid_state_frame();
            };
            session.transcript.apply_hypothesis(text).map(|changed| {
                session.sequence = sequence;
                if session.state == VoiceState::Preparing {
                    session.state = VoiceState::Capturing;
                }
                if changed && session.first_preview_ms.is_none() {
                    session.first_preview_ms = Some(now_ms);
                }
                changed.then(|| session.transcript.preview().to_owned())
            })
        };
        match result {
            Ok(preview) => self.applied_preview(preview),
            Err(reason) => self.frame(VoiceOutcome::Dropped(reason), None, None),
        }
    }

    fn apply_committed(&mut self, sequence: Sequence, now_ms: u64, text: String) -> VoiceFrame {
        let result = {
            let Some(session) = self.session_store.active_mut() else {
                return self.invalid_state_frame();
            };
            let changed = if session.transcript.committed() == text {
                Ok(false)
            } else {
                session.transcript.apply_committed(text)
            };
            changed.map(|changed| {
                session.sequence = sequence;
                if session.state == VoiceState::Preparing {
                    session.state = VoiceState::Capturing;
                }
                if changed && session.first_preview_ms.is_none() {
                    session.first_preview_ms = Some(now_ms);
                }
                changed.then(|| session.transcript.preview().to_owned())
            })
        };
        match result {
            Ok(preview) => self.applied_preview(preview),
            Err(reason) => self.frame(VoiceOutcome::Rejected(reason), None, None),
        }
    }

    fn applied_preview(&mut self, preview: Option<String>) -> VoiceFrame {
        if preview.is_some() {
            self.advance_generation();
        }
        self.frame(VoiceOutcome::Applied, preview, None)
    }

    fn apply_cancel(&mut self, sequence: Sequence, now_ms: u64) -> VoiceFrame {
        let summary = {
            let Some(session) = self.session_store.active_mut() else {
                return self.invalid_state_frame();
            };
            session.sequence = sequence;
            session.state = VoiceState::Cancelled;
            make_summary(session, now_ms, None)
        };
        self.advance_generation();
        self.session_store.seal_active(summary);
        self.terminal_frame()
    }

    fn apply_failure(
        &mut self,
        sequence: Sequence,
        now_ms: u64,
        failure: crate::VoiceFailure,
    ) -> VoiceFrame {
        if !failure.code.is_valid() {
            return self.frame(
                VoiceOutcome::Rejected(VoiceRejection::InvalidFailure),
                None,
                None,
            );
        }
        let summary = {
            let Some(session) = self.session_store.active_mut() else {
                return self.invalid_state_frame();
            };
            session.sequence = sequence;
            session.state = VoiceState::Failed(failure);
            make_summary(session, now_ms, None)
        };
        self.advance_generation();
        self.session_store.seal_active(summary);
        self.terminal_frame()
    }

    fn apply_dispose(&mut self) -> VoiceFrame {
        if self.session_store.active().is_some() {
            return self.invalid_state_frame();
        }
        self.session_store.dispose_tombstone();
        self.frame(VoiceOutcome::Applied, None, None)
    }

    fn terminal_frame(&self) -> VoiceFrame {
        let summary = self
            .session_store
            .tombstone()
            .map(|tombstone| tombstone.summary);
        self.frame(VoiceOutcome::Applied, None, summary)
    }

    fn invalid_state_frame(&self) -> VoiceFrame {
        self.frame(
            VoiceOutcome::Rejected(VoiceRejection::InvalidState),
            None,
            None,
        )
    }

    fn advance_generation(&mut self) {
        self.generation = Generation::new(self.generation.get().saturating_add(1));
    }

    fn frame(
        &self,
        outcome: VoiceOutcome,
        preview: Option<String>,
        summary: Option<SessionSummary>,
    ) -> VoiceFrame {
        let (session_id, state) = self.voice_identity();
        VoiceFrame {
            session_id,
            generation: self.generation,
            state,
            preview,
            final_text: None,
            effects: Vec::new(),
            outcome,
            summary,
        }
    }

    fn voice_identity(&self) -> (Option<crate::SessionId>, VoiceState) {
        if let Some(session) = self.session_store.active() {
            return (Some(session.session_id), session.state.clone());
        }
        if let Some(tombstone) = self.session_store.tombstone() {
            return (Some(tombstone.session_id), tombstone.state.clone());
        }
        debug_assert!(self.session_store.is_idle());
        (None, VoiceState::Idle)
    }
}

fn make_summary(
    session: &crate::voice::session::ActiveSession,
    now_ms: u64,
    final_origin: Option<FinalOrigin>,
) -> SessionSummary {
    SessionSummary {
        first_preview_ms: session
            .first_preview_ms
            .map(|first| first.saturating_sub(session.started_at_ms)),
        finish_to_final_ms: session
            .finish_ms
            .map(|finish| now_ms.saturating_sub(finish)),
        duration_ms: now_ms.saturating_sub(session.started_at_ms),
        final_origin,
    }
}
