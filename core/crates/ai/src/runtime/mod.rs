//! 键盘/剪贴板 Scheduler 与语音会话的单线程组合运行时。

pub(crate) mod deliver;
mod l3_auto;
mod stats;
mod track_bc;
mod track_bc_deliver;
mod translation;
mod voice;

use crate::privacy::{PrivacyPolicy, RouteDecision};
use crate::registry::RequestRegistry;
use crate::runtime::deliver::{
    CandidateDeliveryOutcome, CorrectionDeliveryOutcome, Delivery, DeliveryOutcome,
};
use crate::scheduler::Scheduler;
use crate::voice::session::SessionStore;
use crate::{
    AiError, BoundaryKind, BoundarySignal, CandidateRankingInput, CandidateSnapshot, ContextWindow,
    Continuation, CorrectionInput, CorrectionSuggestion, DropReason, FinalOrigin, FinalText,
    Generation, Intent, L2Privacy, L2RankingInput, L2Result, PrivacyContext, ProviderOperation,
    ProviderOutput, ProviderRequest, ProviderResult, ProviderStatus, RequestPrivacy,
    SchedulerConfig, SchedulerEffect, SessionId, Source, Track, VoiceFrame, VoiceState, VoiceStats,
};

/// Scheduler、Provider request 记录与单活动语音会话的组合门面。
#[derive(Debug)]
pub struct AiRuntime {
    pub(crate) generation: Generation,
    last_dispatch_key: Generation,
    last_now_ms: u64,
    pub(crate) scheduler: Scheduler,
    pub(crate) session_store: SessionStore,
    registry: RequestRegistry,
    continuation: Option<Continuation>,
    /// Once issued, a take cannot start another refinement, even after delivery or cancellation.
    voice_refinement_requested: bool,
    voice_raw_final: Option<(SessionId, String)>,
    suggestion: Option<CorrectionSuggestion>,
    privacy_context: PrivacyContext,
    translation_cloud_approved: bool,
    translation_full_access: bool,
    stats: VoiceStats,
    track_bc: track_bc::TrackBCState,
    produced_spans: crate::produced_span_ledger::ProducedSpanLedger,
    l3_auto_mode: crate::scheduler::L3AutoProviderMode,
}

impl Default for AiRuntime {
    fn default() -> Self {
        Self::new(SchedulerConfig::default())
    }
}

impl AiRuntime {
    #[must_use]
    pub fn new(config: SchedulerConfig) -> Self {
        Self {
            generation: Generation::new(0),
            last_dispatch_key: Generation::new(0),
            last_now_ms: 0,
            scheduler: Scheduler::new(config),
            session_store: SessionStore::new(),
            registry: RequestRegistry::new(),
            continuation: None,
            voice_refinement_requested: false,
            voice_raw_final: None,
            suggestion: None,
            privacy_context: PrivacyContext::local_only(),
            translation_cloud_approved: false,
            translation_full_access: false,
            stats: VoiceStats::default(),
            track_bc: track_bc::TrackBCState::default(),
            produced_spans: crate::produced_span_ledger::ProducedSpanLedger::default(),
            l3_auto_mode: crate::scheduler::L3AutoProviderMode::Local,
        }
    }

    /// 设置初始 PrivacyContext；不执行运行时取消副作用。
    #[must_use]
    pub fn with_privacy_context(mut self, context: PrivacyContext) -> Self {
        self.privacy_context = context;
        self
    }

    /// 更新隐私上下文，并在隐私收紧时取消已发出的云端请求。
    pub fn update_privacy(&mut self, context: PrivacyContext) -> Vec<SchedulerEffect> {
        self.update_privacy_inner(context).0
    }

    /// canonical ledger 与现有 Scheduler 共用 runtime owner，不建立第二个调度器。
    pub fn produced_spans(&mut self) -> &mut crate::produced_span_ledger::ProducedSpanLedger {
        &mut self.produced_spans
    }

