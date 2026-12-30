//! Automatic and explicit requests share the same provider, scheduler and publication.
use super::LxHostInner;
use crate::LxStatus;
use crate::ai_abi::{
    LX_AI_L2_DISPATCHED, LX_AI_L2_DISPLAYED, LX_AI_L2_IN_FLIGHT, LX_AI_L2_UNAVAILABLE,
};
use ai::l2_contract::{AssociationMode, L2ProviderRequest, L2RequestStamp, context_digest};
use ai::{L2Privacy, L2ProviderMode, SchedulerEffect, TrackBCIdentity};
use format::ai_contract::digest;

#[derive(Clone, Copy, PartialEq)]
enum Trigger {
    Automatic,
    Manual,
}

fn decide_fallback(trigger: Trigger, displayed: bool, in_flight: bool, stable_short: bool) -> u32 {
    match trigger {
        Trigger::Manual if displayed => LX_AI_L2_DISPLAYED,
        Trigger::Manual if in_flight => LX_AI_L2_IN_FLIGHT,
        Trigger::Automatic if stable_short => LX_AI_L2_UNAVAILABLE,
        _ => LX_AI_L2_DISPATCHED,
    }
}

impl LxHostInner {
    pub(crate) fn start_cloud_l2(
        &mut self,
        id: TrackBCIdentity,
        now_ms: u64,
    ) -> Result<Vec<SchedulerEffect>, LxStatus> {
        self.request_l2(id, now_ms, Trigger::Automatic)
            .map(|(_, effects)| effects)
    }

    pub(crate) fn fail_l2_request(&mut self, mut id: TrackBCIdentity, now_ms: u64) -> bool {
        if self
            .l2_input
            .as_ref()
            .is_none_or(|p| p.input.request().request_id != id.request_id)
        {
            return false;
        }
        id.request_id = 0;
        if !self.ai.runtime.take_manual_l2_wake(id, now_ms) {
            return false;
        }
        self.freeze_pending_l2();
        true
    }

    pub(crate) fn manual_l2(
        &mut self,
        id: TrackBCIdentity,
        now_ms: u64,
    ) -> (u32, Vec<SchedulerEffect>) {
        self.request_l2(id, now_ms, Trigger::Manual)
            .unwrap_or((LX_AI_L2_UNAVAILABLE, vec![]))
    }

    fn request_l2(
        &mut self,
        id: TrackBCIdentity,
        now_ms: u64,
        trigger: Trigger,
    ) -> Result<(u32, Vec<SchedulerEffect>), LxStatus> {
        let config = self
            .ai
            .runtime
            .track_b_v2_config()
            .ok_or(LxStatus::StaleResult)?;
        let cloud = config.mode == L2ProviderMode::Cloud;
        let manual = trigger == Trigger::Manual;
        if !config.ai_enabled
            || self.is_wubi86()
            || self.engine.auxiliary_snapshot().active
            || ((cloud || manual)
                && (self.has_installed_order()
                    || self.window_start != 0
                    || self.reported_first_row_count() == Some(0)))
            || (cloud && (!config.cloud_ready || config.cloud_policy != 2))
            || (manual
                && (Some(id.candidate_revision) != self.ai.candidate_revision()
                    || !self.ai.runtime.accepts_manual_l2(id, now_ms)))
        {
            return Ok((LX_AI_L2_UNAVAILABLE, vec![]));
        }
        let normalized = self
            .engine
            .l2_request_pinyin()
            .ok_or(LxStatus::StaleResult)?;
        let syllables = normalized.split_whitespace().count();
        let action = decide_fallback(
            trigger,
            self.l2_overlay.is_some() || self.promoted_l2.is_some(),
            self.l2_input
                .as_ref()
                .is_some_and(|p| now_ms < p.deadline_ms),
            !manual
                && cloud
                && syllables < ai::EXPRESSION_COMPLETION_MIN_TYPED_SYLLABLES
                && self.engine.current_selection_preference().is_some(),
        );
        if action != LX_AI_L2_DISPATCHED {
            return Ok((action, vec![]));
        }
        let timing_eligible = manual
            || cloud
            || syllables > ai::L2_SHORT_SYLLABLE_LIMIT
            || now_ms.saturating_sub(
                self.ai
                    .runtime
                    .track_bc_cohort_created_ms()
                    .unwrap_or(now_ms),
            ) >= ai::L2_FOLLOW_UP_WAKE_MS;
        let privacy = if cloud {
            L2Privacy::Cloud
        } else {
            L2Privacy::Local
        };
        let input = self.prepare_l2_input(id, normalized, timing_eligible, privacy)?;
        let mut effects = self.ai.runtime.dispatch_l2_ready(now_ms, input, privacy);
        if !effects
            .iter()
            .any(|e| matches!(e, SchedulerEffect::L2Request { .. }))
        {
            self.invalidate_l2();
            return Ok((LX_AI_L2_UNAVAILABLE, vec![]));
        }
        if manual {
            self.ai.runtime.take_manual_l2_wake(id, now_ms);
        } else {
            effects.extend(
                self.ai
                    .runtime
                    .consume_track_bc_wake(id, now_ms, !timing_eligible),
            );
        }
        Ok((action, effects))
    }

