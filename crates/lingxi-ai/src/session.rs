//! 语音输入 session 与 generation 状态机。

use std::collections::HashMap;

use crate::{AiError, Generation, SessionId, VoiceEvent, VoicePhase};

/// 语音事件应用后的宿主可见输出。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SessionOutput {
    /// 事件没有改变当前可见状态。
    Noop { generation: Generation },
    /// 预览文本变化，宿主应替换当前语音预览。
    PreviewChanged {
        generation: Generation,
        text: String,
    },
    /// 最终文本可提交；每个 session 最多产生一次。
    FinalReady {
        generation: Generation,
        text: String,
    },
    /// 当前语音 session 已取消，旧 generation 立即失效。
    Cancelled { generation: Generation },
    /// 当前语音 session 失败，旧 generation 立即失效。
    Failed {
        generation: Generation,
        code: String,
    },
}

impl SessionOutput {
    /// 此输出对应的 session 状态 generation。
    #[must_use]
    pub const fn generation(&self) -> Generation {
        match self {
            Self::Noop { generation }
            | Self::PreviewChanged { generation, .. }
            | Self::FinalReady { generation, .. }
            | Self::Cancelled { generation }
            | Self::Failed { generation, .. } => *generation,
        }
    }
}

/// lingxi-ai 语音 session 状态。
#[derive(Debug)]
pub struct SessionState {
    generation: Generation,
    sessions: HashMap<SessionId, VoiceSession>,
}

impl Default for SessionState {
    fn default() -> Self {
        Self {
            generation: Generation::new(0),
            sessions: HashMap::new(),
        }
    }
}

impl SessionState {
    /// 创建空的 session 状态。
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }

    /// 应用一个由宿主注入的语音事件。
    ///
    /// Generation 只在可见输入状态变化时推进；重复、乱序与已结束 session 的后续事件
    /// 均返回 `Noop`。
    pub fn apply_voice(&mut self, event: VoiceEvent) -> Result<SessionOutput, AiError> {
        let session_id = event.session_id();
        if self.is_duplicate_or_old(session_id, &event) {
            return Ok(self.noop());
        }

        if matches!(event.phase(), VoicePhase::Started) {
            if self.sessions.contains_key(&session_id) {
                return Ok(self.noop());
            }
            return Ok(self.start_session(event));
        }

        let terminal = self
            .sessions
            .get(&session_id)
            .map(VoiceSession::is_terminal)
            .ok_or_else(|| AiError::VoiceSessionNotFound {
                session_id: session_id.get(),
            })?;
        if terminal {
            return Ok(self.noop());
        }

        let phase = event.phase().clone();
        match phase {
            VoicePhase::Started => Ok(self.noop()),
            VoicePhase::Partial => self.apply_partial(event),
            VoicePhase::Committed => self.apply_committed(event),
            VoicePhase::Final => self.apply_final(event),
            VoicePhase::Cancelled => Ok(self.apply_cancelled(event)),
            VoicePhase::Failed { code } => Ok(self.apply_failed(event, code)),
        }
    }

    fn is_duplicate_or_old(&self, session_id: SessionId, event: &VoiceEvent) -> bool {
        self.sessions
            .get(&session_id)
            .is_some_and(|session| event.sequence() <= session.last_sequence)
    }

    fn start_session(&mut self, event: VoiceEvent) -> SessionOutput {
        self.bump_generation();
        self.sessions.insert(
            event.session_id(),
            VoiceSession::active(event.sequence(), self.generation),
        );
        self.noop()
    }

    fn apply_partial(&mut self, event: VoiceEvent) -> Result<SessionOutput, AiError> {
        let session_id = event.session_id();
        let text = required_text(&event)?;
        let current_preview = self
            .sessions
            .get(&session_id)
            .map(VoiceSession::preview_text)
            .unwrap_or_default();
        let next_preview = self
            .sessions
            .get(&session_id)
            .map(|session| session.preview_with_partial(&text))
            .unwrap_or_default();

        if current_preview == next_preview {
            self.set_last_sequence(session_id, &event);
            return Ok(self.noop());
        }

        self.bump_generation();
        if let Some(session) = self.sessions.get_mut(&session_id) {
            session.partial = text;
            session.last_sequence = event.sequence();
            session.generation = self.generation;
        }
        Ok(SessionOutput::PreviewChanged {
            generation: self.generation,
            text: next_preview,
        })
    }

    fn apply_committed(&mut self, event: VoiceEvent) -> Result<SessionOutput, AiError> {
        let session_id = event.session_id();
        let text = required_text(&event)?;
        let Some(session) = self.sessions.get(&session_id) else {
            return Err(AiError::VoiceSessionNotFound {
                session_id: session_id.get(),
            });
        };
        if !text.starts_with(session.committed.as_str()) {
            self.set_last_sequence(session_id, &event);
            return Err(AiError::VoiceCommittedPrefixRegression);
        }
        let current_preview = session.preview_text();
        let state_changed = session.committed != text;
        let next_partial = merged_partial_after_commit(current_preview.as_str(), text.as_str());
        let state_changed = state_changed || session.partial != next_partial;
        let next_preview = preview_text(text.as_str(), next_partial.as_str());

        if !state_changed {
            self.set_last_sequence(session_id, &event);
            return Ok(self.noop());
        }

        self.bump_generation();
        if let Some(session) = self.sessions.get_mut(&session_id) {
            session.committed = text;
            session.partial = next_partial;
            session.last_sequence = event.sequence();
            session.generation = self.generation;
        }
        Ok(SessionOutput::PreviewChanged {
            generation: self.generation,
            text: next_preview,
        })
    }

    fn apply_final(&mut self, event: VoiceEvent) -> Result<SessionOutput, AiError> {
        let session_id = event.session_id();
        let text = required_text(&event)?;
        self.bump_generation();
        if let Some(session) = self.sessions.get_mut(&session_id) {
            session.committed.clear();
            session.partial.clear();
            session.status = VoiceSessionStatus::Final;
            session.last_sequence = event.sequence();
            session.generation = self.generation;
        }
        Ok(SessionOutput::FinalReady {
            generation: self.generation,
            text,
        })
    }

    fn apply_cancelled(&mut self, event: VoiceEvent) -> SessionOutput {
        self.bump_generation();
        if let Some(session) = self.sessions.get_mut(&event.session_id()) {
            session.committed.clear();
            session.partial.clear();
            session.status = VoiceSessionStatus::Cancelled;
            session.last_sequence = event.sequence();
            session.generation = self.generation;
        }
        SessionOutput::Cancelled {
            generation: self.generation,
        }
    }

    fn apply_failed(&mut self, event: VoiceEvent, code: String) -> SessionOutput {
        self.bump_generation();
        if let Some(session) = self.sessions.get_mut(&event.session_id()) {
            session.committed.clear();
            session.partial.clear();
            session.status = VoiceSessionStatus::Failed;
            session.last_sequence = event.sequence();
            session.generation = self.generation;
        }
        SessionOutput::Failed {
            generation: self.generation,
            code,
        }
    }

    fn set_last_sequence(&mut self, session_id: SessionId, event: &VoiceEvent) {
        if let Some(session) = self.sessions.get_mut(&session_id) {
            session.last_sequence = event.sequence();
        }
    }

    fn bump_generation(&mut self) {
        self.generation = Generation::new(self.generation.get().saturating_add(1));
    }

    const fn noop(&self) -> SessionOutput {
        SessionOutput::Noop {
            generation: self.generation,
        }
    }
}

