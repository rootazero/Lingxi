//! The translation slot belongs to the existing Scheduler and shares its request ID allocator.
use super::*;
use crate::constants::{
    TRANSLATION_CLOUD_TIMEOUT_MS, TRANSLATION_DEBOUNCE_MS, TRANSLATION_LOCAL_INFERENCE_TIMEOUT_MS,
    TRANSLATION_LOCAL_LOAD_TIMEOUT_MS,
};
use crate::{
    TranslationInput, TranslationPhase, TranslationProviderKind, TranslationProviderPhase,
    TranslationRequest,
};

#[derive(Debug)]
pub(super) struct TranslationSlot {
    pub(super) request: TranslationRequest,
    pub(super) deadline_ms: u64,
    pub(super) issued: bool,
    ready: bool,
}
impl Scheduler {
    pub(crate) fn schedule_translation(
        &mut self,
        input: TranslationInput,
        generation: Generation,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        if generation < self.generation {
            return vec![];
        }
        let mut effects = self.clear_translation();
        self.generation = generation;
        if !input.valid() {
            return effects;
        }
        let request = TranslationRequest {
            request_id: self.take_request_id(),
            generation,
            input,
        };
        let deadline_ms = now_ms.saturating_add(TRANSLATION_DEBOUNCE_MS);
        self.translation = Some(TranslationSlot {
            request,
            deadline_ms,
            issued: false,
            ready: false,
        });
        effects.push(SchedulerEffect::WakeAt {
            generation,
            deadline_ms,
        });
        effects
    }
    pub(crate) fn has_translation(&self) -> bool {
        self.translation.is_some()
    }

    pub(crate) fn clear_translation(&mut self) -> Vec<SchedulerEffect> {
        self.translation
            .take()
            .filter(|slot| slot.issued)
            .map(|slot| SchedulerEffect::Cancel {
                request_id: slot.request.request_id,
                generation: slot.request.generation,
            })
            .into_iter()
            .collect()
    }
    pub(crate) fn cancel_translation(
        &mut self,
        request_id: RequestId,
        generation: Generation,
    ) -> Vec<SchedulerEffect> {
        if self.translation.as_ref().is_some_and(|s| {
            s.request.request_id == request_id && s.request.generation == generation
        }) {
            self.clear_translation()
        } else {
            vec![]
        }
    }
    pub(crate) fn fire_translation(
        &mut self,
        generation: Generation,
        now_ms: u64,
        cloud_allowed: bool,
        secure_input: bool,
    ) -> Vec<SchedulerEffect> {
        let Some(slot) = self.translation.as_mut() else {
            return vec![];
        };
        if slot.request.generation != self.generation {
            return self.clear_translation();
        }
        if generation != slot.request.generation {
            return vec![];
        }
        if secure_input
            || (slot.request.input.provider_kind == TranslationProviderKind::Cloud
                && !cloud_allowed)
        {
            return self.clear_translation();
        }
        if now_ms < slot.deadline_ms {
            return vec![];
        }
        if slot.issued {
            let request = slot.request.clone();
            let mut effects = self.clear_translation();
            effects.push(SchedulerEffect::TranslationFailed {
                request,
                outcome: crate::TranslationDeliveryOutcome::ProviderTimedOut,
            });
            return effects;
        }
        slot.issued = true;
        let privacy = match slot.request.input.provider_kind {
            TranslationProviderKind::Cloud => RequestPrivacy::CloudAllowed,
            TranslationProviderKind::Local => RequestPrivacy::LocalOnly,
        };
        slot.deadline_ms = now_ms.saturating_add(match slot.request.input.provider_kind {
            TranslationProviderKind::Cloud => TRANSLATION_CLOUD_TIMEOUT_MS,
            TranslationProviderKind::Local => TRANSLATION_LOCAL_LOAD_TIMEOUT_MS,
        });
        let request = ProviderRequest::new(
            slot.request.request_id,
            generation,
            Track::C,
            Source::Keyboard,
            privacy,
            ProviderOperation::Translation(slot.request.clone()),
            crate::ContextBuffer::new(crate::SessionId::new(0)).snapshot(),
        );
        let mut effects = vec![
            SchedulerEffect::ProviderRequest(request),
            SchedulerEffect::WakeAt {
                generation,
                deadline_ms: slot.deadline_ms,
            },
        ];
        if slot.request.input.provider_kind == TranslationProviderKind::Local {
            effects.push(SchedulerEffect::TranslationLoading(slot.request.clone()));
        }
        effects
    }
    pub(crate) fn translation_phase(
        &mut self,
        phase: TranslationProviderPhase,
        now_ms: u64,
    ) -> Vec<SchedulerEffect> {
        let Some(slot) = self.translation.as_mut() else {
            return vec![];
        };
        if !slot.issued
            || slot.request.request_id != phase.request_id
            || slot.request.generation != phase.generation
            || slot.request.input.provider_kind != TranslationProviderKind::Local
        {
            return vec![];
        }
        if now_ms >= slot.deadline_ms {
            let request = slot.request.clone();
            let mut effects = self.clear_translation();
            effects.push(SchedulerEffect::TranslationFailed {
                request,
                outcome: crate::TranslationDeliveryOutcome::ProviderTimedOut,
            });
            return effects;
        }
        if slot.ready {
            return vec![];
        }
        match phase.phase {
            TranslationPhase::Loading => vec![],
            TranslationPhase::Ready => {
                slot.ready = true;
                slot.deadline_ms = now_ms.saturating_add(TRANSLATION_LOCAL_INFERENCE_TIMEOUT_MS);
                vec![SchedulerEffect::WakeAt {
                    generation: phase.generation,
                    deadline_ms: slot.deadline_ms,
                }]
            }
        }
    }
    pub(crate) fn translation_is_current(&self, request: &TranslationRequest) -> bool {
        self.translation
            .as_ref()
            .is_some_and(|s| s.issued && &s.request == request)
    }
}
