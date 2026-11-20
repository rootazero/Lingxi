//! Isolated explicit synthetic-PCM sessions, not an offline availability claim.
//! The host invalidates sessions whenever their configuration or output identity changes.
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, TryRecvError};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Instant;

use crate::ai::PrivacyFact;
use ::ai::{
    AiRuntime, FailureCode, FinalOrigin, PrivacyContext, SchedulerConfig, VoiceFailure, VoiceFrame,
    VoiceInput, VoiceOutcome, VoicePayload, VoiceStage, VoiceState,
};

mod sapi;
#[cfg(test)]
mod sapi_tests;

static NEXT_OWNER_ID: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VoiceSession {
    owner_id: u64,
    epoch: u64,
    session_id: u64,
}

#[derive(Debug, PartialEq, Eq)]
pub struct RecognizedFinal {
    pub session: VoiceSession,
    pub text: String,
    pub ticket: VoiceTicket,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VoiceTicket {
    session: VoiceSession,
    sequence: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoicePreview {
    partial: String,
    final_text: Option<String>,
    ticket: Option<VoiceTicket>,
}

impl VoicePreview {
    pub fn partial(&self) -> &str {
        &self.partial
    }

    pub fn final_text(&self) -> Option<&str> {
        self.final_text.as_deref()
    }

    pub fn ticket(&self) -> Option<VoiceTicket> {
        self.ticket
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceError {
    Busy,
    Privacy,
    Cancelled,
    Disposed,
    InvalidSession,
    Native,
    InvalidPcm,
    Deadline,
    TextLimit,
    EventPayload,
    Exhausted,
}

/// Only the validated E1 format; bytes are never logged or persisted.
pub struct SyntheticPcm(Vec<u8>);
impl SyntheticPcm {
    pub fn mono_22050_pcm16(bytes: Vec<u8>) -> Result<Self, VoiceError> {
        if bytes.is_empty() || bytes.len() % 2 != 0 || bytes.len() > 6 * 1024 * 1024 {
            return Err(VoiceError::InvalidPcm);
        }
        Ok(Self(bytes))
    }
}

pub(super) enum WorkerEvent {
    Partial(String),
    Started,
    Stopped(Result<String, VoiceError>),
}
pub(super) struct WorkerMessage {
    session: VoiceSession,
    event: WorkerEvent,
}
struct Worker {
    finish: sapi::Cancellation,
    partial: Arc<Mutex<Option<String>>>,
    partial_pending: Arc<AtomicBool>,
    microphone: bool,
    cancel: sapi::Cancellation,
    messages: Option<Receiver<WorkerMessage>>,
    thread: JoinHandle<()>,
}

/// Serial owner. No COM interface or SAPI notification handle leaves its worker.
pub struct VoiceOwner {
    owner_id: u64,
    runtime: AiRuntime,
    partial: String,
    next_ticket: u64,
    epoch: u64,
    current: Option<VoiceSession>,
    sequence: u64,
    state: VoiceState,
    pending: Option<RecognizedFinal>,
    worker: Option<Worker>,
    disposed: bool,
}

impl Default for VoiceOwner {
    fn default() -> Self {
        let mut runtime = AiRuntime::new(SchedulerConfig::default());
        runtime.set_privacy_context(PrivacyContext::local_only());
        Self {
            owner_id: NEXT_OWNER_ID
                .try_update(Ordering::Relaxed, Ordering::Relaxed, |id| id.checked_add(1))
                .unwrap_or(0),
            runtime,
            epoch: 0,
            partial: String::new(),
            next_ticket: 1,
            current: None,
            sequence: 0,
            state: VoiceState::Idle,
            pending: None,
            worker: None,
            disposed: false,
        }
    }
}

impl VoiceOwner {
    /// Finite, explicit synthetic PCM only. This does not admit microphone/device input.
    pub fn start_synthetic(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        pcm: SyntheticPcm,
        deadline: Instant,
        now_ms: u64,
    ) -> Result<VoiceSession, VoiceError> {
        if deadline <= Instant::now() {
            return Err(VoiceError::Deadline);
        }
        self.poll(now_ms);
        let session = self.admit(session_id, privacy, now_ms)?;
        match sapi::spawn_synthetic(session, pcm, deadline) {
            Ok(worker) => self.worker = Some(worker),
            Err(error) => {
                self.apply(session, failure(), now_ms);
                return Err(error);
            }
        }
        Ok(session)
    }
    pub fn start_microphone(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        deadline: Instant,
        now_ms: u64,
    ) -> Result<VoiceSession, VoiceError> {
        if deadline <= Instant::now() {
            return Err(VoiceError::Deadline);
        }
        self.poll(now_ms);
        let session = self.admit(session_id, privacy, now_ms)?;
        match sapi::spawn_microphone(session, deadline) {
            Ok(worker) => self.worker = Some(worker),
            Err(error) => {
                self.apply(session, failure(), now_ms);
                return Err(error);
            }
        }
        Ok(session)
    }

    fn admit(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        now_ms: u64,
    ) -> Result<VoiceSession, VoiceError> {
        if self.disposed {
            return Err(VoiceError::Disposed);
        }
        if privacy != PrivacyFact::KnownNonSensitive {
            return Err(VoiceError::Privacy);
        }
        if self.worker.is_some() || self.pending.is_some() {
            return Err(VoiceError::Busy);
        }
        let epoch = self.epoch.checked_add(1).ok_or(VoiceError::Exhausted)?;
        let frame = self.runtime.apply_voice(VoiceInput::new(
            session_id.into(),
            1.into(),
            now_ms,
            VoicePayload::Start,
        ));
        if frame.outcome != VoiceOutcome::Applied {
            return Err(VoiceError::InvalidSession);
        }
        self.epoch = epoch;
        if self.owner_id == 0 {
            return Err(VoiceError::Exhausted);
        }
        let session = VoiceSession {
            owner_id: self.owner_id,
            epoch,
            session_id,
        };
        self.partial.clear();
        self.current = Some(session);
        self.sequence = 1;
        self.pending = None;
        self.state = frame.state;
        Ok(session)
    }

    fn apply(&mut self, session: VoiceSession, payload: VoicePayload, now_ms: u64) {
        if self.current != Some(session) || session.epoch != self.epoch {
            return;
        }
        let frame = self.feed(session, payload, now_ms);
        self.accept_frame(session, frame);
    }

    fn feed(&mut self, session: VoiceSession, payload: VoicePayload, now_ms: u64) -> VoiceFrame {
        self.sequence += 1;
        self.runtime.apply_voice(VoiceInput::new(
            session.session_id.into(),
            self.sequence.into(),
            now_ms,
            payload,
        ))
    }

    fn accept_frame(&mut self, session: VoiceSession, mut frame: VoiceFrame) {
        if frame.is_terminal() && frame.session_id == Some(session.session_id.into()) {
            if let Some(final_text) = frame.final_text.take() {
                if final_text.origin == FinalOrigin::Recognized {
                    if let Some(next_ticket) = self.next_ticket.checked_add(1) {
                        let ticket = VoiceTicket {
                            session,
                            sequence: self.next_ticket,
                        };
                        self.pending = Some(RecognizedFinal {
                            session,
                            text: final_text.text,
                            ticket,
                        });
                        self.next_ticket = next_ticket;
                    }
                }
            }
        }
        if let Some(preview) = frame.preview.take() {
            self.partial = preview;
        }
        if frame.is_terminal() {
            self.partial.clear();
        }
        self.state = frame.state;
    }

    fn deliver(&mut self, message: WorkerMessage, now_ms: u64) {
        let session = message.session;
        if self.current != Some(session) || session.epoch != self.epoch {
            return;
        }
        match message.event {
            WorkerEvent::Started => self.apply(session, VoicePayload::Ready, now_ms),
            WorkerEvent::Partial(text) => {
                self.apply(session, VoicePayload::Hypothesis(text), now_ms)
            }
            WorkerEvent::Stopped(Ok(text)) if text.len() <= ::ai::MAX_VOICE_TEXT_BYTES => {
                self.apply(session, VoicePayload::Final(text), now_ms);
            }
            WorkerEvent::Stopped(_) => self.apply(session, failure(), now_ms),
        }
    }

    /// Nonblocking drain; the native worker waits on events, never on a poll timer.
    pub fn poll(&mut self, now_ms: u64) -> VoiceState {
        loop {
            let message = match self
                .worker
                .as_ref()
                .and_then(|worker| worker.messages.as_ref())
                .map(|messages| messages.try_recv())
            {
                Some(Ok(message)) => message,
                Some(Err(TryRecvError::Disconnected)) => {
                    if let Some(worker) = self.worker.as_mut() {
                        worker.messages = None;
                    }
                    if self.state.is_active() {
                        if let Some(session) = self.current {
                            self.apply(session, failure(), now_ms);
                        }
                    }
                    break;
                }
                _ => break,
            };
            let message = match message {
                WorkerMessage {
                    session,
                    event: WorkerEvent::Partial(_),
                } => {
                    let Some(worker) = self.worker.as_ref() else {
                        continue;
                    };
                    worker.partial_pending.store(false, Ordering::Release);
                    let text = worker
                        .partial
                        .lock()
                        .unwrap_or_else(|error| error.into_inner())
                        .take();
                    let Some(text) = text else {
                        continue;
                    };
                    WorkerMessage {
                        session,
                        event: WorkerEvent::Partial(text),
                    }
                }
                message => message,
            };
            self.deliver(message, now_ms);
        }
        if self
            .worker
            .as_ref()
            .is_some_and(|worker| worker.messages.is_none() && worker.thread.is_finished())
        {
            self.worker = None; // Drop a finished handle; never join/wait on this serial owner.
        }
        self.state.clone()
    }

    /// Finite input is already closed to appends. Finish waits for its natural EOS/deadline.
    #[cfg(all(windows, test))]
    pub(crate) fn admit_for_test(
        &mut self,
        session_id: u64,
        privacy: PrivacyFact,
        now_ms: u64,
    ) -> Result<VoiceSession, VoiceError> {
        self.admit(session_id, privacy, now_ms)
    }

    pub fn finish(&mut self, session: VoiceSession, now_ms: u64) {
        self.apply(session, VoicePayload::Finish, now_ms);
        if self.current == Some(session) {
            if let Some(worker) = self.worker.as_ref().filter(|worker| worker.microphone) {
                worker.finish.signal();
            }
        }
    }

    pub fn preview(&self, session: VoiceSession) -> Option<VoicePreview> {
        if self.current != Some(session) || session.epoch != self.epoch {
            return None;
        }
        let pending = self.pending.as_ref();
        Some(VoicePreview {
            partial: self.partial.clone(),
            final_text: pending.map(|final_text| final_text.text.clone()),
            ticket: pending.map(|final_text| final_text.ticket),
        })
    }

    pub fn take_final_for_ticket(&mut self, ticket: VoiceTicket) -> Option<RecognizedFinal> {
        if self.current != Some(ticket.session) || ticket.session.epoch != self.epoch {
            return None;
        }
        if self.pending.as_ref().map(|pending| pending.ticket) != Some(ticket) {
            return None;
        }
        self.pending.take()
    }

    pub fn take_final(&mut self, session: VoiceSession) -> Option<RecognizedFinal> {
        if self.current != Some(session) || session.epoch != self.epoch {
            return None;
        }
        self.pending.take()
    }

    pub fn take_final_if_non_sensitive(
        &mut self,
        session: VoiceSession,
        privacy: PrivacyFact,
    ) -> Option<RecognizedFinal> {
        if privacy != PrivacyFact::KnownNonSensitive {
            return None;
        }
        self.take_final(session)
    }

    #[cfg(all(windows, test))]
    pub(crate) fn inject_recognized_final_for_test(&mut self, session: VoiceSession, text: &str) {
        self.deliver(
            WorkerMessage {
                session,
                event: WorkerEvent::Stopped(Ok(text.to_owned())),
            },
            0,
        );
    }

    pub fn cancel(&mut self, session: VoiceSession, now_ms: u64) {
        if self.current != Some(session) || session.epoch != self.epoch {
            return;
        }
        self.invalidate(now_ms);
    }

    /// Future integration must explicitly call this for host/config/privacy replacement.
    pub fn invalidate(&mut self, now_ms: u64) {
        let old = self.current.take();
        self.pending = None;
        self.partial.clear();
        // Invalidate delivery before the worker can be signaled, including already queued results.
        match self.epoch.checked_add(1) {
            Some(epoch) => self.epoch = epoch,
            None => self.disposed = true,
        }
        if let Some(session) = old {
            self.state = self.feed(session, VoicePayload::Cancel, now_ms).state;
        }
        if let Some(worker) = &mut self.worker {
            worker.messages = None; // Drop already queued text and close admission before signaling.
            worker.cancel.signal();
        }
    }

    pub fn dispose(&mut self, now_ms: u64) {
        let old = self.current;
        self.invalidate(now_ms);
        if let Some(session) = old {
            self.state = self.feed(session, VoicePayload::Dispose, now_ms).state;
        }
        self.disposed = true;
    }
}

impl Drop for VoiceOwner {
    fn drop(&mut self) {
        self.dispose(0);
    }
}

fn failure() -> VoicePayload {
    VoicePayload::Fail(VoiceFailure::new(
        VoiceStage::Recognition,
        FailureCode::new("sapi_failed"),
        true,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    fn ready(owner: &mut VoiceOwner, id: u64) -> VoiceSession {
        let session = owner.admit(id, PrivacyFact::KnownNonSensitive, 0).unwrap();
        owner.deliver(
            WorkerMessage {
                session,
                event: WorkerEvent::Started,
            },
            1,
        );
        session
    }
    fn result(owner: &mut VoiceOwner, session: VoiceSession, text: &str) {
        owner.deliver(
            WorkerMessage {
                session,
                event: WorkerEvent::Stopped(Ok(text.into())),
            },
            2,
        );
    }

    #[test]
    fn recognized_final_once_through_shared_runtime() {
        let mut owner = VoiceOwner::default();
        let session = ready(&mut owner, 1);
        result(&mut owner, session, "  synthetic final  ");
        assert_eq!(owner.take_final(session).unwrap().text, "synthetic final");
        assert!(owner.take_final(session).is_none());
        result(&mut owner, session, "duplicate");
        assert!(owner.take_final(session).is_none());
    }

    #[test]
    fn cancel_clears_pending_and_rejects_late_epoch_for_replacement() {
        let mut owner = VoiceOwner::default();
        let old = ready(&mut owner, 1);
        result(&mut owner, old, "pending");
        owner.cancel(old, 3);
        assert!(owner.take_final(old).is_none());
        let new = ready(&mut owner, 2);
        result(&mut owner, old, "late");
        assert!(owner.take_final(new).is_none());
        result(&mut owner, new, "replacement");
        assert_eq!(owner.take_final(new).unwrap().text, "replacement");
    }

    #[test]
    fn queued_result_cannot_cross_invalidation_or_disposal() {
        for dispose in [false, true] {
            let mut owner = VoiceOwner::default();
            let old = ready(&mut owner, 1);
            let queued = WorkerMessage {
                session: old,
                event: WorkerEvent::Stopped(Ok("queued".into())),
            };
            if dispose {
                owner.dispose(3);
            } else {
                owner.invalidate(3);
            }
            owner.deliver(queued, 4);
            assert!(owner.take_final(old).is_none());
            if dispose {
                assert_eq!(
                    owner.admit(2, PrivacyFact::KnownNonSensitive, 5),
                    Err(VoiceError::Disposed)
                );
            } else {
                let new = ready(&mut owner, 2);
                result(&mut owner, old, "stale");
                assert!(owner.take_final(new).is_none());
            }
        }
    }

    #[test]
    fn failure_and_empty_final_have_no_recognized_final() {
        for event in [
            WorkerEvent::Stopped(Ok(" \r\n ".into())),
            WorkerEvent::Stopped(Err(VoiceError::Native)),
            WorkerEvent::Stopped(Ok("x".repeat(::ai::MAX_VOICE_TEXT_BYTES + 1))),
        ] {
            let mut owner = VoiceOwner::default();
            let session = ready(&mut owner, 1);
            owner.deliver(WorkerMessage { session, event }, 2);
            assert!(matches!(owner.state, VoiceState::Failed(_)));
            assert!(owner.take_final(session).is_none());
        }
    }

    #[test]
    fn preview_timeout_fallback_is_not_a_recognized_final() {
        let mut owner = VoiceOwner::default();
        let session = ready(&mut owner, 1);
        owner.apply(session, VoicePayload::Hypothesis("preview only".into()), 1);
        assert!(owner.take_final(session).is_none());
        let frame = owner.feed(session, VoicePayload::Finish, 2);
        let (generation, deadline) = frame
            .effects
            .iter()
            .find_map(|effect| match effect {
                ::ai::VoiceEffect::WakeAt {
                    generation,
                    deadline_ms,
                } => Some((*generation, *deadline_ms)),
                _ => None,
            })
            .unwrap();
        owner.accept_frame(session, frame);
        owner.apply(session, VoicePayload::TimerFired { generation }, deadline);
        assert_eq!(owner.state, VoiceState::Completed);
        assert!(owner.take_final(session).is_none());
    }

    #[test]
    fn dispose_removes_unconsumed_recognized_final() {
        let mut owner = VoiceOwner::default();
        let session = ready(&mut owner, 1);
        result(&mut owner, session, "pending");
        owner.dispose(3);
        assert!(owner.take_final(session).is_none());
        assert_eq!(
            owner.admit(2, PrivacyFact::KnownNonSensitive, 4),
            Err(VoiceError::Disposed)
        );
    }

    #[test]
    fn cross_owner_session_is_rejected() {
        let mut first = VoiceOwner::default();
        let mut second = VoiceOwner::default();
        let first_session = ready(&mut first, 7);
        let second_session = ready(&mut second, 7);
        assert_ne!(first_session, second_session);
        result(&mut first, first_session, "first");
        assert!(second.take_final(second_session).is_none());
        second.deliver(
            WorkerMessage {
                session: first_session,
                event: WorkerEvent::Stopped(Ok("cross-owner".into())),
            },
            2,
        );
        assert!(second.take_final(second_session).is_none());
        assert_eq!(first.take_final(first_session).unwrap().text, "first");
    }

    #[test]
    fn admission_reuses_shared_identity_and_rejects_sensitive_input() {
        let mut owner = VoiceOwner::default();
        for privacy in [PrivacyFact::Sensitive, PrivacyFact::Unknown] {
            assert_eq!(owner.admit(1, privacy, 0), Err(VoiceError::Privacy));
        }
        let session = ready(&mut owner, 1);
        assert_eq!(
            owner.admit(2, PrivacyFact::KnownNonSensitive, 1),
            Err(VoiceError::InvalidSession)
        );
        result(&mut owner, session, "pending");
        assert_eq!(
            owner.admit(2, PrivacyFact::KnownNonSensitive, 3),
            Err(VoiceError::Busy)
        );
        owner.take_final(session).unwrap();
        assert_eq!(
            owner.admit(1, PrivacyFact::KnownNonSensitive, 4),
            Err(VoiceError::InvalidSession)
        );
    }

    #[test]
    fn hypothesis_replaces_preview_and_ticket_is_bound_and_consumed_once() {
        let mut owner = VoiceOwner::default();
        let session = ready(&mut owner, 1);
        for text in ["first", "latest"] {
            owner.deliver(
                WorkerMessage {
                    session,
                    event: WorkerEvent::Partial(text.into()),
                },
                2,
            );
        }
        assert_eq!(owner.preview(session).unwrap().partial(), "latest");
        result(&mut owner, session, "final");
        let preview = owner.preview(session).unwrap();
        let ticket = preview.ticket().unwrap();
        assert_eq!(preview.final_text(), Some("final"));

        let mut other = VoiceOwner::default();
        let other_session = ready(&mut other, 2);
        result(&mut other, other_session, "other final");
        let other_ticket = other.preview(other_session).unwrap().ticket().unwrap();
        assert!(other.take_final_for_ticket(ticket).is_none());
        assert_eq!(
            other.take_final_for_ticket(other_ticket).unwrap().text,
            "other final"
        );
        assert_eq!(owner.take_final_for_ticket(ticket).unwrap().text, "final");
        assert!(owner.take_final_for_ticket(ticket).is_none());
        owner.invalidate(5);
        assert!(owner.preview(session).is_none());
    }
}
