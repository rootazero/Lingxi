//! Shared AI value records. No runtime, platform, serialization or Engine ownership.
use crate::constants::*;

pub type EngineInstanceId = u64;
pub type Digest = [u8; 32];
pub type Syllable = String;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ByteSpan {
    pub start: u64,
    pub end: u64,
}
impl ByteSpan {
    pub fn valid(self) -> bool {
        self.start < self.end
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProofKind {
    Exact,
    DeterministicNormalized,
    /// Phase 2: Correction mode - typed_syllables differ from normalized_syllables.
    /// Only candidate_syllables need to be proven as valid readings of the text.
    Correction,
    /// Phase 3: BoundedContinuation - typed_syllables match a prefix of the candidate,
    /// and continuation_syllables represent a bounded lexical extension.
    BoundedContinuation,
    /// A sentence prefix and bounded completion, admitted by the AI context
    /// validator. Engine registration still proves the live keys and full reading.
    ContextSentence,
    /// A fixed-expression completion: the typed prefix plus a lexical continuation,
    /// proven character by character against the local lexicon.
    ExpressionCompletion,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CandidateSource {
    L1,
    L2Candidate,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CommitSource {
    L1,
    L2Candidate,
    Association,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2RegistrationStamp {
    pub composition_revision: u64,
    pub generation: u64,
    pub engine_instance: EngineInstanceId,
    pub dictionary_epoch: u64,
    pub scheme: String,
    pub raw_key_digest: Digest,
    pub normalized_key_digest: Digest,
    pub remaining_key_span: ByteSpan,
    pub context_revision: u64,
}
impl L2RegistrationStamp {
    pub fn validate(&self) -> Result<(), ContractError> {
        // Dictionary/context are epochs: zero is the Engine's initial epoch,
        // not a missing identity. They must still match the current local proof.
        if [
            self.engine_instance,
            self.composition_revision,
            self.generation,
        ]
        .contains(&0)
            || !bounded_key_span(self.remaining_key_span)
            || self.raw_key_digest == [0; 32]
            || self.normalized_key_digest == [0; 32]
            || !matches!(self.scheme.as_str(), "quanpin" | "xiaohe")
        {
            return Err(ContractError::Binding);
        }
        Ok(())
    }
}

/// Provider fields only. No local source, span or proof can be decoded here.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RawL2Candidate {
    pub text: String,
    pub pinyin: String,
    pub model_confidence_bps: u16,
    pub evidence: Option<ProviderL2Evidence>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ProviderL2Evidence {
    pub raw_key_digest: Digest,
    pub normalized_key_digest: Digest,
}
/// Untrusted local claim for the Engine's read-only reading prover.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2CandidateClaim {
    pub text: String,
    /// Phase 2: Syllables the user actually typed (may contain errors).
    /// For ProofKind::Exact, this equals normalized_syllables.
    /// For ProofKind::Correction, this may differ from normalized_syllables.
    pub typed_syllables: Vec<Syllable>,
    /// The complete canonical reading for this candidate text.
    pub normalized_syllables: Vec<Syllable>,
    /// Syllables and text appended by a context-backed fixed lexical continuation.
    /// For bounded continuation this is the suffix of `normalized_syllables`.
    pub continuation_syllables: Vec<Syllable>,
    pub key_span: ByteSpan,
    pub proof_digest: Digest,
    pub proof_kind: ProofKind,
    pub source: CandidateSource,
}
/// Untrusted structured provider claim for a context-backed sentence candidate.
/// It carries only bounded text/evidence fields; local proof and publication
/// authority remain outside this type.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SentenceContextAnchor {
    pub revision: u64,
    pub digest: Digest,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2SentenceCandidateClaim {
    pub text: String,
    pub typed_syllables: Vec<Syllable>,
    pub normalized_syllables: Vec<Syllable>,
    pub source_span: ByteSpan,
    pub completion_span: ByteSpan,
    pub context_anchor: SentenceContextAnchor,
    pub terminal: bool,
}
impl L2SentenceCandidateClaim {
    /// Structural validation only. Context equality, reading proof, and
    /// publication are deliberately owned by the local L2 validator.
    pub fn validate(&self) -> Result<(), ContractError> {
        clean_text(&self.text, SENTENCE_TEXT_SCALARS, SENTENCE_TEXT_BYTES)?;
        if !self.text.chars().all(is_han)
            || self.typed_syllables.is_empty()
            || self.typed_syllables.len() > SENTENCE_MAX_SYLLABLES
            || self.normalized_syllables.is_empty()
            || self.normalized_syllables.len() > SENTENCE_MAX_SYLLABLES
            || self.normalized_syllables.len() != self.text.chars().count()
            || self.typed_syllables.len() > self.normalized_syllables.len()
            || self
                .typed_syllables
                .iter()
                .chain(self.normalized_syllables.iter())
                .any(|s| !canonical_syllable(s))
            || self.context_anchor.revision == 0
            || self.context_anchor.digest == [0; 32]
        {
            return Err(ContractError::Proof);
        }
        let text_bytes = self.text.len() as u64;
        let completion_bytes = self
            .completion_span
            .end
            .checked_sub(self.completion_span.start)
            .ok_or(ContractError::Proof)?;
        if self.source_span.start != 0
            || self.source_span.end != self.completion_span.start
            || self.completion_span.end != text_bytes
            || !self.source_span.valid()
            || !self.completion_span.valid()
            || self.source_span.end > text_bytes
            || completion_bytes as usize > SENTENCE_COMPLETION_BYTES
            || self
                .text
                .get(self.source_span.start as usize..self.source_span.end as usize)
                .is_none()
            || self
                .text
                .get(self.completion_span.start as usize..self.completion_span.end as usize)
                .is_none()
        {
            return Err(ContractError::Proof);
        }
        Ok(())
    }
}

/// preserves the registration API; no DerefMut or public struct literal exists.
/// The proof is an equality record, not authentication: Engine registration still
/// independently checks its current keys/lexicon before issuing selectable tokens.
///
/// ```compile_fail
/// use format::ai_contract::{RawL2Candidate, ValidatedL2Candidate};
/// let raw = RawL2Candidate { text: "你".into(), pinyin: "ni".into(), model_confidence_bps: 0, evidence: None };
/// let forged: ValidatedL2Candidate = raw;
/// ```
/// ```compile_fail
/// use format::ai_contract::ValidatedL2Candidate;
/// fn forge(c: &mut ValidatedL2Candidate) { c.proof_digest = [1; 32]; }
/// ```
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValidatedL2Candidate {
    claim: L2CandidateClaim,
    model_confidence_bps: u16,
}
impl std::ops::Deref for ValidatedL2Candidate {
    type Target = L2CandidateClaim;
    fn deref(&self) -> &Self::Target {
        &self.claim
    }
}
impl ValidatedL2Candidate {
    pub fn from_local_proof(
        claim: L2CandidateClaim,
        stamp: &L2RegistrationStamp,
        proof: &crate::parse_proof::ParseProof,
    ) -> Result<Self, ContractError> {
        Self::from_local_proof_with_confidence(claim, stamp, proof, 0)
    }
    pub fn from_local_proof_with_confidence(
        claim: L2CandidateClaim,
        stamp: &L2RegistrationStamp,
        proof: &crate::parse_proof::ParseProof,
        model_confidence_bps: u16,
    ) -> Result<Self, ContractError> {
        if model_confidence_bps > 10_000 {
            return Err(ContractError::Proof);
        }
        proof.validate_candidate(stamp, &claim)?;
        Ok(Self {
            claim,
            model_confidence_bps,
        })
    }
    pub fn model_confidence_bps(&self) -> u16 {
        self.model_confidence_bps
    }
    /// FFI boundary constructor. The host has already produced a locally-proven
    /// candidate; the FFI trusts this single boundary and re-validates it on
    /// `L2Result::validate_against`. Engine re-proves it during registration.
    /// Must NOT be exposed outside the FFI boundary without the same auditing.
    pub fn from_wire(claim: L2CandidateClaim) -> Result<Self, ContractError> {
        Self::from_wire_with_confidence(claim, 0)
    }
    pub fn from_wire_with_confidence(
        claim: L2CandidateClaim,
        model_confidence_bps: u16,
    ) -> Result<Self, ContractError> {
        if model_confidence_bps > 10_000 {
            return Err(ContractError::Proof);
        }
        claim.validate()?;
        Ok(Self {
            claim,
            model_confidence_bps,
        })
    }
}
impl L2CandidateClaim {
    /// Structural validation is not a reading proof. Engine independently re-proves it.
    pub fn validate(&self) -> Result<(), ContractError> {
        let sentence = matches!(
            self.proof_kind,
            ProofKind::ContextSentence | ProofKind::ExpressionCompletion
        );
        clean_text(
            &self.text,
            if sentence {
                SENTENCE_TEXT_SCALARS
            } else {
                L2_TEXT_SCALARS
            },
            if sentence {
                SENTENCE_TEXT_BYTES
            } else {
                L2_TEXT_BYTES
            },
        )?;
        let base_count = self.normalized_syllables.len();
        let continuation_count = self.continuation_syllables.len();
        let typed_count = self.typed_syllables.len();

        // Phase 2: typed_syllables validation
        if typed_count == 0
            || typed_count
                > if sentence {
                    SENTENCE_MAX_SYLLABLES
                } else {
                    L2_TEXT_SCALARS
                }
            || self.typed_syllables.iter().any(|s| !canonical_syllable(s))
        {
            return Err(ContractError::Proof);
        }

        // ProofKind-specific validation
        match self.proof_kind {
            ProofKind::Exact => {
                // Exact: typed_syllables must equal normalized_syllables
                if self.typed_syllables != self.normalized_syllables {
                    return Err(ContractError::Proof);
                }
            }
            ProofKind::Correction => {
                // Correction: typed_syllables may differ from normalized_syllables
                // No additional constraint here; the Engine will prove normalized_syllables
                // are valid readings of the text.
            }
            ProofKind::BoundedContinuation | ProofKind::ContextSentence => {
                // BoundedContinuation: typed_syllables are the current prefix;
                // continuation_syllables are the bounded suffix of the full reading.
                if continuation_count == 0
                    || typed_count + continuation_count != base_count
                    || self.normalized_syllables[..typed_count] != self.typed_syllables
                    || (sentence
                        && self.normalized_syllables[typed_count..] != self.continuation_syllables)
                {
                    return Err(ContractError::Proof);
                }
            }
            ProofKind::ExpressionCompletion => {
                if typed_count < 4
                    || continuation_count == 0
                    || typed_count + continuation_count != base_count
                    || self.normalized_syllables[..typed_count] != self.typed_syllables
                    || self.normalized_syllables[typed_count..] != self.continuation_syllables
                {
                    return Err(ContractError::Proof);
                }
            }
            ProofKind::DeterministicNormalized => {
                // Not implemented; fail closed
                return Err(ContractError::Proof);
            }
        }

        if !self.text.chars().all(is_han)
            || !bounded_key_span(self.key_span)
            || self.proof_digest == [0; 32]
            || self.text.chars().count() != base_count
            || self.source != CandidateSource::L2Candidate
            || self.normalized_syllables.is_empty()
            || base_count
                > if sentence {
                    SENTENCE_MAX_SYLLABLES
                } else {
                    L2_TEXT_SCALARS
                }
            || continuation_count > if sentence { SENTENCE_MAX_SYLLABLES } else { 2 }
            || self
                .normalized_syllables
                .iter()
                .chain(self.continuation_syllables.iter())
                .any(|s| !canonical_syllable(s))
        {
            return Err(ContractError::Proof);
        }
        Ok(())
    }
    pub fn digest_for(&self, stamp: &L2RegistrationStamp) -> Digest {
        let mut bytes = Vec::new();
        bytes.extend_from_slice(&stamp.raw_key_digest);
        bytes.extend_from_slice(&stamp.normalized_key_digest);
        for value in [
            stamp.engine_instance,
            stamp.dictionary_epoch,
            stamp.composition_revision,
            stamp.generation,
            stamp.context_revision,
            self.key_span.start,
            self.key_span.end,
        ] {
            bytes.extend_from_slice(&value.to_le_bytes());
        }
        bytes.extend_from_slice(stamp.scheme.as_bytes());
        bytes.push(0);
        bytes.extend_from_slice(self.text.as_bytes());
        // Phase 2: Include typed_syllables in digest to prevent replay attacks
        for syllable in &self.typed_syllables {
            bytes.push(0);
            bytes.extend_from_slice(syllable.as_bytes());
        }
        bytes.push(b't'); // Separator between typed and normalized
        for syllable in self
            .normalized_syllables
            .iter()
            .chain(self.continuation_syllables.iter())
        {
            bytes.push(0);
            bytes.extend_from_slice(syllable.as_bytes());
        }
        bytes.push(match self.proof_kind {
            ProofKind::Exact => 0,
            ProofKind::DeterministicNormalized => 1,
            ProofKind::Correction => 2,
            ProofKind::BoundedContinuation => 3,
            ProofKind::ContextSentence => 4,
            ProofKind::ExpressionCompletion => 5,
        });
        digest(&bytes)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CandidateIdentity {
    pub frame_id: u64,
    pub id: u64,
    pub source: CandidateSource,
    pub text: String,
    pub key_span: ByteSpan,
    pub l1_base_id: Option<u32>,
    pub l2_token_id: Option<u64>,
    pub proof_digest: Digest,
}
impl CandidateIdentity {
    pub fn validate(&self) -> Result<(), ContractError> {
        let (scalars, bytes) = match self.source {
            CandidateSource::L1 => (COMMIT_TEXT_SCALARS, COMMIT_TEXT_BYTES),
            CandidateSource::L2Candidate => (L2_TEXT_SCALARS, L2_TEXT_BYTES),
        };
        clean_text(&self.text, scalars, bytes)?;
        if self.frame_id == 0
            || self.id == 0
            || !bounded_key_span(self.key_span)
            || self.proof_digest == [0; 32]
        {
            return Err(ContractError::Binding);
        }
        match (self.source, self.l2_token_id) {
            (CandidateSource::L1, None) => Ok(()),
            (CandidateSource::L2Candidate, Some(id))
                if id != 0 && self.l1_base_id.is_none() && self.text.chars().all(is_han) =>
            {
                Ok(())
            }
            _ => Err(ContractError::Binding),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AssociationIdentity {
    pub frame_id: u64,
    pub id: u64,
    pub source: CommitSource,
    pub text: String,
    pub anchor_digest: Digest,
}
impl AssociationIdentity {
    pub fn validate(&self) -> Result<(), ContractError> {
        clean_text(&self.text, ASSOCIATION_TEXT_SCALARS, ASSOCIATION_TEXT_BYTES)?;
        if self.frame_id == 0
            || self.id == 0
            || self.source != CommitSource::Association
            || self.anchor_digest == [0; 32]
        {
            return Err(ContractError::Binding);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, thiserror::Error)]
pub enum ContractError {
    #[error("contract capacity exceeded")]
    Capacity,
    #[error("invalid contract text")]
    Text,
    #[error("invalid contract binding")]
    Binding,
    #[error("invalid contract proof")]
    Proof,
}

pub fn bounded_key_span(span: ByteSpan) -> bool {
    span.end
        .checked_sub(span.start)
        .is_some_and(|len| len > 0 && len <= KEY_PROOF_MAX_BYTES)
}

/// Canonical key fingerprint, distinct from the raw audit digest. Current Engine keys
/// are already lowercase ASCII; preserve apostrophes because they force DAG boundaries.
/// Domain + scheme + byte length distinguishes normalized/raw equality bindings.
/// This fingerprint is not authentication or a cryptographic reading proof.
pub fn canonical_key_digest(scheme: &str, keys: &[u8]) -> Digest {
    let mut canonical = b"lingxi:canonical-keys:v1\0".to_vec();
    canonical.extend_from_slice(scheme.as_bytes());
    canonical.push(0);
    canonical.extend_from_slice(&(keys.len() as u64).to_le_bytes());
    canonical.extend(keys.iter().map(u8::to_ascii_lowercase));
    digest(&canonical)
}

pub fn canonical_syllable(text: &str) -> bool {
    !text.is_empty() && text.len() <= SYLLABLE_BYTES && text.bytes().all(|b| b.is_ascii_lowercase())
}
pub fn is_han(c: char) -> bool {
    matches!(c as u32, 0x3400..=0x4dbf | 0x4e00..=0x9fff | 0x20000..=0x2fa1f | 0x30000..=0x323af)
}
pub fn clean_text(text: &str, scalars: usize, bytes: usize) -> Result<(), ContractError> {
    if text.len() > bytes || text.chars().count() > scalars {
        return Err(ContractError::Capacity);
    }
    if text.is_empty()
        || text.trim() != text
        || text.chars().any(|c| {
            c.is_control()
                || matches!(c as u32, 0x200b..=0x200f | 0x2028..=0x202e | 0x2060..=0x206f | 0xfeff)
        })
    {
        return Err(ContractError::Text);
    }
    Ok(())
}

/// Version-1 deterministic 256-bit binding fingerprint, NOT an authentication MAC.
/// Four domain-separated FNV-1a lanes; host success remains a trusted host assertion.
/// Changing this algorithm requires a new contract schema.
pub fn digest(bytes: &[u8]) -> Digest {
    let mut out = [0; 32];
    let (lanes, _) = out.as_chunks_mut::<8>();
    for (lane, chunk) in lanes.iter_mut().enumerate() {
        let mut hash = 0xcbf29ce484222325u64 ^ (lane as u64).wrapping_mul(0x9e3779b97f4a7c15);
        for byte in bytes {
            hash = (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3);
        }
        chunk.copy_from_slice(&hash.to_le_bytes());
    }
    out
}
