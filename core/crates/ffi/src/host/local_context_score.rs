//! Local-only numerical score provenance and promotion admission.
use super::{LxHostInner, l2_promotion::SlotTarget};
use crate::LxStatus;
use crate::ai_abi::{LxAiBatch, LxAiResult};
use crate::ai_wire::local_context_score::{
    LOCAL_CONTEXT_SCORE_WIRE_BYTES, LocalContextScoreResult, decode_local_context_score_result,
};
use ai::l2_contract::{BoundedLocalCandidate, L2ProviderRequest, L2RequestStamp, L2Result};
use ai::{CandidateSnapshot, L2ConfigV2, L2Privacy, TrackBCIdentity};
use format::ai_contract::{L2CandidateClaim, ProofKind, digest};

// Task7 sealed final passed; evidence: docs/eval/2026-11-10-local-context-reranker-final.json.
const LOCAL_CONTEXT_PROFILE_APPROVED: bool = true;
const PROVIDER_REVISION: &str = "onnxruntime-1.24.2-cpu-3ba85bd";
const MODEL_REVISION: &str = "827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f";
const POLICY_REVISION: &str = "local-context-v1";
const POLICY_VERSION: u32 = 1;
const MODEL_DIGEST: [u8; 32] = [
    0x82, 0x7d, 0x9e, 0xca, 0xe4, 0xfd, 0xfb, 0x8a, 0xc0, 0x6d, 0x15, 0xfb, 0xce, 0xf8, 0x27, 0x70,
    0x5a, 0x55, 0xf7, 0x2e, 0xa5, 0xe3, 0x9c, 0x96, 0xf8, 0x05, 0xf2, 0xf1, 0x35, 0x0e, 0xe5, 0x8f,
];

#[derive(Clone)]
pub(super) struct PendingLocalContext {
    config: L2ConfigV2,
    identity: Option<TrackBCIdentity>,
    context: String,
    context_digest: [u8; 32],
    // Full native L1 index paired with the existing source-bound request DTO.
    preview: Vec<(u32, BoundedLocalCandidate)>,
}

fn registered(config: &L2ConfigV2) -> bool {
    config.ai_enabled
        && config.mode == ai::L2ProviderMode::Local
        && config.local_model_identity.as_ref().is_some_and(|model| {
            model.provider_revision == PROVIDER_REVISION
                && model.model_revision == MODEL_REVISION
                && model.prompt_revision == POLICY_REVISION
        })
}

impl LxHostInner {
    /// Transport selection shares registration, never profile/promotion admission.
    pub(crate) fn has_registered_local_context_model(&self) -> bool {
        self.ai.runtime.track_b_v2_config().is_some_and(registered)
    }

    /// Native kind6 boundary: origin, bounded bytes, policy publication and terminal batch.
    /// # Safety
    /// The result payload must remain readable for its declared length within the wire cap;
    /// out_batch is non-null, aligned and writable under the caller's deliver contract.
    pub(crate) unsafe fn deliver_local_context_scores(
        &mut self,
        result: &LxAiResult,
        now_ms: u64,
        out_batch: *mut *const LxAiBatch,
    ) -> LxStatus {
        if !self.accepts_local_context_origin(now_ms) {
            return LxStatus::StaleResult;
        }
        // SAFETY: payload_slice checks null/length/cap; readability and result lifetime
        // are guaranteed by the unchanged native deliver contract above.
        let payload = unsafe {
            crate::ai_host::exports::payload_slice(
                result,
                result.payload,
                LOCAL_CONTEXT_SCORE_WIRE_BYTES,
            )
        };
        let decoded = match decode_local_context_score_result(result, payload) {
            Ok(decoded) => decoded,
            Err(_) => return LxStatus::InvalidArgument,
        };
        if let Err(status) = self.publish_local_context_scores(
            decoded,
            crate::ai_wire::identity(result.identity),
            now_ms,
        ) {
            return status;
        }
        let batch = self.ai.batch.snapshot(result.identity);
        // SAFETY: out_batch is non-null, aligned and writable for this call.
        unsafe { out_batch.write(batch) };
        LxStatus::Ok
    }

    fn local_context_profile_approved(&self) -> bool {
        #[cfg(test)]
        if let Some(approved) = self.local_context_profile_approved {
            return approved;
        }
        LOCAL_CONTEXT_PROFILE_APPROVED
    }