    fn prepare_l2_input(
        &mut self,
        id: TrackBCIdentity,
        normalized_pinyin: String,
        timing_eligible: bool,
        privacy: L2Privacy,
    ) -> Result<ai::L2RankingInput, LxStatus> {
        let config = self
            .ai
            .runtime
            .track_b_v2_config()
            .ok_or(LxStatus::StaleResult)?;
        let local = self.engine.l2_registration_stamp();
        // 生产不再有 `continuation_enabled` feature 开关：该 flag 恒为 false，会丢掉已授权的
        // L2 语义上下文。`l2_request_context()` 只返回经授权、有界的 overlay 上下文，
        // 不读文档、不落盘。
        let context = self.ai.runtime.l2_request_context();

        // AssociationMode 的语义：
        // - Enabled: context 存在
        // - DisabledWithoutContext: context 不存在；exact/correction 仍可用
        // 有界延续由独立 timing_eligible 控制，不能用 context 推断停顿资格。
        let mode = if context.is_some() {
            AssociationMode::Enabled
        } else {
            AssociationMode::DisabledWithoutContext
        };
        let stamp = L2RequestStamp {
            schema_version: 1,
            request_id: 1,
            session_id: id.session_id,
            activation_id: id.activation_token,
            generation: local.generation,
            config_revision: config.config_revision,
            privacy_revision: config.consent_revision,
            composition_revision: local.composition_revision,
            raw_key_digest: local.raw_key_digest,
            normalized_key_digest: local.normalized_key_digest,
            remaining_key_span: local.remaining_key_span,
            selected_prefix_digest: digest(b""),
            l1_revision: id.candidate_revision,
            l1_candidate_digest: [1; 32],
            engine_instance: local.engine_instance,
            dictionary_epoch: local.dictionary_epoch,
            scheme: local.scheme.clone(),
            association_mode: mode,
            context_revision: local.context_revision,
            context_digest: context_digest(context.as_ref())
                .map_err(|_| LxStatus::InvalidArgument)?,
        };
        let selected_prefix = self
            .engine
            .frame()
            .preedit
            .iter()
            .filter(|s| s.kind == engine::PreeditKind::Committed)
            .map(|s| s.text.as_str())
            .collect::<String>();
        let payload = L2ProviderRequest {
            schema_version: 1,
            scheme: local.scheme,
            normalized_pinyin,
            selected_prefix,
            remaining_key_digest: local.normalized_key_digest,
            association_mode: mode,
            context,
            l1_preview: Vec::new(),
            timing_eligible,
        };
        self.bind_l2_dispatch(crate::ai_wire::L2DispatchEnvelope {
            privacy: if privacy == ai::L2Privacy::Cloud {
                1
            } else {
                0
            },
            stamp,
            payload,
        })
    }
}
