//! 单活动语音会话、终态墓碑与事件路由。

use crate::{Generation, Sequence, SessionId};

use super::{
    DropReason, SessionSummary, Transcript, VoiceInput, VoicePayload, VoiceRejection, VoiceState,
};

/// 活动会话的全部有界状态。
#[derive(Debug)]
pub(crate) struct ActiveSession {
    pub(crate) session_id: SessionId,
    /// 最后一个成功应用的 sequence。
    pub(crate) sequence: Sequence,
    pub(crate) state: VoiceState,
    pub(crate) transcript: Transcript,
    pub(crate) started_at_ms: u64,
    pub(crate) first_preview_ms: Option<u64>,
    pub(crate) finish_ms: Option<u64>,
    /// Finalizing 的绝对截止时间，由 Task 8 写入。
    pub(crate) deadline_ms: Option<u64>,
    /// Finalizing WakeAt 对应的 generation，由 Task 8 写入。
    pub(crate) wake_generation: Option<Generation>,
    /// Finalizing 进入时的 preview 文本，用于超时降级读取。
    pub(crate) finalizing_preview: Option<String>,
    /// 会话打开时的 generation，用于 StaleSession 判定（D8）。
    pub(crate) started_generation: Generation,
}

/// 终态墓碑只保留身份与无文本摘要。
#[derive(Debug)]
pub(crate) struct Tombstone {
    pub(crate) session_id: SessionId,
    pub(crate) last_sequence: Sequence,
    pub(crate) state: VoiceState,
    pub(crate) summary: SessionSummary,
}

/// 单活动会话、单终态墓碑与已见最大会话号。
#[derive(Debug, Default)]
pub(crate) struct SessionStore {
    active: Option<ActiveSession>,
    tombstone: Option<Tombstone>,
    max_seen_id: Option<SessionId>,
}

impl SessionStore {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::default()
    }

    /// 先检查会话身份，再检查活动会话或 Dispose 的 sequence。
    #[must_use]
    pub(crate) fn route(&self, input: &VoiceInput) -> SessionRoute {
        if matches!(input.payload, VoicePayload::Start) {
            return self.route_start(input);
        }
        if let Some(active) = self.active.as_ref() {
            return Self::route_active(active, input);
        }
        self.route_inactive(input)
    }

    #[must_use]
    pub(crate) fn active(&self) -> Option<&ActiveSession> {
        self.active.as_ref()
    }

    pub(crate) fn active_mut(&mut self) -> Option<&mut ActiveSession> {
        self.active.as_mut()
    }

    #[must_use]
    pub(crate) fn tombstone(&self) -> Option<&Tombstone> {
        self.tombstone.as_ref()
    }

    #[must_use]
    pub(crate) fn is_idle(&self) -> bool {
        self.active.is_none() && self.tombstone.is_none()
    }

    pub(crate) fn open(
        &mut self,
        session_id: SessionId,
        sequence: Sequence,
        now_ms: u64,
        started_generation: Generation,
    ) {
        self.tombstone = None;
        self.max_seen_id = Some(session_id);
        self.active = Some(ActiveSession {
            session_id,
            sequence,
            state: VoiceState::Preparing,
            transcript: Transcript::new(),
            started_at_ms: now_ms,
            first_preview_ms: None,
            finish_ms: None,
            deadline_ms: None,
            wake_generation: None,
            finalizing_preview: None,
            started_generation,
        });
    }

    pub(crate) fn seal_active(&mut self, summary: SessionSummary) {
        let Some(mut active) = self.active.take() else {
            return;
        };
        debug_assert!(active.state.is_terminal());
        active.transcript.clear_hypothesis();
        let _parts = active.transcript.into_parts();
        self.tombstone = Some(Tombstone {
            session_id: active.session_id,
            last_sequence: active.sequence,
            state: active.state,
            summary,
        });
    }

    pub(crate) fn dispose_tombstone(&mut self) {
        self.tombstone = None;
    }

    fn route_start(&self, input: &VoiceInput) -> SessionRoute {
        if let Some(active) = self.active.as_ref() {
            if input.session_id != active.session_id {
                return SessionRoute::Reject(VoiceRejection::SessionBusy);
            }
            return if input.sequence <= active.sequence {
                SessionRoute::Drop(DropReason::DuplicateSequence)
            } else {
                SessionRoute::Reject(VoiceRejection::InvalidState)
            };
        }
        if self
            .tombstone
            .as_ref()
            .is_some_and(|tombstone| tombstone.session_id == input.session_id)
        {
            return SessionRoute::Drop(DropReason::AfterTerminal);
        }
        if self
            .max_seen_id
            .is_some_and(|max_seen| input.session_id <= max_seen)
        {
            return SessionRoute::Drop(DropReason::StaleSession);
        }
        SessionRoute::NewSession
    }

    fn route_active(active: &ActiveSession, input: &VoiceInput) -> SessionRoute {
        if input.session_id == active.session_id {
            return if input.sequence <= active.sequence {
                SessionRoute::Drop(DropReason::DuplicateSequence)
            } else {
                SessionRoute::Active
            };
        }
        if input.session_id < active.session_id {
            SessionRoute::Drop(DropReason::StaleSession)
        } else {
            SessionRoute::Reject(VoiceRejection::InvalidState)
        }
    }

    fn route_inactive(&self, input: &VoiceInput) -> SessionRoute {
        if let Some(tombstone) = self.tombstone.as_ref()
            && input.session_id == tombstone.session_id
        {
            if matches!(input.payload, VoicePayload::Dispose) {
                return if input.sequence <= tombstone.last_sequence {
                    SessionRoute::Drop(DropReason::DuplicateSequence)
                } else {
                    SessionRoute::Active
                };
            }
            return SessionRoute::Drop(DropReason::AfterTerminal);
        }
        if self
            .max_seen_id
            .is_some_and(|max_seen| input.session_id <= max_seen)
        {
            SessionRoute::Drop(DropReason::StaleSession)
        } else {
            SessionRoute::Reject(VoiceRejection::InvalidState)
        }
    }
}

/// 事件通过身份与 sequence 检查后的路由结果。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SessionRoute {
    Active,
    NewSession,
    Drop(DropReason),
    Reject(VoiceRejection),
}