#[derive(Debug)]
struct VoiceSession {
    last_sequence: crate::Sequence,
    generation: Generation,
    committed: String,
    partial: String,
    status: VoiceSessionStatus,
}

impl VoiceSession {
    fn active(last_sequence: crate::Sequence, generation: Generation) -> Self {
        Self {
            last_sequence,
            generation,
            committed: String::new(),
            partial: String::new(),
            status: VoiceSessionStatus::Active,
        }
    }

    const fn is_terminal(&self) -> bool {
        matches!(
            self.status,
            VoiceSessionStatus::Final | VoiceSessionStatus::Cancelled | VoiceSessionStatus::Failed
        )
    }

    fn preview_text(&self) -> String {
        self.preview_with_partial(self.partial.as_str())
    }

    fn preview_with_partial(&self, partial: &str) -> String {
        preview_text(self.committed.as_str(), partial)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum VoiceSessionStatus {
    Active,
    Final,
    Cancelled,
    Failed,
}

fn merged_partial_after_commit(current_preview: &str, committed: &str) -> String {
    current_preview
        .strip_prefix(committed)
        .unwrap_or_default()
        .to_owned()
}

fn preview_text(committed: &str, partial: &str) -> String {
    let mut preview = String::with_capacity(committed.len() + partial.len());
    preview.push_str(committed);
    preview.push_str(partial);
    preview
}

fn required_text(event: &VoiceEvent) -> Result<String, AiError> {
    event
        .text()
        .map(str::to_owned)
        .ok_or_else(|| AiError::VoiceEventMissingText {
            phase: event.phase().name(),
        })
}