    /// Rebuild the model window from Engine, never from a provider-authored preview.
    pub(super) fn prepare_local_context(
        &self,
        privacy: u32,
        stamp: &L2RequestStamp,
        payload: &mut L2ProviderRequest,
        snapshot: &CandidateSnapshot,
    ) -> Option<PendingLocalContext> {
        if privacy != crate::ai_wire::l2_codec::PRIVACY_LOCAL {
            return None;
        }
        let config = self.ai.runtime.track_b_v2_config()?;
        if !registered(config) {
            return None;
        }
        let preview = self.local_context_preview(stamp, payload, snapshot)?;
        let context = self.local_context_input(stamp, payload)?;
        payload.l1_preview = preview.iter().map(|(_, c)| c.clone()).collect();
        Some(PendingLocalContext {
            config: config.clone(),
            identity: None,
            context_digest: digest(context.as_bytes()),
            context,
            preview,
        })
    }

    fn local_context_preview(
        &self,
        stamp: &L2RequestStamp,
        payload: &L2ProviderRequest,
        snapshot: &CandidateSnapshot,
    ) -> Option<Vec<(u32, BoundedLocalCandidate)>> {
        let first = snapshot.candidates().first()?;
        let length = first.text().chars().count();
        if !(ai::LOCAL_CONTEXT_MIN_TEXT_SCALARS..=ai::LOCAL_CONTEXT_MAX_TEXT_SCALARS)
            .contains(&length)
        {
            return None;
        }
        let syllables: Vec<_> = payload
            .normalized_pinyin
            .split_whitespace()
            .map(str::to_owned)
            .collect();
        let preview: Vec<_> = snapshot
            .candidates()
            .iter()
            .filter_map(|candidate| {
                let preview = super::l2::bounded_l2_preview(candidate, stamp, &syllables)?;
                self.prove_local_context_candidate(&preview, stamp)?;
                Some((u32::from(candidate.base_rank()), preview))
            })
            .take(ai::LOCAL_CONTEXT_PREVIEW_ITEMS)
            .filter(|(_, candidate)| candidate.text.chars().count() == length)
            .collect();
        // Do not replace an ineligible original first candidate with a later preview item.
        if preview.first().map(|(index, _)| *index) != Some(0) || preview.len() < 2 {
            return None;
        }
        Some(preview)
    }

    fn local_context_input(
        &self,
        stamp: &L2RequestStamp,
        payload: &L2ProviderRequest,
    ) -> Option<String> {
        let context = self.ai.runtime.l2_request_context()?;
        let prefix: String = self
            .engine
            .frame()
            .preedit
            .iter()
            .filter(|s| s.kind == engine::PreeditKind::Committed)
            .map(|s| s.text.as_str())
            .collect();
        if payload.context.as_ref() != Some(&context)
            || payload.selected_prefix != prefix
            || ai::l2_contract::context_digest(Some(&context)).ok()? != stamp.context_digest
        {
            return None;
        }
        // The frozen model window comes from the shared rule, so the production path and the
        // offline replay harness cannot drift apart.
        ai::local_context_model_input(&context, &prefix)
    }

    fn prove_local_context_candidate(
        &self,
        preview: &BoundedLocalCandidate,
        stamp: &L2RequestStamp,
    ) -> Option<()> {
        let registration = stamp.registration_stamp();
        let mut claim = L2CandidateClaim {
            text: preview.text.clone(),
            normalized_syllables: preview.normalized_syllables.clone(),
            typed_syllables: preview.normalized_syllables.clone(),
            continuation_syllables: Vec::new(),
            key_span: preview.key_span,
            proof_digest: [0; 32],
            proof_kind: ProofKind::Exact,
            source: format::ai_contract::CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&registration);
        self.engine
            .prove_l2_candidate_strict(&claim, &registration)
            .ok()
            .map(|_| ())
    }

    /// Record only an actually issued local effect, with its complete native envelope identity.
    pub(crate) fn record_local_context_request(&mut self, privacy: L2Privacy) {
        let mut identity = crate::ai_wire::identity(self.ai.last_identity());
        if let Some(pending) = self.l2_input.as_mut() {
            if privacy != L2Privacy::Local {
                pending.local_context = None;
                pending.local_decode_identity = None;
                return;
            }
            identity.request_id = pending.input.request().request_id;
            pending.local_decode_identity = Some(identity);
            if let Some(local) = pending.local_context.as_mut() {
                local.identity = Some(identity);
            }
        }
    }