    fn update_privacy_inner(&mut self, context: PrivacyContext) -> (Vec<SchedulerEffect>, bool) {
        let translation_privacy_changed =
            context != self.privacy_context && self.scheduler.has_translation();
        let mut translation_cancel = if context != self.privacy_context {
            self.scheduler.clear_translation()
        } else {
            vec![]
        };
        translation_cancel = self.record_effects(&translation_cancel, None, None);
        let mut l3_cancel = if context != self.privacy_context {
            self.invalidate_l3_auto()
        } else {
            vec![]
        };
        l3_cancel.extend(translation_cancel);
        if !is_stricter(&self.privacy_context, &context) {
            if translation_privacy_changed {
                self.generation = Generation::new(self.generation.get().saturating_add(1));
            }
            self.privacy_context = context;
            return (l3_cancel, false);
        }

        let voice_will_terminate = context.secure_input
            && self
                .session_store
                .active()
                .is_some_and(|session| session.state.is_active());
        self.generation = Generation::new(self.generation.get().saturating_add(1));
        let mut effects = if context.secure_input {
            self.cancel_active_voice_for_privacy()
        } else {
            Vec::new()
        };
        self.scheduler.discard_cloud_allowed_slots();

        let issued = self.registry.drain_where(|record| {
            record.issued
                && (record.request.privacy() == RequestPrivacy::CloudAllowed
                    || (context.secure_input
                        && record.session_id.is_some()
                        && record.request.source() == Source::Voice))
        });
        let mut cloud_effects = Vec::with_capacity(issued.len());
        for record in issued {
            self.scheduler.reclaim_request(record.request.request_id());
            stats::record_provider_cancel(&mut self.stats, record.request.source());
            cloud_effects.push(SchedulerEffect::Cancel {
                request_id: record.request.request_id(),
                generation: record.request.generation(),
            });
        }
        effects.extend(cloud_effects);
        effects.extend(l3_cancel);

        let unissued = self.registry.drain_where(|record| {
            !record.issued && record.request.privacy() == RequestPrivacy::CloudAllowed
        });
        for record in unissued {
            self.scheduler.reclaim_request(record.request.request_id());
        }
        self.privacy_context = context;
        (effects, voice_will_terminate)
    }

    #[must_use]
    pub const fn privacy_context(&self) -> PrivacyContext {
        self.privacy_context
    }

    /// 返回不含用户文本的语音运行统计副本。
    #[must_use]
    pub const fn voice_stats(&self) -> VoiceStats {
        self.stats
    }

    pub(crate) const fn cloud_requests_allowed(&self) -> bool {
        self.privacy_context.allow_cloud
            && self.privacy_context.full_access
            && !self.privacy_context.secure_input
    }

    /// 派发语音 final 的即时 Track C 精炼请求。
    /// session identity 只保存在内存 registry，不进入 ProviderRequest。
    pub(crate) fn dispatch_voice_final(
        &mut self,
        text: String,
        session_id: crate::SessionId,
        generation: Generation,
        locale: String,
    ) -> Vec<SchedulerEffect> {
        let intent = Intent::Rewrite {
            source: Source::Voice,
            text,
        };
        let Some((intent, privacy, original_input)) = self.route_privacy(intent) else {
            return Vec::new();
        };
        if self.privacy_context.secure_input {
            return Vec::new();
        }
        let effects = self
            .scheduler
            .issue_voice_track_c(generation, intent, privacy, locale);
        self.record_effects(&effects, original_input, Some(session_id))
    }

    /// 从边界和宿主提供的目标文本调度本地纠错 Track B。
    pub fn apply_boundary(
        &mut self,
        signal: BoundarySignal,
        text: String,
        context: ContextWindow,
    ) -> Vec<SchedulerEffect> {
        if matches!(signal.kind(), BoundaryKind::ExplicitCorrection) {
            return vec![self.scheduler_noop()];
        }
        let input = match CorrectionInput::new(
            signal,
            signal.target(),
            text,
            context,
            RequestPrivacy::LocalOnly,
        ) {
            Ok(input) => input,
            Err(_) => return vec![self.scheduler_noop()],
        };
        self.suggestion = None;
        let previous = self.scheduler.current_generation();
        let generation = Generation::new(self.generation.get().saturating_add(1));
        let effects = self
            .scheduler
            .schedule_correction(generation, signal.now_ms(), input);
        self.finish_scheduler_step(effects, previous, None)
    }

    #[must_use]
    pub fn suggestion(&self) -> Option<&CorrectionSuggestion> {
        self.suggestion.as_ref()
    }

    pub fn dismiss_suggestion(&mut self, suggestion_id: crate::SuggestionId) {
        if self
            .suggestion
            .as_ref()
            .is_some_and(|s| s.suggestion_id() == suggestion_id)
        {
            self.suggestion = None;
        }
    }

    pub fn accept_suggestion(
        &mut self,
        suggestion_id: crate::SuggestionId,
        transaction_id: crate::TransactionId,
        target: crate::TargetSnapshot,
        original_digest: crate::TextDigest,
    ) -> Result<crate::PendingTransaction, AiError> {
        let suggestion = self
            .suggestion
            .as_ref()
            .filter(|suggestion| suggestion.suggestion_id() == suggestion_id)
            .ok_or(AiError::EditTransactionStale {
                transaction_id: transaction_id.get(),
            })?;
        if !suggestion.is_current(
            self.generation,
            suggestion.context_revision(),
            &crate::TextTarget::new(target.session(), target.anchor(), target.head()),
            original_digest,
        ) {
            return Err(AiError::EditTransactionStale {
                transaction_id: transaction_id.get(),
            });
        }
        Ok(crate::EditTransaction::begin_suggestion(
            suggestion,
            transaction_id,
        ))
    }

