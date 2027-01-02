//! 语音会话入口与 Task 6/7 生命周期转移。

use super::{AiRuntime, stats};
use crate::constants::MAX_VOICE_TEXT_BYTES;
use crate::voice::normalize::normalize_final;
use crate::voice::session::SessionRoute;
use crate::{
    FinalOrigin, Generation, ProviderStatus, SchedulerEffect, Sequence, SessionSummary, Source,
    VoiceEffect, VoiceFailure, VoiceFrame, VoiceInput, VoiceOutcome, VoicePayload, VoiceRejection,
    VoiceStage, VoiceState,
};

enum FinishPolicy {
    System,
    LocalModel,
    Cloud,
}

impl AiRuntime {
    /// 安全输入收紧时终止活动会话，并回收该会话的语音 Provider 请求。
    pub(crate) fn cancel_active_voice_for_privacy(&mut self) -> Vec<SchedulerEffect> {
        let Some(session_id) = self
            .session_store
            .active()
            .filter(|session| session.state.is_active())
            .map(|session| session.session_id)
        else {
            return Vec::new();
        };
        let effects = self.cancel_voice_requests(session_id);
        let summary = {
            let Some(session) = self.session_store.active_mut() else {
                return effects;
            };
            session.state = VoiceState::Cancelled;
            make_summary(session, self.last_now_ms, None)
        };
        stats::record_privacy_blocked(&mut self.stats);
        stats::record_session_terminal(&mut self.stats, &VoiceState::Cancelled);
        self.session_store.seal_active(summary);
        effects
    }

    /// 隐私上下文切换的语音公开入口，直接返回宿主可消费的完整帧。
    pub fn set_privacy_context(&mut self, context: crate::PrivacyContext) -> VoiceFrame {
        let (effects, voice_terminal) = self.update_privacy_inner(context);
        let mut frame = self.frame(VoiceOutcome::Applied, None, None);
        if voice_terminal {
            frame.summary = self
                .session_store
                .tombstone()
                .map(|tombstone| tombstone.summary);
        }
        append_scheduler_effects(&mut frame, effects);
        frame
    }

    /// 应用一条宿主注入的语音事件。
    pub fn apply_voice(&mut self, input: VoiceInput) -> VoiceFrame {
        self.last_now_ms = input.now_ms;
        let frame = if matches!(&input.payload, VoicePayload::Refine { .. }) {
            self.apply_refine(input)
        } else if matches!(&input.payload, VoicePayload::Cancel)
            && self.has_voice_request(input.session_id)
        {
            self.cancel_completed_refinement(input.session_id)
        } else {
            match self.session_store.route(&input) {
                SessionRoute::Drop(reason) => self.frame(VoiceOutcome::Dropped(reason), None, None),
                SessionRoute::Reject(reason) => {
                    self.frame(VoiceOutcome::Rejected(reason), None, None)
                }
                SessionRoute::NewSession => self.start_session(input),
                SessionRoute::Active => self.apply_active(input),
            }
        };
        self.record_voice_outcome(&frame.outcome);
        frame
    }

    fn start_session(&mut self, input: VoiceInput) -> VoiceFrame {
        self.advance_generation();
        self.voice_raw_final = None;
        self.voice_refinement_requested = false;
        self.session_store
            .open(input.session_id, input.sequence, input.now_ms);
        stats::record_session_started(&mut self.stats);
        self.frame(VoiceOutcome::Applied, None, None)
    }