    /// Origin/profile gate runs before decoding native score bytes.
    pub(crate) fn accepts_local_context_origin(&self, now_ms: u64) -> bool {
        self.local_context_profile_approved()
            && self.l2_input.as_ref().is_some_and(|pending| {
                pending.local_context.as_ref().is_some_and(|local| {
                    local.identity.is_some()
                        && registered(&local.config)
                        && self.ai.runtime.track_b_v2_config() == Some(&local.config)
                        && self
                            .ai
                            .runtime
                            .local_context_request_is_current(&pending.input)
                        && pending.frame_generation == self.generation
                        && now_ms < pending.deadline_ms
                })
            })
    }

    pub(crate) fn publish_local_context_scores(
        &mut self,
        result: LocalContextScoreResult,
        identity: TrackBCIdentity,
        now_ms: u64,
    ) -> Result<(), LxStatus> {
        let outcome = self.prepare_local_context_scores(&result, identity, now_ms);
        if outcome.is_err() {
            self.reject_current_l2_delivery(&result.request);
        }
        outcome
    }

    fn validate_local_context_scores(
        &self,
        result: &LocalContextScoreResult,
        identity: TrackBCIdentity,
        now_ms: u64,
    ) -> Result<(&PendingLocalContext, u64), LxStatus> {
        if !self.accepts_local_context_origin(now_ms) {
            return Err(LxStatus::StaleResult);
        }
        let pending = self.l2_input.as_ref().ok_or(LxStatus::StaleResult)?;
        let local = pending
            .local_context
            .as_ref()
            .ok_or(LxStatus::StaleResult)?;
        let mut current = crate::ai_wire::identity(self.ai.last_identity());
        current.request_id = pending.input.request().request_id;
        if pending.input.request() != &result.request
            || local.identity != Some(identity)
            || identity != current
            || result.model_digest != MODEL_DIGEST
            || result.policy_version != POLICY_VERSION
            || result.context_digest != local.context_digest
            || result.scores.len() != local.preview.len()
            || self.l2_decision_consumed
            || self.promotion_pending()
            || self.projection_active()
            || self.reported_first_row_count().is_none()
            || self.window_start != 0
        {
            return Err(LxStatus::StaleResult);
        }
        for ((_, candidate), score) in local.preview.iter().zip(&result.scores) {
            if candidate.source_digest != score.source_digest
                || self
                    .prove_local_context_candidate(candidate, &result.request)
                    .is_none()
            {
                return Err(LxStatus::StaleResult);
            }
        }
        Ok((local, pending.deadline_ms))
    }

    fn prepare_local_context_scores(
        &mut self,
        result: &LocalContextScoreResult,
        identity: TrackBCIdentity,
        now_ms: u64,
    ) -> Result<(), LxStatus> {
        let (local, deadline) = self.validate_local_context_scores(result, identity, now_ms)?;
        let scores: Vec<_> = local
            .preview
            .iter()
            .zip(&result.scores)
            .map(|((_, candidate), score)| ai::LocalContextScore {
                text: &candidate.text,
                with_context: score.with_context,
                without_context: score.without_context,
            })
            .collect();
        let target = ai::local_context_winner(&local.context, &scores)
            .and_then(|index| local.preview.get(index))
            .filter(|(_, candidate)| {
                !self.promotion_conflicts_with_selection_preference(&candidate.text)
            })
            .map(|(index, _)| SlotTarget::L1 { base_index: *index });
        // Reuse the ordinary empty terminal publication, without any legacy decision or tokens.
        self.publish_l2_result(L2Result {
            schema_version: format::constants::AI_CONTRACT_SCHEMA,
            request: result.request.clone(),
            replacement_candidates: Vec::new(),
            associations: Vec::new(),
            sentence_candidate: None,
            decision: None,
        })?;
        if let Some(SlotTarget::L1 { base_index }) = target {
            // A decoder match may already have staged markers for this same publication.
            if let Some(pending) = &mut self.l2_pending_promotion {
                if !pending.marked_indices.contains(&base_index) {
                    pending.marked_indices.push(base_index);
                }
            } else {
                self.stage_promotion_target(
                    SlotTarget::L1 { base_index },
                    &result.request,
                    deadline,
                    Vec::new(),
                );
            }
        }
        self.l2_decision_consumed = true;
        let _ = self.ai.runtime.cancel_l2();
        Ok(())
    }
}

#[cfg(test)]
mod tests;