    pub fn apply_accepted_edit(
        &mut self,
        transaction: &mut crate::EditTransaction,
        target: &crate::TargetSnapshot,
        replacement: String,
    ) -> Result<crate::AppliedEdit, AiError> {
        let digest = transaction
            .original_digest()
            .ok_or(AiError::EditTransactionStale { transaction_id: 0 })?;
        let applied = transaction.apply_checked(&replacement, self.generation, target, digest)?;
        self.generation = Generation::new(self.generation.get().saturating_add(1));
        self.suggestion = None;
        Ok(applied)
    }

    ///
    /// 候选只允许本地 provider;隐私固定为 `LocalOnly`,永不进入云端。新的
    /// 快照会取消同一槽位上的旧候选请求。
    pub fn schedule_candidate_ranking(
        &mut self,
        snapshot: CandidateSnapshot,
        context: ContextWindow,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let previous = self.scheduler.current_generation();
        let generation = Generation::new(self.generation.get().saturating_add(1));
        let input = CandidateRankingInput::new(snapshot, context, RequestPrivacy::LocalOnly);
        let effects = self.scheduler.schedule_candidate(generation, now_ms, input);
        self.finish_scheduler_step(effects, previous, None)
    }

    /// L2 (Task 2) 入口：host 推送一次新的按键/L1 视图。
    /// 双重 fail-closed 校验 (stamp + provider request)；新 dispatch 取消旧槽位。
    /// 唯一 timer 事件：`WakeAt { generation, deadline_ms }`，绝对 deadline = now + budget。
    #[must_use]
    pub fn dispatch_l2(
        &mut self,
        generation: Generation,
        now_ms: u64,
        input: L2RankingInput,
        privacy: L2Privacy,
    ) -> Vec<SchedulerEffect> {
        if input.validate().is_err() {
            return Vec::new();
        }
        // Cloud 模式不越过隐私门禁：拒绝 enqueue，host 应先 update_privacy。
        if privacy == L2Privacy::Cloud && !self.cloud_requests_allowed() {
            return Vec::new();
        }
        let previous = self.scheduler.current_generation();
        let effects = self
            .scheduler
            .schedule_l2(generation, now_ms, input, privacy);
        self.finish_scheduler_step(effects, previous, None)
    }

    /// 宿主已按 Rust 的 Track B debounce 唤醒；不再开启第二个 debounce。
    /// 只读脱敏上下文，绝不读取宿主文档。
    ///
    /// 返回的是**请求窗口**，不是宿主窗口：从最新段向前整段选取，最多
    /// `L2_REQUEST_CONTEXT_SEGMENTS` 段 / `L2_REQUEST_CONTEXT_BYTES` 字节。
    /// 放不下的段整段丢弃，绝不截断单段文本。
    ///
    /// 上下文资格不符时返回 `None`（而不是返回不受信的上下文）。否则
    /// `dispatch_l2_ready` 会因「携带上下文但无 `own_context`」丢弃整条请求，
    /// 正确行为应是退回仅拼音 L2。
    pub fn l2_request_context(&self) -> Option<crate::ContextRecord> {
        if self.track_bc.context.segments.is_empty() || !self.track_bc.version_context_eligible() {
            return None;
        }
        let window = self.track_bc.context.request_window(
            crate::constants::L2_REQUEST_CONTEXT_SEGMENTS,
            crate::constants::L2_REQUEST_CONTEXT_BYTES,
        );
        // 最早的单段就可能超预算时窗口为空：返回 `None` 而不是空 `Enabled`
        // 上下文，避免线格式出现「有上下文但无段」的非法组合。
        if window.segments.is_empty() {
            return None;
        }
        Some(window)
    }

    /// 上下文可选：无上下文的 L2 请求不要求已校验的自有 L1 commit（产品契约允许
    /// 仅凭当前拼音发起的 L2）；但只要请求携带上下文，就必须仍有 `own_context`，
    /// 未校验 commit 的上下文一律 fail-closed。
    pub fn dispatch_l2_ready(
        &mut self,
        now_ms: u64,
        input: L2RankingInput,
        privacy: L2Privacy,
    ) -> Vec<SchedulerEffect> {
        let Some(config) = self.track_b_v2_config() else {
            crate::ai_probe!("[probe] dispatch_l2_ready BAIL no-v2-config");
            return Vec::new();
        };
        let carries_context = input.payload().context.is_some();
        if !config.ai_enabled
            || (carries_context && !self.track_bc.version_context_eligible())
            || self.track_bc.secure
            || input.validate().is_err()
            || (privacy == L2Privacy::Cloud && (!config.cloud_ready || config.cloud_policy != 2))
        {
            crate::ai_probe!(
                "[probe] dispatch_l2_ready BAIL ai_enabled={} carries_context={} ctx_eligible={} secure={} validate_err={} privacy={:?} cloud_ready={} cloud_policy={}",
                config.ai_enabled,
                carries_context,
                self.track_bc.version_context_eligible(),
                self.track_bc.secure,
                input.validate().is_err(),
                privacy,
                config.cloud_ready,
                config.cloud_policy,
            );
            return Vec::new();
        }
        crate::ai_probe!(
            "[probe] dispatch_l2_ready OK privacy={:?} carries_context={}",
            privacy,
            carries_context,
        );
        self.scheduler.issue_l2_ready(now_ms, input, privacy)
    }

