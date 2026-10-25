//! Value-only reading evidence. Constructors validate shape; Engine re-proves current keys/readings.
use crate::ai_contract::{
    ByteSpan, ContractError, Digest, L2CandidateClaim, L2RegistrationStamp, bounded_key_span,
    canonical_syllable,
};
use crate::constants::L2_TEXT_SCALARS;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyllableSpan {
    pub syllable: String,
    pub key_span: ByteSpan,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReadingSpan {
    pub text: String,
    pub normalized_syllables: Vec<String>,
    pub continuation_syllables: Vec<String>,
    pub key_span: ByteSpan,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ParseProof {
    pub scheme: String,
    pub raw_digest: Digest,
    pub normalized_digest: Digest,
    pub syllable_path: Vec<SyllableSpan>,
    pub candidate_readings: Vec<ReadingSpan>,
    pub remaining_key_span: ByteSpan,
    pub engine_instance: u64,
    pub dictionary_epoch: u64,
}
impl ParseProof {
    pub fn validate(&self) -> Result<(), ContractError> {
        if self.engine_instance == 0
            || !matches!(self.scheme.as_str(), "quanpin" | "xiaohe")
            || self.raw_digest == [0; 32]
            || self.normalized_digest == [0; 32]
            || !bounded_key_span(self.remaining_key_span)
            || self.syllable_path.is_empty()
            || self.syllable_path.len() > L2_TEXT_SCALARS
            || self.candidate_readings.len() != 1
        {
            return Err(ContractError::Proof);
        }
        let mut position = self.remaining_key_span.start;
        for node in &self.syllable_path {
            if !canonical_syllable(&node.syllable)
                || !bounded_key_span(node.key_span)
                || node.key_span.end > self.remaining_key_span.end
                || node.key_span.start != position
            {
                return Err(ContractError::Proof);
            }
            position = node.key_span.end;
        }
        let Some(reading) = self.candidate_readings.first() else {
            return Err(ContractError::Proof);
        };
        let typed_syllables = if reading.continuation_syllables.is_empty() {
            reading.normalized_syllables.clone()
        } else {
            let base_count = reading
                .normalized_syllables
                .len()
                .checked_sub(reading.continuation_syllables.len())
                .ok_or(ContractError::Proof)?;
            reading.normalized_syllables[..base_count].to_vec()
        };
        if position != self.remaining_key_span.end
            || reading.key_span != self.remaining_key_span
            || self
                .syllable_path
                .iter()
                .map(|n| &n.syllable)
                .ne(typed_syllables.iter())
        {
            return Err(ContractError::Proof);
        }
        let (typed_syllables, proof_kind) = if reading.continuation_syllables.is_empty() {
            (
                reading.normalized_syllables.clone(),
                crate::ai_contract::ProofKind::Exact,
            )
        } else {
            let base_count = reading
                .normalized_syllables
                .len()
                .checked_sub(reading.continuation_syllables.len())
                .ok_or(ContractError::Proof)?;
            (
                reading.normalized_syllables[..base_count].to_vec(),
                crate::ai_contract::ProofKind::BoundedContinuation,
            )
        };
        let c = L2CandidateClaim {
            text: reading.text.clone(),
            typed_syllables,
            normalized_syllables: reading.normalized_syllables.clone(),
            continuation_syllables: reading.continuation_syllables.clone(),
            key_span: reading.key_span,
            proof_digest: self.raw_digest,
            proof_kind,
            source: crate::ai_contract::CandidateSource::L2Candidate,
        };
        c.validate()
    }

    /// Compare locally produced reading evidence with the frozen request. This
    /// checks bindings, not provenance: only the local Engine may supply this proof.
    pub fn validate_candidate(
        &self,
        stamp: &L2RegistrationStamp,
        candidate: &L2CandidateClaim,
    ) -> Result<(), ContractError> {
        self.validate()?;
        stamp.validate()?;
        candidate.validate()?;
        if self.engine_instance != stamp.engine_instance
            || self.dictionary_epoch != stamp.dictionary_epoch
            || self.scheme != stamp.scheme
            || self.raw_digest != stamp.raw_key_digest
            || self.normalized_digest != stamp.normalized_key_digest
            || self.remaining_key_span != stamp.remaining_key_span
            || candidate.key_span != self.remaining_key_span
            || candidate.proof_digest != candidate.digest_for(stamp)
            || self.candidate_readings.first().is_none_or(|reading| {
                reading.text != candidate.text
                    || reading.normalized_syllables != candidate.normalized_syllables
                    || reading.continuation_syllables != candidate.continuation_syllables
            })
        {
            return Err(ContractError::Binding);
        }
        Ok(())
    }
}
