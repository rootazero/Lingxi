//! Translation uses the runtime's existing Scheduler, registry and delivery transaction.
use super::*;
use crate::{
    TranslationDeliveryOutcome, TranslationInput, TranslationProviderKind,
    TranslationProviderPhase, TranslationRequest,
};
impl AiRuntime {
    /// Ready L2 dispatch can advance the shared scheduler independently of the runtime.
    pub fn translation_generation_floor(&self) -> Generation {
        self.generation.max(self.scheduler.current_generation())
    }

    /// Trusted host readiness for the exact saved translation endpoint and purpose.
    /// Full access is translation-specific; neither flag grants ordinary cloud permission.
    /// Revocation clears pending and issued translation work through the existing registry.
    pub fn configure_translation_cloud(
        &mut self,
        approved: bool,
        full_access: bool,
    ) -> Vec<SchedulerEffect> {
        let changed = self.translation_cloud_approved != approved
            || self.translation_full_access != full_access;
        self.translation_cloud_approved = approved;
        self.translation_full_access = full_access;
        if changed {
            let effects = self.scheduler.clear_translation();
            return self.record_effects(&effects, None, None);
        }
        vec![]
    }

    pub(super) const fn translation_cloud_allowed(&self) -> bool {
        self.translation_cloud_approved
            && self.translation_full_access
            && !self.privacy_context.secure_input
    }

    /// Replaces the translation slot atomically, cancels its issued identity, and arms a 500ms wake.
    /// The host owns generation changes and provides monotonic millisecond snapshots. Stale
    /// generations are ignored. Empty/over-4096-scalar inputs clear the slot without dispatch.
    /// Cloud inputs are locally sanitized; network, credentials and endpoint approval remain host-owned.
    pub fn schedule_translation(
        &mut self,
        mut input: TranslationInput,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        if generation < self.generation {
            return vec![];
        }
        self.last_now_ms = self.last_now_ms.max(now_ms);
        self.generation = generation;
        if self.privacy_context.secure_input
            || (input.provider_kind == TranslationProviderKind::Cloud
                && !self.translation_cloud_allowed())
        {
            let effects = self.scheduler.clear_translation();
            return self.record_effects(&effects, None, None);
        }
        // Validate the original scalar bound before sanitization; never truncate to fit.
        if input.valid() && input.provider_kind == TranslationProviderKind::Cloud {
            input.source = crate::privacy::sanitize_for_cloud(&input.source);
        }
        let effects = self
            .scheduler
            .schedule_translation(input, generation, self.last_now_ms);
        self.record_effects(&effects, None, None)
    }
    /// Best-effort cancellation is scoped to both identifiers; an old cancel cannot clear a new slot.
    pub fn cancel_translation(
        &mut self,
        request_id: crate::RequestId,
        generation: Generation,
    ) -> Vec<SchedulerEffect> {
        let effects = self.scheduler.cancel_translation(request_id, generation);
        self.record_effects(&effects, None, None)
    }
    /// Accepts phases only for the issued local request. The first ready changes the deadline
    /// to now+60s; loading, duplicate ready and stale phases never renew it. Expired phases
    /// produce a terminal timeout through the same effect/registry transaction as timer_fired.
    pub fn translation_provider_phase(
        &mut self,
        phase: TranslationProviderPhase,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        self.last_now_ms = self.last_now_ms.max(now_ms);
        let effects = self.scheduler.translation_phase(phase, self.last_now_ms);
        self.record_effects(&effects, None, None)
    }
    pub(super) fn deliver_translation(
        &mut self,
        record: crate::registry::RequestRecord,
        result: ProviderResult,
        request: TranslationRequest,
    ) -> Delivery {
        let response = |outcome, effects| Delivery {
            outcome: DeliveryOutcome::Translation(outcome),
            effects,
        };
        if result.generation() != request.generation
            || !self.scheduler.translation_is_current(&request)
            || request.generation != self.generation
        {
            return response(TranslationDeliveryOutcome::Stale, vec![]);
        }
        if let Some(ProviderOutput::Translation(proof)) = result.output()
            && proof.request != request
        {
            return response(TranslationDeliveryOutcome::Stale, vec![]);
        }
        self.registry.remove(record.request.request_id());
        self.scheduler.reclaim_request(record.request.request_id());
        let outcome = match (result.status(), result.output()) {
            (ProviderStatus::Succeeded, Some(ProviderOutput::Translation(proof)))
                if !proof.output.text.trim().is_empty()
                    && proof.output.text.chars().count()
                        <= crate::constants::TRANSLATION_MAX_OUTPUT_SCALARS =>
            {
                return response(
                    TranslationDeliveryOutcome::Applied,
                    vec![SchedulerEffect::TranslationReady(proof.clone())],
                );
            }
            (ProviderStatus::Succeeded, _) => TranslationDeliveryOutcome::InvalidOutput,
            (ProviderStatus::Failed(_), _) => TranslationDeliveryOutcome::ProviderFailed,
            (ProviderStatus::TimedOut, _) => TranslationDeliveryOutcome::ProviderTimedOut,
        };
        response(
            outcome,
            vec![SchedulerEffect::TranslationFailed { request, outcome }],
        )
    }
}
