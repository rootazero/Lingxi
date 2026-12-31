//! Local whole-sentence pinyin decode admission.
//!
//! The decoder produces text only. Every character must earn its own reading
//! from the local dictionary before it may be published, and the published
//! candidates are supplements: they never claim the L1 first slot.
use super::LxHostInner;
use crate::LxStatus;
use crate::ai_abi::{LxAiBatch, LxAiResult};
use crate::ai_wire::local_decode::{LOCAL_DECODE_WIRE_BYTES, decode_local_decode_result};
use ai::l2_contract::{L2DecodeCandidate, L2DecodeResult, L2RequestStamp, L2Result};
use format::ai_contract::{CandidateSource, L2CandidateClaim, ProofKind, ValidatedL2Candidate};

/// Policy version this host accepts from a local decoder.
pub(crate) const LOCAL_DECODE_POLICY_VERSION: u32 = 1;
// SHA-256 of decoder.onnx in the explicitly selected experimental package.
pub(crate) const LOCAL_DECODE_MODEL_DIGEST: [u8; 32] = [
    0xac, 0x6f, 0xd0, 0xfb, 0xd8, 0xf3, 0x26, 0x7e, 0xf2, 0xf1, 0x9b, 0x32, 0xfe, 0xdb, 0xdd, 0x01,
    0x11, 0xda, 0x1e, 0xe8, 0x69, 0xad, 0xa4, 0xed, 0x52, 0x64, 0x4c, 0x8c, 0x03, 0xbb, 0xda, 0xbf,
];
/// Rank encoded confidence. Model scores of different models are never added,
/// so the decoder only ranks its own candidates.
const LOCAL_DECODE_RANK_BPS: u16 = 1000;

impl LxHostInner {
    /// Native kind 7 boundary: origin, bounded bytes, strict reading proof and
    /// supplement-only publication.
    /// # Safety
    /// The result payload must remain readable for its declared length within the wire cap;
    /// out_batch is non-null, aligned and writable under the caller's deliver contract.
    pub(crate) unsafe fn deliver_local_decode_result(
        &mut self,
        result: &LxAiResult,
        now_ms: u64,
        out_batch: *mut *const LxAiBatch,
    ) -> LxStatus {
        if !self.accepts_local_decode_origin(result.identity, now_ms) {
            return LxStatus::StaleResult;
        }
        // SAFETY: payload_slice checks null/length/cap; readability and result lifetime
        // are guaranteed by the unchanged native deliver contract above.
        let payload = unsafe {
            crate::ai_host::exports::payload_slice(result, result.payload, LOCAL_DECODE_WIRE_BYTES)
        };
        let decoded = match decode_local_decode_result(result, payload) {
            Ok(decoded) => decoded,
            Err(_) => return LxStatus::InvalidArgument,
        };
        if let Err(status) = self.publish_local_decode(decoded) {
            return status;
        }
        let batch = self.ai.batch.snapshot(result.identity);
        // SAFETY: out_batch is non-null, aligned and writable for this call.
        unsafe { out_batch.write(batch) };
        LxStatus::Ok
    }

    /// The decode must answer the still pending local request of this frame.
    /// The gate runs before any native byte is decoded.
    fn accepts_local_decode_origin(&self, id: crate::ai_abi::LxAiIdentity, now_ms: u64) -> bool {
        self.l2_input.as_ref().is_some_and(|pending| {
            let mut current = crate::ai_wire::identity(self.ai.last_identity());
            current.request_id = pending.input.request().request_id;
            pending.local_decode_identity == Some(current)
                && current == crate::ai_wire::identity(id)
                && self.accepts_l2_delivery(id, pending.input.request(), now_ms)
                && self
                    .ai
                    .runtime
                    .local_decode_request_is_current(&pending.input)
                && !pending.input.payload().normalized_pinyin.is_empty()
        })
    }

