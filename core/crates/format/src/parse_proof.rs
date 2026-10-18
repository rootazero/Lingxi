//! Value-only reading evidence. Constructors validate shape; Engine re-proves current keys/readings.
use crate::ai_contract::{
    ByteSpan, ContractError, Digest, ValidatedL2Candidate, bounded_key_span, canonical_syllable,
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
        if position != self.remaining_key_span.end
            || reading.key_span != self.remaining_key_span
            || self
                .syllable_path
                .iter()
                .map(|n| &n.syllable)
                .ne(reading.normalized_syllables.iter())
        {
            return Err(ContractError::Proof);
        }
        let c = ValidatedL2Candidate {
            text: reading.text.clone(),
            normalized_syllables: reading.normalized_syllables.clone(),
            key_span: reading.key_span,
            proof_digest: self.raw_digest,
            proof_kind: crate::ai_contract::ProofKind::Exact,
            source: crate::ai_contract::CandidateSource::L2Candidate,
        };
        c.validate()
    }
}