    fn apply_refine(&mut self, input: VoiceInput) -> VoiceFrame {
        let VoiceInput {
            session_id,
            payload: VoicePayload::Refine { text, locale },
            ..
        } = input
        else {
            return self.invalid_state_frame();
        };
        if Self::check_text_limit(&text).is_err() || !self.can_refine_voice(session_id, &text) {
            return self.invalid_state_frame();
        }
        let effects = self.request_voice_refinement(text, session_id, locale);
        let mut frame = self.frame(VoiceOutcome::Applied, None, None);
        append_scheduler_effects(&mut frame, effects);
        // The raw session is completed, but a pending provider request keeps this acknowledgement open.
        frame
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
            VoicePayload::AudioProgress {
                frames,
                dropped_frames,
            } => self.apply_audio_progress(sequence, frames, dropped_frames),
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
            VoicePayload::Finish => self.apply_finish(sequence, now_ms, FinishPolicy::System),
            VoicePayload::FinishLocalModel => {
                self.apply_finish(sequence, now_ms, FinishPolicy::LocalModel)
            }
            VoicePayload::FinishCloud => self.apply_finish(sequence, now_ms, FinishPolicy::Cloud),
            VoicePayload::Final(text) => self.apply_final(sequence, now_ms, text),
            VoicePayload::Refine { .. } => self.invalid_state_frame(),
            VoicePayload::TimerFired { generation } => {
                self.apply_timer_fired(sequence, now_ms, generation)
            }
        }
    }

    /// 文本容量检查：超限返回 Backpressure，不更改状态或 generation。
    fn check_text_limit(text: &str) -> Result<(), VoiceRejection> {
        if text.len() > MAX_VOICE_TEXT_BYTES {
            Err(VoiceRejection::Backpressure {
                resource: crate::VoiceResource::VoiceText,
                limit: MAX_VOICE_TEXT_BYTES,
            })
        } else {
            Ok(())
        }
    }

    fn apply_finish(
        &mut self,
        sequence: Sequence,
        now_ms: u64,
        policy: FinishPolicy,
    ) -> VoiceFrame {
        let Some(session) = self.session_store.active_mut() else {
            return self.invalid_state_frame();
        };
        if session.state == VoiceState::Finalizing {
            // Finish is idempotent while waiting for the original deadline. The route has
            // already accepted a newer sequence, but must not replace the first timer or
            // re-emit its effects.
            session.sequence = sequence;
            return self.frame(VoiceOutcome::Applied, None, None);
        }
        if !session.state.is_active() {
            return self.invalid_state_frame();
        }
        let session_id = session.session_id;
        let wake_gen = self.generation;
        let timeout_ms = match policy {
            FinishPolicy::System | FinishPolicy::LocalModel => crate::VOICE_FINAL_TIMEOUT_MS,
            FinishPolicy::Cloud => crate::constants::VOICE_CLOUD_FINAL_TIMEOUT_MS,
        };
        let deadline_ms = now_ms.saturating_add(timeout_ms);
        // Capture preview BEFORE clearing hypothesis — hypothesis text survives even when
        // committed is empty (clear_hypothesis discards it; committed stays "").
        let preview = session.transcript.preview().to_owned();
        let preview_changed = session.transcript.clear_hypothesis();
        let preview_for_frame = if preview_changed && !preview.is_empty() {
            Some(preview.clone())
        } else {
            None
        };
        session.sequence = sequence;
        session.finish_ms = Some(now_ms);
        session.deadline_ms = Some(deadline_ms);
        session.wake_generation = Some(wake_gen);
        session.finalizing_preview = matches!(policy, FinishPolicy::System).then_some(preview);
        session.state = VoiceState::Finalizing;
        let cancel_effects = self.cancel_voice_requests(session_id);
        let mut frame = self.frame(VoiceOutcome::Applied, preview_for_frame, None);
        frame.effects.push(VoiceEffect::WakeAt {
            generation: wake_gen,
            deadline_ms,
        });
        append_scheduler_effects(&mut frame, cancel_effects);
        frame
    }

    fn apply_timer_fired(
        &mut self,
        sequence: Sequence,
        now_ms: u64,
        generation: Generation,
    ) -> VoiceFrame {
        if self.session_store.active().is_none() {
            return self.dropped_frame(crate::DropReason::TimerEarlyOrStale);
        }
        let Some(session) = self.session_store.active_mut() else {
            return self.dropped_frame(crate::DropReason::TimerEarlyOrStale);
        };
        if !matches!(session.state, VoiceState::Finalizing) {
            return self.dropped_frame(crate::DropReason::TimerEarlyOrStale);
        }
        let wake_gen = match session.wake_generation {
            Some(g) => g,
            None => return self.dropped_frame(crate::DropReason::TimerEarlyOrStale),
        };
        if generation != wake_gen {
            return self.dropped_frame(crate::DropReason::TimerEarlyOrStale);
        }
        let deadline_ms = session.deadline_ms.unwrap_or(0);
        if now_ms < deadline_ms {
            return self.dropped_frame(crate::DropReason::TimerEarlyOrStale);
        }
        // Timeout fired: produce terminal state
        // Read the preview stored when entering Finalizing (hypothesis may have been cleared).
        let preview_text = session.finalizing_preview.clone().unwrap_or_default();
        let normalized = normalize_final(&preview_text);
        let (started_at_ms, first_preview_ms, finish_ms, terminal_state) = {
            session.sequence = sequence;
            if normalized.is_empty() {
                session.state = VoiceState::Failed(crate::VoiceFailure {
                    stage: VoiceStage::Recognition,
                    code: crate::FailureCode::final_timeout(),
                    recoverable: true,
                });
            } else {
                session.state = VoiceState::Completed;
            }
            (
                session.started_at_ms,
                session.first_preview_ms,
                session.finish_ms,
                session.state.clone(),
            )
        };
        self.advance_generation();
        stats::record_session_terminal(&mut self.stats, &terminal_state);
        stats::record_provider_result(&mut self.stats, Source::Voice, &ProviderStatus::TimedOut);
        let summary = make_summary_from_fields(
            started_at_ms,
            first_preview_ms,
            finish_ms,
            now_ms,
            if normalized.is_empty() {
                None
            } else {
                Some(FinalOrigin::PreviewFallback)
            },
        );
        self.session_store.seal_active(summary);
        if !normalized.is_empty()
            && let Some(tombstone) = self.session_store.tombstone()
        {
            self.voice_raw_final = Some((tombstone.session_id, normalized.clone()));
        }
        let mut frame = self.terminal_frame();
        if !normalized.is_empty() {
            stats::record_final(&mut self.stats, FinalOrigin::PreviewFallback);
            frame.final_text = Some(crate::FinalText {
                text: normalized,
                origin: FinalOrigin::PreviewFallback,
            });
        }
        frame
    }

    fn apply_final(&mut self, sequence: Sequence, now_ms: u64, text: String) -> VoiceFrame {
        // The final callback may reach us before the host has delivered its due timer.
        if let Some(session) = self.session_store.active()
            && session
                .deadline_ms
                .is_some_and(|deadline| now_ms >= deadline)
            && let Some(generation) = session.wake_generation
        {
            return self.apply_timer_fired(sequence, now_ms, generation);
        }
        // Step 1: capacity check
        if let Err(rejection) = Self::check_text_limit(&text) {
            return self.frame(VoiceOutcome::Rejected(rejection), None, None);
        }
        // Step 2: normalize
        let normalized = normalize_final(&text);
        // Step 3: branch on emptiness
        if normalized.is_empty() {
            // Extract fields while holding single borrow, then re-borrow for make_summary
            let (session_id, started_at_ms, first_preview_ms, finish_ms, terminal_state) = {
                let Some(session) = self.session_store.active_mut() else {
                    return self.invalid_state_frame();
                };
                session.sequence = sequence;
                session.state = VoiceState::Failed(VoiceFailure {
                    stage: VoiceStage::Recognition,
                    code: crate::FailureCode::empty_final(),
                    recoverable: true,
                });
                (
                    session.session_id,
                    session.started_at_ms,
                    session.first_preview_ms,
                    session.finish_ms,
                    session.state.clone(),
                )
            };
            self.advance_generation();
            stats::record_session_terminal(&mut self.stats, &terminal_state);
            let cancel_effects = self.cancel_voice_requests(session_id);
            let summary =
                make_summary_from_fields(started_at_ms, first_preview_ms, finish_ms, now_ms, None);
            self.session_store.seal_active(summary);
            self.voice_raw_final = None;
            let mut frame = self.terminal_frame();
            append_scheduler_effects(&mut frame, cancel_effects);
            frame
        } else {
            let session_id = self
                .session_store
                .active()
                .map(|session| session.session_id);
            let (started_at_ms, first_preview_ms, finish_ms) = {
                let Some(session) = self.session_store.active_mut() else {
                    return self.invalid_state_frame();
                };
                session.sequence = sequence;
                session.state = VoiceState::Completed;
                (
                    session.started_at_ms,
                    session.first_preview_ms,
                    session.finish_ms,
                )
            };
            self.advance_generation();
            stats::record_session_terminal(&mut self.stats, &VoiceState::Completed);
            stats::record_final(&mut self.stats, FinalOrigin::Recognized);
            let summary = make_summary_from_fields(
                started_at_ms,
                first_preview_ms,
                finish_ms,
                now_ms,
                Some(FinalOrigin::Recognized),
            );
            self.session_store.seal_active(summary);
            if let Some(session_id) = session_id {
                self.voice_raw_final = Some((session_id, normalized.clone()));
            }
            let mut frame = self.terminal_frame();
            frame.final_text = Some(crate::FinalText {
                text: normalized.clone(),
                origin: FinalOrigin::Recognized,
            });
            if let Some(session_id) = session_id {
                let cancel_effects = self.cancel_voice_requests(session_id);
                append_scheduler_effects(&mut frame, cancel_effects);
            }
            frame
        }
    }

    fn cancel_completed_refinement(&mut self, session_id: crate::SessionId) -> VoiceFrame {
        let cancel_effects = self.cancel_voice_requests(session_id);
        let mut frame = self.terminal_frame();
        append_scheduler_effects(&mut frame, cancel_effects);
        frame
    }

    fn has_voice_request(&self, session_id: crate::SessionId) -> bool {
        self.registry.iter().any(|record| {
            record.session_id == Some(session_id) && record.request.source() == Source::Voice
        })
    }

    fn cancel_voice_requests(&mut self, session_id: crate::SessionId) -> Vec<SchedulerEffect> {
        let records = self.registry.drain_where(|record| {
            record.session_id == Some(session_id) && record.request.source() == Source::Voice
        });
        let mut effects = Vec::with_capacity(records.len());
        for record in records {
            let request_id = record.request.request_id();
            self.scheduler.reclaim_request(request_id);
            if record.issued {
                stats::record_provider_cancel(&mut self.stats, record.request.source());
                effects.push(SchedulerEffect::Cancel {
                    request_id,
                    generation: record.request.generation(),
                });
            }
        }
        effects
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

    fn apply_audio_progress(
        &mut self,
        sequence: Sequence,
        frames: u32,
        dropped_frames: u32,
    ) -> VoiceFrame {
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
        stats::record_audio_frames(&mut self.stats, frames, dropped_frames);
        self.frame(VoiceOutcome::Applied, None, None)
    }

    fn apply_hypothesis(&mut self, sequence: Sequence, now_ms: u64, text: String) -> VoiceFrame {
        // Capacity gate before any state mutation
        if let Err(rejection) = Self::check_text_limit(&text) {
            return self.frame(VoiceOutcome::Rejected(rejection), None, None);
        }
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
            Ok(preview) => {
                stats::record_hypothesis(&mut self.stats, false);
                self.finish_preview_update(preview)
            }
            Err(reason) => {
                stats::record_hypothesis(
                    &mut self.stats,
                    reason == crate::DropReason::HypothesisDiverged,
                );
                self.frame(VoiceOutcome::Dropped(reason), None, None)
            }
        }
    }

    fn apply_committed(&mut self, sequence: Sequence, now_ms: u64, text: String) -> VoiceFrame {
        // Capacity gate before any state mutation
        if let Err(rejection) = Self::check_text_limit(&text) {
            return self.frame(VoiceOutcome::Rejected(rejection), None, None);
        }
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
            Ok(preview) => self.finish_preview_update(preview),
            Err(reason) => self.frame(VoiceOutcome::Rejected(reason), None, None),
        }
    }

    fn finish_preview_update(&mut self, preview: Option<String>) -> VoiceFrame {
        let Some(preview) = preview else {
            return self.frame(VoiceOutcome::Applied, None, None);
        };
        self.advance_generation();
        if let Some(session) = self
            .session_store
            .active_mut()
            .filter(|session| matches!(session.state, VoiceState::Finalizing))
        {
            session.wake_generation = Some(self.generation);
            let deadline_ms = session.deadline_ms.unwrap_or(0);
            let mut frame = self.frame(VoiceOutcome::Applied, Some(preview), None);
            frame.effects.push(VoiceEffect::WakeAt {
                generation: self.generation,
                deadline_ms,
            });
            return frame;
        }
        self.frame(VoiceOutcome::Applied, Some(preview), None)
    }

    fn dropped_frame(&self, reason: crate::DropReason) -> VoiceFrame {
        self.frame(VoiceOutcome::Dropped(reason), None, None)
    }

    fn apply_cancel(&mut self, sequence: Sequence, now_ms: u64) -> VoiceFrame {
        let (session_id, summary) = {
            let Some(session) = self.session_store.active_mut() else {
                return self.invalid_state_frame();
            };
            session.sequence = sequence;
            let session_id = session.session_id;
            session.state = VoiceState::Cancelled;
            (session_id, make_summary(session, now_ms, None))
        };
        self.advance_generation();
        let cancel_effects = self.cancel_voice_requests(session_id);
        stats::record_session_terminal(&mut self.stats, &VoiceState::Cancelled);
        self.session_store.seal_active(summary);
        let mut frame = self.terminal_frame();
        append_scheduler_effects(&mut frame, cancel_effects);
        frame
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
        let (session_id, summary, terminal_state) = {
            let Some(session) = self.session_store.active_mut() else {
                return self.invalid_state_frame();
            };
            session.sequence = sequence;
            let session_id = session.session_id;
            session.state = VoiceState::Failed(failure);
            (
                session_id,
                make_summary(session, now_ms, None),
                session.state.clone(),
            )
        };
        self.advance_generation();
        let cancel_effects = self.cancel_voice_requests(session_id);
        stats::record_session_terminal(&mut self.stats, &terminal_state);
        self.session_store.seal_active(summary);
        let mut frame = self.terminal_frame();
        append_scheduler_effects(&mut frame, cancel_effects);
        frame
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

    fn record_voice_outcome(&mut self, outcome: &VoiceOutcome) {
        match outcome {
            VoiceOutcome::Dropped(crate::DropReason::DuplicateSequence) => {
                stats::record_duplicate(&mut self.stats);
            }
            VoiceOutcome::Dropped(
                crate::DropReason::StaleSession
                | crate::DropReason::StaleGeneration
                | crate::DropReason::StaleResult
                | crate::DropReason::AfterTerminal
                | crate::DropReason::TimerEarlyOrStale,
            ) => stats::record_stale_drop(&mut self.stats),
            VoiceOutcome::Rejected(VoiceRejection::Backpressure { .. }) => {
                stats::record_backpressure(&mut self.stats);
            }
            VoiceOutcome::Applied
            | VoiceOutcome::Dropped(crate::DropReason::HypothesisDiverged)
            | VoiceOutcome::Rejected(_)
            | VoiceOutcome::ProviderFailed
            | VoiceOutcome::ProviderTimedOut => {}
        }
    }

    pub(super) fn frame(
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
            raw_text: self.voice_raw_final.as_ref().map(|(_, text)| text.clone()),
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

pub(super) fn append_scheduler_effects(frame: &mut VoiceFrame, effects: Vec<SchedulerEffect>) {
    for effect in effects {
        let voice_effect = match effect {
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms,
            } => VoiceEffect::WakeAt {
                generation,
                deadline_ms,
            },
            SchedulerEffect::ProviderRequest(request) => {
                VoiceEffect::ProviderRequest(Box::new(request))
            }
            SchedulerEffect::Cancel {
                request_id,
                generation,
            } => VoiceEffect::CancelRequest {
                request_id,
                generation,
            },
            SchedulerEffect::TranslationReady(_)
            | SchedulerEffect::TranslationLoading(_)
            | SchedulerEffect::TranslationFailed { .. }
            | SchedulerEffect::Noop { .. }
            | SchedulerEffect::Continuation(_)
            | SchedulerEffect::FinalReady { .. }
            | SchedulerEffect::CandidateReordered { .. }
            | SchedulerEffect::CorrectionSuggestion(_)
            | SchedulerEffect::TrackBC(_)
            | SchedulerEffect::L2Request { .. }
            | SchedulerEffect::L2Result { .. }
            | SchedulerEffect::L3Auto(_) => continue,
        };
        if frame.effects.len() < crate::constants::MAX_VOICE_EFFECTS {
            frame.effects.push(voice_effect);
        }
    }
}

fn make_summary(
    session: &crate::voice::session::ActiveSession,
    now_ms: u64,
    final_origin: Option<FinalOrigin>,
) -> SessionSummary {
    make_summary_from_fields(
        session.started_at_ms,
        session.first_preview_ms,
        session.finish_ms,
        now_ms,
        final_origin,
    )
}

fn make_summary_from_fields(
    started_at_ms: u64,
    first_preview_ms: Option<u64>,
    finish_ms: Option<u64>,
    now_ms: u64,
    final_origin: Option<FinalOrigin>,
) -> SessionSummary {
    SessionSummary {
        first_preview_ms: first_preview_ms.map(|first| first.saturating_sub(started_at_ms)),
        finish_to_final_ms: finish_ms.map(|finish| now_ms.saturating_sub(finish)),
        duration_ms: now_ms.saturating_sub(started_at_ms),
        final_origin,
    }
}