    /// A decoder does not require prior text, but must still own the issued scheduler slot.
    pub fn local_decode_request_is_current(&self, input: &L2RankingInput) -> bool {
        self.track_b_v2_config()
            .is_none_or(|config| config.ai_enabled && config.mode == crate::L2ProviderMode::Local)
            && !self.track_bc.secure
            && !self.privacy_context.secure_input
            && (input.payload().context.is_none()
                || (self.track_bc.version_context_eligible()
                    && self.l2_request_context().as_ref() == input.payload().context.as_ref()))
            && self.scheduler.l2_slot().is_some_and(|slot| slot.issued())
            && self.scheduler.l2_input() == Some(input)
    }

    /// Native local scores additionally require a configured model and owned local context.
    pub fn local_context_request_is_current(&self, input: &L2RankingInput) -> bool {
        self.track_b_v2_config().is_some()
            && input.payload().context.is_some()
            && self.local_decode_request_is_current(input)
    }

    /// L2 取消：发出 Cancel effect 当且仅当旧槽位已 issued。
    #[must_use]
    pub fn cancel_l2(&mut self) -> Option<SchedulerEffect> {
        self.scheduler.cancel_l2()
    }

    /// L2 投递：fail-closed，校验失败返回 Stale；不伪造候选文本。
    /// 仅在 generation 匹配、request_id 对应当前槽位且 result.validate_against 通过时 emit。
    #[must_use = "handle the L2 result or stale error"]
    pub fn deliver_l2(
        &mut self,
        request_id: crate::RequestId,
        generation: Generation,
        result: L2Result,
    ) -> Result<Vec<SchedulerEffect>, AiError> {
        let slot = self
            .scheduler
            .l2_slot()
            .ok_or(AiError::ProviderRequestNotFound {
                request_id: request_id.get(),
            })?;
        if slot.request_id() != request_id || slot.generation() != generation || !slot.issued() {
            // 身份/代际/未发出 全部按 Stale 处理 — spec §14.2 列表。
            self.scheduler.reclaim_request(request_id);
            return Err(AiError::ProviderResultStale {
                request_id: request_id.get(),
            });
        }
        let Some(current) = self.scheduler.l2_input().map(L2RankingInput::request) else {
            self.scheduler.reclaim_request(request_id);
            return Err(AiError::ProviderRequestNotFound {
                request_id: request_id.get(),
            });
        };
        if result.validate_against(current).is_err() {
            self.scheduler.reclaim_request(request_id);
            return Err(AiError::ProviderResultStale {
                request_id: request_id.get(),
            });
        }
        // 成功 — 释放槽位并 emit L2Result effect。
        self.scheduler.reclaim_request(request_id);
        Ok(vec![SchedulerEffect::L2Result {
            generation,
            request_id,
            result,
        }])
    }

