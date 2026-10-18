//! New L2 protocol primitives. No Scheduler or publication policy is installed here.
use crate::{ContextRecord, TrackBCError};
use format::ai_contract::{
    ByteSpan, Digest, L2RegistrationStamp, ValidatedL2Candidate, canonical_syllable, clean_text,
};
use format::constants::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AssociationMode {
    DisabledWithoutContext,
    Enabled,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2RequestStamp {
    pub schema_version: u32,
    pub request_id: u64,
    pub session_id: u64,
    pub activation_id: u64,
    pub generation: u64,
    pub config_revision: u64,
    pub privacy_revision: u64,
    pub composition_revision: u64,
    pub raw_key_digest: Digest,
    pub normalized_key_digest: Digest,
    pub remaining_key_span: ByteSpan,
    pub selected_prefix_digest: Digest,
    pub l1_revision: u64,
    pub l1_candidate_digest: Digest,
    pub engine_instance: u64,
    pub dictionary_epoch: u64,
    pub scheme: String,
    pub association_mode: AssociationMode,
    pub context_revision: u64,
}
impl L2RequestStamp {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.schema_version != AI_CONTRACT_SCHEMA
            || [
                self.request_id,
                self.session_id,
                self.activation_id,
                self.config_revision,
                self.privacy_revision,
                self.l1_revision,
            ]
            .contains(&0)
        {
            return Err(TrackBCError::Identity);
        }
        self.registration_stamp()
            .validate()
            .map_err(|_| TrackBCError::Proof)
    }
    pub fn registration_stamp(&self) -> L2RegistrationStamp {
        L2RegistrationStamp {
            composition_revision: self.composition_revision,
            generation: self.generation,
            engine_instance: self.engine_instance,
            dictionary_epoch: self.dictionary_epoch,
            scheme: self.scheme.clone(),
            raw_key_digest: self.raw_key_digest,
            normalized_key_digest: self.normalized_key_digest,
            remaining_key_span: self.remaining_key_span,
            context_revision: self.context_revision,
        }
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BoundedLocalCandidate {
    pub text: String,
    pub normalized_syllables: Vec<String>,
    pub key_span: ByteSpan,
    pub source_digest: Digest,
}
impl BoundedLocalCandidate {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        clean_text(&self.text, L2_TEXT_SCALARS, L2_TEXT_BYTES).map_err(|_| TrackBCError::Field)?;
        if !self.key_span.valid() || !syllables_valid(&self.normalized_syllables) {
            return Err(TrackBCError::Proof);
        }
        Ok(())
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2ProviderRequest {
    pub schema_version: u32,
    pub scheme: String,
    pub normalized_pinyin: String,
    pub selected_prefix: String,
    pub remaining_key_digest: Digest,
    pub association_mode: AssociationMode,
    pub context: Option<ContextRecord>,
    pub l1_preview: Vec<BoundedLocalCandidate>,
}
impl L2ProviderRequest {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.schema_version != AI_CONTRACT_SCHEMA
            || !matches!(self.scheme.as_str(), "quanpin" | "xiaohe")
            || !syllables_valid(
                &self
                    .normalized_pinyin
                    .split(' ')
                    .map(str::to_owned)
                    .collect::<Vec<_>>(),
            )
        {
            return Err(TrackBCError::Field);
        }
        if self.selected_prefix.len() > crate::MAX_CONTEXT_BYTES
            || self.l1_preview.len() > L1_PREVIEW_MAX_ITEMS
        {
            return Err(TrackBCError::Budget);
        }
        match (self.association_mode, &self.context) {
            (AssociationMode::Enabled, Some(c)) if !c.segments.is_empty() => c.validate()?,
            (AssociationMode::DisabledWithoutContext, None) => (),
            _ => return Err(TrackBCError::Field),
        }
        for candidate in &self.l1_preview {
            candidate.validate()?;
        }
        if self.owned_bytes() > L2_OWNED_BYTES {
            return Err(TrackBCError::Budget);
        }
        Ok(())
    }
    fn owned_bytes(&self) -> usize {
        self.scheme.len()
            + self.normalized_pinyin.len()
            + self.selected_prefix.len()
            + self
                .context
                .as_ref()
                .map_or(0, |c| c.segments.iter().map(|s| s.text.len() + 8).sum())
            + self
                .l1_preview
                .iter()
                .map(|c| {
                    c.text.len()
                        + c.normalized_syllables
                            .iter()
                            .map(String::len)
                            .sum::<usize>()
                        + 48
                })
                .sum::<usize>()
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AssociationAnchor {
    pub composition_revision: u64,
    pub remaining_key_digest: Digest,
    pub context_revision: u64,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Association {
    pub text: String,
    pub anchor: AssociationAnchor,
}
impl Association {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        clean_text(&self.text, ASSOCIATION_TEXT_SCALARS, ASSOCIATION_TEXT_BYTES)
            .map_err(|_| TrackBCError::Field)
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2Result {
    pub schema_version: u32,
    pub request: L2RequestStamp,
    pub replacement_candidates: Vec<ValidatedL2Candidate>,
    pub associations: Vec<Association>,
}
impl L2Result {
    /// Stale comparison uses the FULL local stamp, not only the numeric generation.
    pub fn validate_against(&self, current: &L2RequestStamp) -> Result<(), TrackBCError> {
        self.request.validate()?;
        if self.schema_version != AI_CONTRACT_SCHEMA || self.request != *current {
            return Err(TrackBCError::Identity);
        }
        if self.replacement_candidates.len() > L2_MAX_CANDIDATES
            || self.associations.len() > ASSOCIATION_MAX_ITEMS
        {
            return Err(TrackBCError::Budget);
        }
        let stamp = self.request.registration_stamp();
        let mut bytes = std::mem::size_of::<Self>();
        for (index, c) in self.replacement_candidates.iter().enumerate() {
            c.validate().map_err(|_| TrackBCError::Proof)?;
            if c.key_span != stamp.remaining_key_span || c.proof_digest != c.digest_for(&stamp) {
                return Err(TrackBCError::Proof);
            }
            if self
                .replacement_candidates
                .get(..index)
                .is_some_and(|s| s.iter().any(|old| old.text == c.text))
            {
                return Err(TrackBCError::Duplicate);
            }
            bytes += std::mem::size_of_val(c)
                + c.text.len()
                + c.normalized_syllables
                    .iter()
                    .map(|s| s.len() + std::mem::size_of::<String>())
                    .sum::<usize>();
        }
        for (index, a) in self.associations.iter().enumerate() {
            a.validate()?;
            if self.request.association_mode != AssociationMode::Enabled
                || a.anchor.composition_revision != stamp.composition_revision
                || a.anchor.remaining_key_digest != stamp.raw_key_digest
                || a.anchor.context_revision != stamp.context_revision
            {
                return Err(TrackBCError::Anchor);
            }
            if self
                .associations
                .get(..index)
                .is_some_and(|s| s.iter().any(|old| old.text == a.text))
            {
                return Err(TrackBCError::Duplicate);
            }
            bytes += std::mem::size_of_val(a) + a.text.len();
        }
        if bytes > L2_OWNED_BYTES {
            return Err(TrackBCError::Budget);
        }
        Ok(())
    }
}
fn syllables_valid(syllables: &[String]) -> bool {
    !syllables.is_empty()
        && syllables.len() <= L2_TEXT_SCALARS
        && syllables.iter().all(|s| canonical_syllable(s))
}