    fn publish_local_decode(&mut self, decoded: L2DecodeResult) -> Result<(), LxStatus> {
        if decoded.policy_version != LOCAL_DECODE_POLICY_VERSION
            || decoded.model_digest != LOCAL_DECODE_MODEL_DIGEST
        {
            return Err(LxStatus::InvalidArgument);
        }
        let pending = self.l2_input.clone().ok_or(LxStatus::StaleResult)?;
        let current = pending.input.request();
        if &decoded.request != current {
            return Err(LxStatus::StaleResult);
        }
        let syllables = self.local_decode_syllables(&pending)?;
        let candidates =
            self.prove_local_decode_candidates(current, &syllables, &decoded.candidates);
        if pending.local_context.is_some() {
            // Only the other publisher may complete this request. A second decode
            // must not overwrite the candidates while the scorer is still running.
            let slot = self.l2_input.as_mut().ok_or(LxStatus::StaleResult)?;
            slot.local_decode_identity = None;
            slot.decode_candidates = candidates;
            return Ok(());
        }
        // Even an empty standalone reply must acknowledge completion to the host.
        let result = L2Result {
            schema_version: format::constants::AI_CONTRACT_SCHEMA,
            request: current.clone(),
            replacement_candidates: candidates,
            associations: Vec::new(),
            sentence_candidate: None,
            decision: None,
        };
        self.publish_l2_result(result)?;
        let _ = self.ai.runtime.cancel_l2();
        Ok(())
    }

    /// The engine owns the reading path of the unlocked keys. A decoder result
    /// that answers another path is refused.
    fn local_decode_syllables(
        &self,
        pending: &super::l2::L2Input,
    ) -> Result<Vec<String>, LxStatus> {
        let declared = pending.input.payload().normalized_pinyin.trim();
        let engine_path = self
            .engine
            .l2_request_pinyin()
            .ok_or(LxStatus::StaleResult)?;
        if engine_path.trim() != declared {
            return Err(LxStatus::StaleResult);
        }
        let syllables: Vec<String> = declared.split_whitespace().map(str::to_owned).collect();
        if syllables.is_empty() || syllables.len() > format::constants::L2_TEXT_SCALARS {
            return Err(LxStatus::InvalidArgument);
        }
        Ok(syllables)
    }

    /// Every decoded character must be proven by the local dictionary for the
    /// exact reading path. A candidate without a reading proof is dropped.
    fn prove_local_decode_candidates(
        &self,
        current: &L2RequestStamp,
        syllables: &[String],
        decoded: &[L2DecodeCandidate],
    ) -> Vec<ValidatedL2Candidate> {
        let registration = current.registration_stamp();
        let mut ordered: Vec<&L2DecodeCandidate> = decoded.iter().collect();
        ordered.sort_by(|left, right| {
            right
                .score
                .partial_cmp(&left.score)
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        let mut proven: Vec<ValidatedL2Candidate> = Vec::with_capacity(ordered.len());
        for (index, candidate) in ordered.iter().enumerate() {
            let mut claim = L2CandidateClaim {
                text: candidate.text.clone(),
                normalized_syllables: syllables.to_vec(),
                typed_syllables: syllables.to_vec(),
                continuation_syllables: Vec::new(),
                key_span: current.remaining_key_span,
                proof_digest: [0; 32],
                proof_kind: ProofKind::Exact,
                source: CandidateSource::L2Candidate,
            };
            claim.proof_digest = claim.digest_for(&registration);
            if claim.validate().is_err() {
                continue;
            }
            let Ok(proof) = self.engine.prove_l2_candidate_strict(&claim, &registration) else {
                continue;
            };
            let rank = u16::try_from(ordered.len() - index).unwrap_or(u16::MAX);
            let Ok(validated) = ValidatedL2Candidate::from_local_proof_with_confidence(
                claim,
                &registration,
                &proof,
                rank.saturating_mul(LOCAL_DECODE_RANK_BPS),
            ) else {
                continue;
            };
            proven.push(validated);
        }
        proven
    }
}