    /// 显式请求语音终稿精炼；普通 `Final` 生命周期不会调用此入口。
    pub fn request_voice_refinement(
        &mut self,
        text: String,
        session_id: crate::SessionId,
        locale: String,
    ) -> Vec<SchedulerEffect> {
        if !self.can_refine_voice(session_id, &text) {
            return Vec::new();
        }
        let effects = self.dispatch_voice_final(text, session_id, self.generation, locale);
        self.voice_refinement_requested = effects
            .iter()
            .any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(_)));
        effects
    }

    pub(crate) fn can_refine_voice(&self, session_id: SessionId, text: &str) -> bool {
        !self.voice_refinement_requested
            && self.session_store.tombstone().is_some_and(|tombstone| {
                tombstone.session_id == session_id && tombstone.state == VoiceState::Completed
            })
            && self
                .voice_raw_final
                .as_ref()
                .is_some_and(|(raw_session_id, raw_text)| {
                    *raw_session_id == session_id && raw_text == text
                })
    }

    /// 派发非语音生命周期 Intent；隐私策略是 Scheduler 的必经入口。
    ///
    /// 宿主传入的 `generation` 只用于调度去重。Scheduler 接受新调度时使用
    /// runtime 统一推进后的 generation，避免语音路径已推进后复用旧值。
    pub fn dispatch_at(
        &mut self,
        intent: Intent,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        // Translation has its own typed slot and never enters Rewrite/voice fallback.
        let intent = match intent {
            Intent::Translation(input) => {
                return self.schedule_translation(input, generation, now_ms);
            }
            other => other,
        };
        // 在 match 之前捕获 original_text，确保 Rejected 路径也能传给 record_effects
        let original_text_precheck = intent_text(&intent).map(str::to_owned);
        let previous = self.scheduler.current_generation();
        let (intent, privacy, original_text) = match self.route_privacy(intent) {
            Some(routed) => routed,
            None => {
                return self.finish_scheduler_step(
                    vec![self.scheduler_noop()],
                    previous,
                    original_text_precheck,
                );
            }
        };
        if generation <= self.last_dispatch_key {
            return vec![self.scheduler_noop()];
        }

        let previous = self.scheduler.current_generation();
        let next_generation =
            Generation::new(self.generation.get().saturating_add(1)).max(generation);
        let effects = self
            .scheduler
            .dispatch_at(intent, next_generation, now_ms, privacy);
        if self.scheduler.current_generation() != previous {
            self.last_dispatch_key = generation;
        }
        self.finish_scheduler_step(effects, previous, original_text)
    }

    pub fn timer_fired(&mut self, generation: Generation, now_ms: u64) -> Vec<SchedulerEffect> {
        self.last_now_ms = self.last_now_ms.max(now_ms);
        let now_ms = self.last_now_ms;
        let cloud_allowed = self.cloud_requests_allowed();
        let mut effects = self.scheduler.fire_translation(
            generation,
            now_ms,
            self.translation_cloud_allowed(),
            self.privacy_context.secure_input,
        );
        effects.extend(
            self.scheduler
                .timer_fired(generation, now_ms, cloud_allowed),
        );
        self.record_effects(&effects, None, None)
    }

    /// 接收宿主返回的 provider 结果。
    pub fn deliver(&mut self, result: ProviderResult) -> Result<Delivery, AiError> {
        let request_id = result.request_id();

        // Unknown and already reclaimed identities are always NotFound.
        let record =
            self.registry
                .get(request_id)
                .cloned()
                .ok_or(AiError::ProviderRequestNotFound {
                    request_id: request_id.get(),
                })?;

        // Identity validation precedes every mutation.
        if result.track() != record.request.track() {
            return Err(AiError::ProviderResultStale {
                request_id: request_id.get(),
            });
        }

        // Candidate ranking results never flow into the voice channel or
        // `VoiceStats`; they are handled on their own structured path.
        let candidate_snapshot = match record.request.operation() {
            ProviderOperation::CandidateRanking(input) => Some(input.snapshot().clone()),
            ProviderOperation::Correction(input) => {
                let target = input.target();
                let digest = input.original_digest();
                return Ok(self.deliver_correction(record, result, target, digest));
            }
            ProviderOperation::Translation(request) => {
                let request = request.clone();
                return Ok(self.deliver_translation(record, result, request));
            }
            ProviderOperation::Text { .. } => None,
        };
        if let Some(snapshot) = candidate_snapshot {
            return Ok(self.deliver_candidate_ranking(record, result, snapshot));
        }

        if result.generation() != record.request.generation() {
            stats::record_stale_drop(&mut self.stats);
            // Any generation mismatch belongs to this existing registry record;
            // it is stale input, not an unknown request identity. Keep both the
            // registry record and its scheduler slot available for the matching
            // result.
            return Ok(Delivery::with_outcome(crate::voice::VoiceOutcome::Dropped(
                DropReason::StaleGeneration,
            )));
        }

        // A voice request may finish only for the session that created it. The
        // tombstone is valid until Dispose, so a completed voice final can still
        // receive its refinement result without exposing it to a newer session.
        if let Some(session_id) = record.session_id
            && !self.session_matches(session_id)
        {
            self.registry.remove(request_id);
            self.scheduler.reclaim_request(request_id);
            stats::record_stale_drop(&mut self.stats);
            return Ok(Delivery::with_outcome(crate::voice::VoiceOutcome::Dropped(
                DropReason::StaleSession,
            )));
        }

        // Matching terminal results reclaim both stores atomically before output.
        let request = record.request.clone();
        let source = request.source();
        let original_input = record.original_input.clone();
        self.registry.remove(request_id);
        self.scheduler.reclaim_request(request_id);

        let status = result.status().clone();
        let output = result.into_output();
        stats::record_provider_result(&mut self.stats, source, &status);
        let succeeded_with_text = matches!(
            (&status, &output),
            (ProviderStatus::Succeeded, Some(ProviderOutput::Text(_)))
        );
        let outcome = match (&status, succeeded_with_text) {
            (ProviderStatus::Succeeded, true) => crate::voice::VoiceOutcome::Applied,
            // 成功但无文本 payload（含 CandidateReorder 等非语音结构）：此阶段按失败处理。
            (ProviderStatus::Succeeded, false) => crate::voice::VoiceOutcome::ProviderFailed,
            (ProviderStatus::Failed(_), _) => crate::voice::VoiceOutcome::ProviderFailed,
            (ProviderStatus::TimedOut, _) => crate::voice::VoiceOutcome::ProviderTimedOut,
        };
        let effects = self.apply_provider_output(request, status, output, &original_input);
        if source == Source::Voice {
            for effect in &effects {
                if let SchedulerEffect::FinalReady { final_text, .. } = effect {
                    stats::record_final(&mut self.stats, final_text.origin);
                }
            }
        }
        Ok(Delivery::with(outcome, effects))
    }

    /// Delivers a voice provider result through the shared registry identity checks.
    pub fn deliver_voice(&mut self, result: ProviderResult) -> Result<VoiceFrame, AiError> {
        let delivery = self.deliver(result)?;
        let outcome = match delivery.outcome {
            DeliveryOutcome::Voice(outcome) => outcome,
            DeliveryOutcome::Candidate(_)
            | DeliveryOutcome::Correction(_)
            | DeliveryOutcome::Translation(_) => {
                return Err(AiError::ProviderResultStale { request_id: 0 });
            }
        };
        let mut frame = self.frame(outcome, None, None);
        for effect in delivery.effects {
            match effect {
                SchedulerEffect::FinalReady { final_text, .. } => {
                    frame.final_text = Some(final_text);
                }
                effect => voice::append_scheduler_effects(&mut frame, vec![effect]),
            }
        }
        Ok(frame)
    }

    /// Applies a candidate reorder result without touching the voice channel.
    ///
    /// The snapshot identity and reorder are re-validated through the existing
    /// `CandidateSnapshot::validate_reorder`; any mismatch or failure produces a
    /// zero-side-effect outcome and never mutates the current L1 order.
    fn deliver_candidate_ranking(
        &mut self,
        record: crate::registry::RequestRecord,
        result: ProviderResult,
        snapshot: CandidateSnapshot,
    ) -> Delivery {
        let request_id = result.request_id();
        if result.generation() != record.request.generation() {
            // Stale provider output for a live identity: keep the registry
            // record and slot for a matching result, with zero voice accounting.
            return Delivery::candidate(
                CandidateDeliveryOutcome::Stale(DropReason::StaleGeneration),
                Vec::new(),
            );
        }

        let status = result.status().clone();
        let output = result.into_output();
        let reorder_effect = match (&status, &output) {
            (ProviderStatus::Succeeded, Some(ProviderOutput::CandidateReorder(reorder))) => {
                snapshot
                    .validate_reorder(reorder)
                    .ok()
                    .map(|ordered_indices| SchedulerEffect::CandidateReordered {
                        generation: snapshot.generation(),
                        composition_revision: snapshot.composition_revision(),
                        context_revision: snapshot.context_revision(),
                        ordered_indices,
                    })
            }
            _ => None,
        };

        self.registry.remove(request_id);
        self.scheduler.reclaim_request(request_id);

        match reorder_effect {
            Some(effect) => Delivery::candidate(CandidateDeliveryOutcome::Applied, vec![effect]),
            None => {
                let outcome = match status {
                    ProviderStatus::TimedOut => CandidateDeliveryOutcome::ProviderTimedOut,
                    ProviderStatus::Succeeded | ProviderStatus::Failed(_) => {
                        CandidateDeliveryOutcome::ProviderFailed
                    }
                };
                Delivery::candidate(outcome, Vec::new())
            }
        }
    }

    /// Applies a correction suggestion on its own channel.
    fn deliver_correction(
        &mut self,
        record: crate::registry::RequestRecord,
        result: ProviderResult,
        target: crate::TextTarget,
        original_digest: crate::TextDigest,
    ) -> Delivery {
        let request_id = result.request_id();
        if result.generation() != record.request.generation() {
            return Delivery::correction(
                CorrectionDeliveryOutcome::Stale(DropReason::StaleGeneration),
                Vec::new(),
            );
        }
        let status = result.status().clone();
        let output = result.into_output();
        let suggestion = match (&status, output) {
            (ProviderStatus::Succeeded, Some(ProviderOutput::Suggestion(suggestion)))
                if suggestion.generation() == record.request.generation()
                    && suggestion.target() == target
                    && suggestion.original_digest() == original_digest
                    && suggestion.context_revision() == record.request.context().revision()
                    && suggestion.confidence().get()
                        >= crate::constants::MIN_CORRECTION_CONFIDENCE_BPS =>
            {
                Some(suggestion)
            }
            _ => None,
        };
        self.registry.remove(request_id);
        self.scheduler.reclaim_request(request_id);
        match suggestion {
            Some(suggestion) => {
                self.suggestion = Some(suggestion.clone());
                Delivery::correction(
                    CorrectionDeliveryOutcome::Applied,
                    vec![SchedulerEffect::CorrectionSuggestion(suggestion)],
                )
            }
            None => {
                let outcome = match status {
                    ProviderStatus::TimedOut => CorrectionDeliveryOutcome::ProviderTimedOut,
                    ProviderStatus::Succeeded | ProviderStatus::Failed(_) => {
                        CorrectionDeliveryOutcome::ProviderFailed
                    }
                };
                Delivery::correction(outcome, Vec::new())
            }
        }
    }

    fn session_matches(&self, session_id: crate::SessionId) -> bool {
        self.session_store
            .active()
            .is_some_and(|session| session.session_id == session_id)
            || self
                .session_store
                .tombstone()
                .is_some_and(|tombstone| tombstone.session_id == session_id)
    }

    #[must_use]
    pub fn continuation(&self) -> Option<&Continuation> {
        self.continuation.as_ref()
    }

    /// Iterates over all active provider requests (from the registry).
    pub fn active_requests(&self) -> impl Iterator<Item = &ProviderRequest> {
        self.registry.iter().map(|r| &r.request)
    }

    pub const fn current_generation(&self) -> Generation {
        self.generation
    }

    /// Routes intent through privacy policy.
    /// Returns (sanitized_intent, privacy, original_text) where original_text
    /// is the pre-sanitization text for cloud intents (used for fallback).
    fn route_privacy(&self, intent: Intent) -> Option<(Intent, RequestPrivacy, Option<String>)> {
        match PrivacyPolicy::route(&self.privacy_context, &intent) {
            RouteDecision::Rejected { .. } => None,
            RouteDecision::CloudProcessing { sanitized_text } => {
                let original_text = intent_text(&intent).map(|t| t.to_owned());
                let sanitized = rewrite_intent_text(intent, sanitized_text);
                Some((sanitized, RequestPrivacy::CloudAllowed, original_text))
            }
            RouteDecision::LocalEntry { .. } | RouteDecision::LocalProcessing { .. } => {
                let orig = intent_text(&intent).map(|t| t.to_owned());
                Some((intent, RequestPrivacy::LocalOnly, orig))
            }
        }
    }

    fn finish_scheduler_step(
        &mut self,
        effects: Vec<SchedulerEffect>,
        previous: Generation,
        original_text: Option<String>,
    ) -> Vec<SchedulerEffect> {
        let mut effects = self.record_effects(&effects, original_text, None);
        let current = self.scheduler.current_generation();
        if current != previous {
            self.generation = self.generation.max(current);
            let canceled = self.scheduler.clear_translation();
            effects.extend(self.record_effects(&canceled, None, None));
            self.hide_continuation(&mut effects);
        }
        effects
    }

    fn record_effects(
        &mut self,
        effects: &[SchedulerEffect],
        original_text: Option<String>,
        session_id: Option<crate::SessionId>,
    ) -> Vec<SchedulerEffect> {
        let mut recorded = Vec::with_capacity(effects.len());
        for effect in effects {
            match effect {
                SchedulerEffect::ProviderRequest(request) => {
                    // A scheduler slot must never produce a request the host
                    // cannot later deliver. If the bounded registry rejects it,
                    // reclaim this exact scheduler identity and omit the effect.
                    let original_input = if let Some(ref s) = original_text {
                        s.clone()
                    } else {
                        request.input().unwrap_or_default().to_owned()
                    };
                    if self
                        .registry
                        .insert(request.clone(), session_id, original_input, true)
                    {
                        self.registry.snapshot_peak();
                        if !matches!(request.operation(), ProviderOperation::Translation(_)) {
                            stats::record_provider_request(&mut self.stats, request.source());
                        }
                        stats::update_peak_requests(
                            &mut self.stats,
                            self.registry
                                .iter()
                                .filter(|record| {
                                    !matches!(
                                        record.request.operation(),
                                        ProviderOperation::Translation(_)
                                    )
                                })
                                .count(),
                        );
                        recorded.push(effect.clone());
                    } else {
                        self.scheduler.reclaim_request(request.request_id());
                    }
                }
                SchedulerEffect::Cancel { request_id, .. } => {
                    // Cancel: atomically remove from registry and reclaim scheduler slot
                    if let Some(removed) = self.registry.remove(*request_id) {
                        stats::record_provider_cancel(&mut self.stats, removed.request.source());
                    }
                    self.scheduler.reclaim_request(*request_id);
                    recorded.push(effect.clone());
                }
                _ => recorded.push(effect.clone()),
            }
        }
        recorded
    }

    fn hide_continuation(&mut self, effects: &mut Vec<SchedulerEffect>) {
        if let Some(continuation) = self.continuation.as_mut()
            && continuation.hide()
        {
            effects.push(SchedulerEffect::Continuation(continuation.clone()));
        }
    }

    fn apply_provider_output(
        &mut self,
        request: ProviderRequest,
        status: ProviderStatus,
        output: Option<ProviderOutput>,
        original_input: &str,
    ) -> Vec<SchedulerEffect> {
        // 只有 `Succeeded` + `Text` 才产生可见语音效果；其余成功结构（例如
        // `CandidateReorder`）此阶段统一忽略，不污染 VoiceOutcome/VoiceStats。
        let text = match (&status, output) {
            (ProviderStatus::Succeeded, Some(ProviderOutput::Text(text))) => Some(text),
            _ => None,
        };
        match (&status, text) {
            (ProviderStatus::Succeeded, Some(text)) => match request.track() {
                Track::B => {
                    let continuation =
                        Continuation::new(request.generation(), text, request.source());
                    self.continuation = Some(continuation.clone());
                    vec![SchedulerEffect::Continuation(continuation)]
                }
                Track::C => vec![SchedulerEffect::FinalReady {
                    generation: request.generation(),
                    final_text: FinalText {
                        text,
                        origin: FinalOrigin::Refined,
                    },
                }],
            },
            // 无文本 payload 的成功结果与失败/超时同样回退到原始输入。
            (ProviderStatus::Succeeded, None)
            | (ProviderStatus::Failed(_), _)
            | (ProviderStatus::TimedOut, _) => {
                if request.track() == Track::C && !original_input.is_empty() {
                    vec![SchedulerEffect::FinalReady {
                        generation: request.generation(),
                        final_text: FinalText {
                            text: original_input.to_owned(),
                            origin: FinalOrigin::RefineFallback,
                        },
                    }]
                } else {
                    Vec::new()
                }
            }
        }
    }

    const fn scheduler_noop(&self) -> SchedulerEffect {
        SchedulerEffect::Noop {
            generation: self.scheduler.current_generation(),
        }
    }
}

fn is_stricter(old: &PrivacyContext, new: &PrivacyContext) -> bool {
    (!old.secure_input && new.secure_input)
        || ((old.allow_cloud && old.full_access) && !(new.allow_cloud && new.full_access))
}

fn intent_text(intent: &Intent) -> Option<&str> {
    match intent {
        Intent::TextEntry { text, .. }
        | Intent::Rewrite { text, .. }
        | Intent::Action { command: text, .. } => Some(text),
        Intent::Translation(input) => Some(&input.source),
    }
}

fn rewrite_intent_text(intent: Intent, sanitized: String) -> Intent {
    match intent {
        Intent::Rewrite { source, .. } => Intent::Rewrite {
            source,
            text: sanitized,
        },
        Intent::Action { source, .. } => Intent::Action {
            source,
            command: sanitized,
        },
        other => other,
    }
}

#[cfg(test)]
mod capacity_tests {
    use super::*;

    #[test]
    fn capacity_rejection_drops_untrackable_provider_effect_and_reclaims_slot() {
        let mut runtime = AiRuntime::default();
        let first = runtime.dispatch_at(
            Intent::Rewrite {
                source: crate::Source::Keyboard,
                text: "第一条".to_owned(),
            },
            Generation::new(1),
            0,
        );
        let (generation, deadline_ms) = first
            .iter()
            .find_map(|effect| match effect {
                SchedulerEffect::WakeAt {
                    generation,
                    deadline_ms,
                } => Some((*generation, *deadline_ms)),
                _ => None,
            })
            .expect("first dispatch must schedule a wake");
        let first_request = runtime
            .timer_fired(generation, deadline_ms)
            .into_iter()
            .find_map(|effect| match effect {
                SchedulerEffect::ProviderRequest(request) => Some(request),
                _ => None,
            })
            .expect("first timer must issue a request");

        // Simulate a stale scheduler slot while the active registry record is
        // still present. The next request therefore exercises the real bounded
        // insertion rejection path.
        runtime
            .scheduler
            .reclaim_request(first_request.request_id());
        let second = runtime.dispatch_at(
            Intent::Rewrite {
                source: crate::Source::Keyboard,
                text: "第二条".to_owned(),
            },
            Generation::new(2),
            50,
        );
        let (generation, deadline_ms) = second
            .iter()
            .find_map(|effect| match effect {
                SchedulerEffect::WakeAt {
                    generation,
                    deadline_ms,
                } => Some((*generation, *deadline_ms)),
                _ => None,
            })
            .expect("second dispatch must schedule a wake");
        let fired = runtime.timer_fired(generation, deadline_ms);

        assert!(
            !fired
                .iter()
                .any(|effect| matches!(effect, SchedulerEffect::ProviderRequest(_))),
            "capacity rejection must not expose an untracked ProviderRequest"
        );
        assert!(
            runtime
                .active_requests()
                .any(|request| request.request_id() == first_request.request_id()),
            "capacity rejection must preserve the existing registry record"
        );

        // The rejected identity was reclaimed, so a later Track C request can
        // still use the scheduler slot after the registry record is completed.
        runtime
            .deliver(ProviderResult::new(
                first_request.request_id(),
                first_request.generation(),
                Track::C,
                ProviderStatus::Succeeded,
                Some(ProviderOutput::Text("完成".to_owned())),
                crate::ProviderUsage::default(),
            ))
            .expect("existing request must remain deliverable");
        let third = runtime.dispatch_at(
            Intent::Rewrite {
                source: crate::Source::Keyboard,
                text: "第三条".to_owned(),
            },
            Generation::new(3),
            100,
        );
        assert!(
            third
                .iter()
                .any(|effect| matches!(effect, SchedulerEffect::WakeAt { .. })),
            "reclaimed capacity must be reusable"
        );
    }
}
