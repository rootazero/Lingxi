//! New L2 protocol primitives. No Scheduler or publication policy is installed here.
use crate::l2_promotion::DecisionClaim;
use crate::{ContextRecord, TrackBCError};
use format::ai_contract::{
    AssociationIdentity, ByteSpan, CandidateSource, CommitSource, Digest, L2CandidateClaim,
    L2RegistrationStamp, L2SentenceCandidateClaim, ProofKind, ValidatedL2Candidate,
    canonical_syllable, clean_text, digest,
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
    /// Fingerprint of bounded context, including segment identities.
    pub context_digest: Digest,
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
            || self.selected_prefix_digest == [0; 32]
            || self.l1_candidate_digest == [0; 32]
            || self.context_digest == [0; 32]
        {
            return Err(TrackBCError::Identity);
        }
        self.registration_stamp()
            .validate()
            .map_err(|_| TrackBCError::Proof)
    }
    /// Equality binding only. The receiver must validate before registration.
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
        if !format::ai_contract::bounded_key_span(self.key_span)
            || self.source_digest == [0; 32]
            || !syllables_valid(&self.normalized_syllables)
        {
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
    /// Explicit scheduler eligibility for a bounded continuation. This is
    /// independent of context capability and survives the retained request.
    pub timing_eligible: bool,
}
impl L2ProviderRequest {
    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.schema_version != AI_CONTRACT_SCHEMA
            || self.remaining_key_digest == [0; 32]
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
        if self.selected_prefix.chars().any(char::is_control)
            || self.selected_prefix.len() > crate::MAX_CONTEXT_BYTES
            || self.l1_preview.len() > L1_PREVIEW_MAX_ITEMS
        {
            return Err(TrackBCError::Budget);
        }
        validate_context(self.association_mode, self.context.as_ref())?;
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
    pub context_digest: Digest,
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
/// Compatibility/FFI carrier only. Public fields and `validate_against` check
/// shape/equality, NOT local key/reading provenance. Use `validate_locally` on
/// raw Provider output for new consumers; Engine independently revalidates it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2Result {
    pub schema_version: u32,
    pub request: L2RequestStamp,
    pub replacement_candidates: Vec<ValidatedL2Candidate>,
    pub associations: Vec<Association>,
    /// Untrusted sentence evidence retained for local context revalidation.
    pub sentence_candidate: Option<L2SentenceCandidateClaim>,
    pub decision: Option<DecisionClaim>,
}
impl L2Result {
    /// Stale comparison uses the FULL local stamp, not only the numeric generation.
    pub fn validate_against(&self, current: &L2RequestStamp) -> Result<(), TrackBCError> {
        self.request.validate()?;
        current.validate()?;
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
                    .chain(c.typed_syllables.iter())
                    .chain(c.continuation_syllables.iter())
                    .map(|s| s.len() + std::mem::size_of::<String>())
                    .sum::<usize>();
        }
        if let Some(sentence) = &self.sentence_candidate {
            sentence.validate().map_err(|_| TrackBCError::Proof)?;
            bytes += std::mem::size_of_val(sentence)
                + sentence.text.len()
                + sentence
                    .typed_syllables
                    .iter()
                    .chain(sentence.normalized_syllables.iter())
                    .map(|s| s.len() + std::mem::size_of::<String>())
                    .sum::<usize>();
        }
        for (index, a) in self.associations.iter().enumerate() {
            a.validate()?;
            if self.request.association_mode != AssociationMode::Enabled
                || a.anchor.composition_revision != stamp.composition_revision
                || a.anchor.remaining_key_digest != stamp.normalized_key_digest
                || a.anchor.context_revision != stamp.context_revision
                || a.anchor.context_digest != self.request.context_digest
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

    /// Re-prove candidates decoded from the binary result without converting
    /// them through the lossy raw provider carrier.
    pub fn revalidate_locally(
        &self,
        current: &L2RequestStamp,
        context: Option<&ContextRecord>,
        extra_candidate: Option<L2CandidateClaim>,
        mut prove_reading: impl FnMut(
            &L2CandidateClaim,
            &L2RegistrationStamp,
        ) -> Option<format::parse_proof::ParseProof>,
    ) -> Result<LocallyValidatedL2Result, TrackBCError> {
        self.validate_against(current)?;
        validate_context(current.association_mode, context)?;
        if current.context_digest != context_digest(context)? {
            return Err(TrackBCError::Identity);
        }
        let stamp = current.registration_stamp();
        let mut candidates = Vec::new();
        for (index, (candidate, confidence)) in self
            .replacement_candidates
            .iter()
            .map(|candidate| (&**candidate, candidate.model_confidence_bps()))
            .chain(extra_candidate.as_ref().map(|candidate| (candidate, 0)))
            .enumerate()
        {
            if candidate.proof_kind == ProofKind::ContextSentence {
                continue; // Rebuild only from context-bound structured evidence below.
            }
            let duplicate = candidates
                .iter()
                .position(|(old, _): &(ValidatedL2Candidate, usize)| old.text == candidate.text);
            // A completion never owns a text that another kind also covers.
            let replaces_completion = duplicate.is_some_and(|position| {
                candidates[position].0.proof_kind == ProofKind::ExpressionCompletion
                    && candidate.proof_kind != ProofKind::ExpressionCompletion
            });
            if duplicate.is_some() && !replaces_completion {
                continue;
            }
            let Some(proof) = prove_reading(candidate, &stamp) else {
                continue;
            };
            if let Ok(validated) = ValidatedL2Candidate::from_local_proof_with_confidence(
                candidate.clone(),
                &stamp,
                &proof,
                confidence,
            ) {
                match duplicate {
                    Some(position) if replaces_completion => {
                        candidates[position] = (validated, index);
                    }
                    _ => candidates.push((validated, index)),
                }
            }
        }
        rank_validated_candidates(&mut candidates);
        let sentence = validate_sentence_candidate(
            self.sentence_candidate.as_ref(),
            current,
            context,
            &mut prove_reading,
        );
        append_sentence_candidate(&mut candidates, sentence.as_ref());
        let result = L2Result {
            schema_version: AI_CONTRACT_SCHEMA,
            request: current.clone(),
            replacement_candidates: retain_completion_within_cap(candidates)
                .into_iter()
                .map(|(candidate, _)| candidate)
                .collect(),
            associations: Vec::new(),
            sentence_candidate: sentence.and(self.sentence_candidate.clone()),
            decision: self.decision.clone(),
        };
        result.validate_against(current)?;
        Ok(LocallyValidatedL2Result {
            result,
            associations: Vec::new(),
        })
    }
}
fn validate_sentence_candidate(
    sentence: Option<&L2SentenceCandidateClaim>,
    request: &L2RequestStamp,
    context: Option<&ContextRecord>,
    prove_reading: &mut impl FnMut(
        &L2CandidateClaim,
        &L2RegistrationStamp,
    ) -> Option<format::parse_proof::ParseProof>,
) -> Option<ValidatedL2Candidate> {
    let sentence = sentence?;
    sentence.validate().ok()?;
    let context = context?;
    if request.association_mode != AssociationMode::Enabled
        || sentence.context_anchor.revision != request.context_revision
        || sentence.context_anchor.digest != request.context_digest
        || !sentence.terminal
        || sentence.normalized_syllables[..sentence.typed_syllables.len()]
            != sentence.typed_syllables
        || sentence.text[..sentence.source_span.end as usize]
            .chars()
            .count()
            != sentence.typed_syllables.len()
    {
        return None;
    }
    // Closure evidence is structural: an anchored terminal claim, contiguous
    // typed prefix and bounded completion, followed by the local reading proof.
    // Context text is evidence, never a template whitelist or an instruction.
    if context.segments.is_empty()
        || sentence.typed_syllables.len() < 3
        || context.segments.iter().any(|segment| {
            segment.text.contains(&sentence.text) || sentence.text.contains(&segment.text)
        })
    {
        return None;
    }
    let stamp = request.registration_stamp();
    let mut candidate = L2CandidateClaim {
        text: sentence.text.clone(),
        typed_syllables: sentence.typed_syllables.clone(),
        normalized_syllables: sentence.normalized_syllables.clone(),
        continuation_syllables: sentence.normalized_syllables[sentence.typed_syllables.len()..]
            .to_vec(),
        key_span: stamp.remaining_key_span,
        proof_digest: [1; 32],
        proof_kind: ProofKind::ContextSentence,
        source: CandidateSource::L2Candidate,
    };
    candidate.proof_digest = candidate.digest_for(&stamp);
    let proof = prove_reading(&candidate, &stamp)?;
    ValidatedL2Candidate::from_local_proof(candidate, &stamp, &proof).ok()
}

fn append_sentence_candidate(
    candidates: &mut Vec<(ValidatedL2Candidate, usize)>,
    sentence: Option<&ValidatedL2Candidate>,
) {
    let Some(sentence) = sentence else { return };
    if candidates
        .iter()
        .any(|(candidate, _)| candidate.text == sentence.text)
    {
        return;
    }
    // Ranking already keeps completions contiguous at the tail. The sentence is
    // inserted ahead of that tier so a later slot cut can never truncate it,
    // while the four previous kinds keep their existing placement.
    let insert_at = candidates
        .iter()
        .position(|(candidate, _)| candidate.proof_kind == ProofKind::ExpressionCompletion)
        .unwrap_or(candidates.len());
    candidates.insert(insert_at, (sentence.clone(), insert_at));
}

fn retain_completion_within_cap(
    mut candidates: Vec<(ValidatedL2Candidate, usize)>,
) -> Vec<(ValidatedL2Candidate, usize)> {
    if candidates.len() <= L2_MAX_CANDIDATES {
        return candidates;
    }
    let Some(completion_index) = candidates
        .iter()
        .position(|(candidate, _)| candidate.proof_kind == ProofKind::ExpressionCompletion)
    else {
        candidates.truncate(L2_MAX_CANDIDATES);
        return candidates;
    };
    let completion = candidates.remove(completion_index);
    candidates.truncate(L2_MAX_CANDIDATES - 1);
    candidates.push(completion);
    candidates
}

fn rank_validated_candidates(candidates: &mut [(ValidatedL2Candidate, usize)]) {
    candidates.sort_by(|(left, left_index), (right, right_index)| {
        let left_completion = left.proof_kind == ProofKind::ExpressionCompletion;
        let right_completion = right.proof_kind == ProofKind::ExpressionCompletion;
        // Completions are a hard last tier, ahead of confidence: even a 95%
        // completion must not displace a lower-confidence existing kind.
        left_completion
            .cmp(&right_completion)
            .then_with(|| {
                right
                    .model_confidence_bps()
                    .cmp(&left.model_confidence_bps())
            })
            .then_with(|| proof_rank(right.proof_kind).cmp(&proof_rank(left.proof_kind)))
            .then_with(|| fuzzy_distance(left).cmp(&fuzzy_distance(right)))
            .then_with(|| left.text.cmp(&right.text))
            .then_with(|| left_index.cmp(right_index))
    });
}

fn proof_rank(kind: ProofKind) -> i8 {
    match kind {
        ProofKind::Exact => 3,
        ProofKind::BoundedContinuation => 2,
        ProofKind::Correction => 1,
        ProofKind::DeterministicNormalized | ProofKind::ContextSentence => 0,
        ProofKind::ExpressionCompletion => -1,
    }
}

fn fuzzy_distance(candidate: &ValidatedL2Candidate) -> usize {
    candidate
        .typed_syllables
        .iter()
        .zip(candidate.normalized_syllables.iter())
        .filter(|(typed, normalized)| typed != normalized)
        .count()
        + candidate
            .typed_syllables
            .len()
            .abs_diff(candidate.normalized_syllables.len())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AssociationKind {
    Association,
}
impl AssociationKind {
    pub fn wire_value(self) -> &'static str {
        "association"
    }
    pub fn from_wire(value: &str) -> Result<Self, TrackBCError> {
        match value {
            "association" => Ok(Self::Association),
            _ => Err(TrackBCError::Field),
        }
    }
}
impl AssociationMode {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::DisabledWithoutContext => "disabled_without_context",
            Self::Enabled => "enabled",
        }
    }
    pub fn from_wire(value: &str) -> Result<Self, TrackBCError> {
        match value {
            "disabled_without_context" => Ok(Self::DisabledWithoutContext),
            "enabled" => Ok(Self::Enabled),
            _ => Err(TrackBCError::Field),
        }
    }
}
pub use format::ai_contract::{ProviderL2Evidence, RawL2Candidate as L2ProviderWord};
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2ProviderAssociation {
    pub text: String,
    pub kind: AssociationKind,
}
/// No local stamp, source, selectable token or trusted proof can arrive here.
/// The decoder must cap HTTP accumulation at PROVIDER_RESPONSE_BYTES, reject
/// unknown/missing fields and allocate strings only within that byte budget.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct L2ProviderResponse {
    pub words: Vec<L2ProviderWord>,
    pub associations: Vec<L2ProviderAssociation>,
    /// Untrusted structured sentence evidence; only local validation admits it.
    pub sentence_candidate: Option<L2SentenceCandidateClaim>,
    /// Optional structured decision. It is a *claim* only: the host re-derives
    /// every clue and gate input locally (`DecisionClaim::resolve`).
    pub decision: Option<DecisionClaim>,
}
/// A consume-once identity, not authority by itself. The future accept owner must
/// atomically consume this tuple; clones do NOT grant another acceptance.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AssociationAcceptToken {
    pub request_id: u64,
    pub frame_id: u64,
    pub association_id: u64,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ValidatedAssociation {
    pub kind: AssociationKind,
    pub identity: AssociationIdentity,
    pub anchor: AssociationAnchor,
    pub accept_token: AssociationAcceptToken,
}
/// Only the local validation boundary constructs this wrapper. Its compatibility
/// records still grant no Engine selection authority; registration re-proves them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LocallyValidatedL2Result {
    result: L2Result,
    associations: Vec<ValidatedAssociation>,
}
impl LocallyValidatedL2Result {
    pub fn as_result(&self) -> &L2Result {
        &self.result
    }
    /// Derive supplement choices after a separately granted promotion. The
    /// original validated result remains available for token registration.
    pub fn excluding_text(&self, text: Option<&str>) -> Self {
        let mut result = self.clone();
        result
            .result
            .replacement_candidates
            .retain(|candidate| Some(candidate.text.as_str()) != text);
        result
    }
    pub fn registration_input(&self) -> (&[ValidatedL2Candidate], L2RegistrationStamp) {
        (
            &self.result.replacement_candidates,
            self.result.request.registration_stamp(),
        )
    }
    pub fn associations(&self) -> &[ValidatedAssociation] {
        &self.associations
    }
    /// Append already locally proven candidates after the ranked provider candidates.
    /// The appended order is preserved because scores of different models are never
    /// compared with each other.
    pub fn with_appended_candidates(&self, extra: Vec<ValidatedL2Candidate>) -> Self {
        if extra.is_empty() {
            return self.clone();
        }
        let mut result = self.clone();
        result.result.replacement_candidates.extend(extra);
        result
    }
}

/// Maximum number of decoded candidates carried by one local decode result.
pub const L2_DECODE_MAX_CANDIDATES: usize = 8;
/// One whole-sentence candidate produced by the local pinyin decoder. The score
/// is model internal and only orders candidates inside this decode set.
#[derive(Clone, Debug, PartialEq)]
pub struct L2DecodeCandidate {
    pub text: String,
    pub score: f32,
}

/// Versioned local pinyin decode result. It carries no reading proof: the host
/// re-proves every character against the local dictionary before publication.
#[derive(Clone, Debug, PartialEq)]
pub struct L2DecodeResult {
    pub schema_version: u32,
    pub request: L2RequestStamp,
    pub model_digest: Digest,
    pub policy_version: u32,
    pub candidates: Vec<L2DecodeCandidate>,
}
impl L2DecodeResult {
    /// Schema version of the decode contract.
    pub const SCHEMA_VERSION: u32 = AI_CONTRACT_SCHEMA;

    pub fn validate(&self) -> Result<(), TrackBCError> {
        if self.schema_version != AI_CONTRACT_SCHEMA
            || self.model_digest == [0; 32]
            || self.policy_version == 0
        {
            return Err(TrackBCError::Identity);
        }
        self.request.validate()?;
        if self.candidates.len() > L2_DECODE_MAX_CANDIDATES {
            return Err(TrackBCError::Budget);
        }
        for (index, candidate) in self.candidates.iter().enumerate() {
            clean_text(&candidate.text, L2_TEXT_SCALARS, L2_TEXT_BYTES)
                .map_err(|_| TrackBCError::Field)?;
            if !candidate.score.is_finite() {
                return Err(TrackBCError::Field);
            }
            if self.candidates[..index]
                .iter()
                .any(|previous| previous.text == candidate.text)
            {
                return Err(TrackBCError::Duplicate);
            }
        }
        Ok(())
    }
}
impl L2ProviderResponse {
    /// `prove_reading` MUST call the local Engine reading/key prover for this
    /// text, not decode a Provider-supplied ParseProof. Equality fingerprints
    /// are deliberately not authentication. `first_row` is the L1 first-row view.
    pub fn validate_locally(
        &self,
        request: &L2RequestStamp,
        current: &L2RequestStamp,
        context: Option<&ContextRecord>,
        first_row: &[String],
        prove_reading: impl FnMut(
            &L2CandidateClaim,
            &L2RegistrationStamp,
        ) -> Option<format::parse_proof::ParseProof>,
    ) -> Result<LocallyValidatedL2Result, TrackBCError> {
        self.validate_locally_with_sentence_candidate(
            request,
            current,
            context,
            first_row,
            None,
            self.sentence_candidate.clone(),
            prove_reading,
        )
    }

    pub fn validate_locally_with_extra_candidate(
        &self,
        request: &L2RequestStamp,
        current: &L2RequestStamp,
        context: Option<&ContextRecord>,
        first_row: &[String],
        extra_candidate: Option<L2CandidateClaim>,
        prove_reading: impl FnMut(
            &L2CandidateClaim,
            &L2RegistrationStamp,
        ) -> Option<format::parse_proof::ParseProof>,
    ) -> Result<LocallyValidatedL2Result, TrackBCError> {
        self.validate_locally_with_sentence_candidate(
            request,
            current,
            context,
            first_row,
            extra_candidate,
            self.sentence_candidate.clone(),
            prove_reading,
        )
    }

    /// Bind sentence evidence to the current request and local reading proof,
    /// preserving ordinary candidate priority in the shared publication budget.
    #[allow(clippy::too_many_arguments)] // Keep both optional claims on the shared validation boundary.
    pub fn validate_locally_with_sentence_candidate(
        &self,
        request: &L2RequestStamp,
        current: &L2RequestStamp,
        context: Option<&ContextRecord>,
        first_row: &[String],
        extra_candidate: Option<L2CandidateClaim>,
        sentence_candidate: Option<L2SentenceCandidateClaim>,
        mut prove_reading: impl FnMut(
            &L2CandidateClaim,
            &L2RegistrationStamp,
        ) -> Option<format::parse_proof::ParseProof>,
    ) -> Result<LocallyValidatedL2Result, TrackBCError> {
        request.validate()?;
        current.validate()?;
        if request != current {
            return Err(TrackBCError::Identity);
        }
        validate_context(request.association_mode, context)?;
        if request.context_digest != context_digest(context)? {
            return Err(TrackBCError::Identity);
        }
        self.validate_budget()?;
        let stamp = request.registration_stamp();
        let mut pending = Vec::new();
        for (index, word) in self.words.iter().enumerate() {
            let Some((candidate, confidence)) = word.local_claim(&stamp) else {
                continue;
            };
            if pending
                .iter()
                .any(|(old, _, _): &(L2CandidateClaim, u16, usize)| old.text == candidate.text)
            {
                continue;
            }
            pending.push((candidate, confidence, index));
        }
        let extra_index = self.words.len();
        for candidate in extra_candidate.into_iter() {
            if pending
                .iter()
                .any(|(old, _, _): &(L2CandidateClaim, u16, usize)| old.text == candidate.text)
            {
                continue;
            }
            pending.push((candidate, 0, extra_index));
        }
        let mut candidates = Vec::new();
        for (candidate, confidence, index) in pending {
            let Some(proof) = prove_reading(&candidate, &stamp) else {
                continue;
            };
            if let Ok(validated) = ValidatedL2Candidate::from_local_proof_with_confidence(
                candidate, &stamp, &proof, confidence,
            ) {
                candidates.push((validated, index));
            }
        }
        rank_validated_candidates(&mut candidates);
        let sentence = validate_sentence_candidate(
            sentence_candidate.as_ref(),
            request,
            context,
            &mut prove_reading,
        );
        append_sentence_candidate(&mut candidates, sentence.as_ref());
        let candidates = retain_completion_within_cap(
            candidates
                .into_iter()
                .filter(|(candidate, _)| !first_row.contains(&candidate.text))
                .collect(),
        )
        .into_iter()
        .map(|(candidate, _)| candidate)
        .collect();
        let associations = self.clean_associations(request);
        let result = L2Result {
            schema_version: AI_CONTRACT_SCHEMA,
            request: request.clone(),
            replacement_candidates: candidates,
            associations: associations
                .iter()
                .map(|a| Association {
                    text: a.identity.text.clone(),
                    anchor: a.anchor.clone(),
                })
                .collect(),
            sentence_candidate: sentence.and(sentence_candidate),
            decision: self.decision.clone(),
        };
        result.validate_against(current)?;
        Ok(LocallyValidatedL2Result {
            result,
            associations,
        })
    }
    fn validate_budget(&self) -> Result<(), TrackBCError> {
        // Account for all decoded records, including those dropped by truncation.
        let mut bytes = std::mem::size_of::<Self>()
            .saturating_add(
                self.words
                    .capacity()
                    .saturating_mul(std::mem::size_of::<L2ProviderWord>()),
            )
            .saturating_add(
                self.associations
                    .capacity()
                    .saturating_mul(std::mem::size_of::<L2ProviderAssociation>()),
            );
        for word in &self.words {
            bytes = bytes
                .saturating_add(word.text.capacity())
                .saturating_add(word.pinyin.capacity());
        }
        for association in &self.associations {
            bytes = bytes.saturating_add(association.text.capacity());
        }
        if bytes > PROVIDER_RESPONSE_BYTES {
            return Err(TrackBCError::Budget);
        }
        Ok(())
    }
    fn clean_associations(&self, request: &L2RequestStamp) -> Vec<ValidatedAssociation> {
        if request.association_mode == AssociationMode::DisabledWithoutContext {
            return Vec::new();
        }
        let mut out: Vec<ValidatedAssociation> = Vec::new();
        for raw in &self.associations {
            if raw.text.len() > ASSOCIATION_TEXT_BYTES {
                continue;
            }
            let text = cleaned(&raw.text);
            if clean_text(&text, ASSOCIATION_TEXT_SCALARS, ASSOCIATION_TEXT_BYTES).is_err()
                || out.iter().any(|a| a.identity.text == text)
            {
                continue;
            }
            let anchor = AssociationAnchor {
                composition_revision: request.composition_revision,
                remaining_key_digest: request.normalized_key_digest,
                context_revision: request.context_revision,
                context_digest: request.context_digest,
            };
            let id = out.len() as u64 + 1;
            out.push(ValidatedAssociation {
                kind: AssociationKind::Association,
                // Provisional request-scoped frame namespace. Publication binds
                // the rendered frame; source is part of identity, never text alone.
                identity: AssociationIdentity {
                    frame_id: request.request_id,
                    id,
                    source: CommitSource::Association,
                    text,
                    anchor_digest: anchor.binding_digest(),
                },
                anchor,
                accept_token: AssociationAcceptToken {
                    request_id: request.request_id,
                    frame_id: request.request_id,
                    association_id: id,
                },
            });
            if out.len() == ASSOCIATION_MAX_ITEMS {
                break;
            }
        }
        out
    }
}
trait LocalClaim {
    fn local_claim(&self, stamp: &L2RegistrationStamp) -> Option<(L2CandidateClaim, u16)>;
}
impl LocalClaim for L2ProviderWord {
    fn local_claim(&self, stamp: &L2RegistrationStamp) -> Option<(L2CandidateClaim, u16)> {
        if self.text.len() > L2_TEXT_BYTES
            || self.pinyin.len() > L2_TEXT_SCALARS * (SYLLABLE_BYTES + 1)
            || self.model_confidence_bps > 10_000
            || self.evidence.as_ref().is_some_and(|e| {
                e.raw_key_digest != stamp.raw_key_digest
                    || e.normalized_key_digest != stamp.normalized_key_digest
            })
        {
            return None;
        }
        let text = cleaned(&self.text);
        let pinyin = self.pinyin.trim();
        let syllables: Vec<String> = pinyin.split(' ').map(str::to_owned).collect();
        if !syllables_valid(&syllables) {
            return None;
        }
        let mut candidate = L2CandidateClaim {
            text,
            typed_syllables: syllables.clone(), // Phase 2: Exact mode, typed = normalized
            normalized_syllables: syllables,
            continuation_syllables: Vec::new(),
            key_span: stamp.remaining_key_span,
            proof_digest: [1; 32],
            proof_kind: ProofKind::Exact,
            source: CandidateSource::L2Candidate,
        };
        candidate.proof_digest = candidate.digest_for(stamp);
        candidate.validate().ok()?;
        Some((candidate, self.model_confidence_bps))
    }
}
impl AssociationAnchor {
    /// Binding/equality fingerprint only; a host cannot mint acceptance authority.
    pub fn binding_digest(&self) -> Digest {
        let mut bytes = b"lingxi:association:v1".to_vec();
        bytes.extend_from_slice(&self.composition_revision.to_le_bytes());
        bytes.extend_from_slice(&self.remaining_key_digest);
        bytes.extend_from_slice(&self.context_revision.to_le_bytes());
        bytes.extend_from_slice(&self.context_digest);
        format::ai_contract::digest(&bytes)
    }
}
/// Stable bounded context binding. Numeric revision alone cannot detect a
/// changed snapshot. Absence is a domain-separated empty-context digest.
pub fn context_digest(context: Option<&ContextRecord>) -> Result<Digest, TrackBCError> {
    let mut bytes = b"lingxi:l2-context:v1\0".to_vec();
    if let Some(context) = context {
        context.validate()?;
        bytes.push(1);
        for segment in &context.segments {
            bytes.extend_from_slice(&segment.segment_id.to_le_bytes());
            bytes.extend_from_slice(&(segment.text.len() as u64).to_le_bytes());
            bytes.extend_from_slice(segment.text.as_bytes());
        }
    } else {
        bytes.push(0);
    }
    Ok(digest(&bytes))
}
fn validate_context(
    mode: AssociationMode,
    context: Option<&ContextRecord>,
) -> Result<(), TrackBCError> {
    match (mode, context) {
        // Enabled: 必须有 context，并且至少一个 segment 非空
        (AssociationMode::Enabled, Some(c))
            if c.segments.iter().any(|s| !s.text.trim().is_empty()) =>
        {
            c.validate()
        }
        // DisabledWithoutContext: 允许 context 存在（用于提升 exact/correction），也允许不存在
        (AssociationMode::DisabledWithoutContext, Some(c)) => c.validate(),
        (AssociationMode::DisabledWithoutContext, None) => Ok(()),
        // 其他情况（Enabled 但 context 为空或全空白）视为错误
        _ => Err(TrackBCError::Field),
    }
}
fn cleaned(text: &str) -> String {
    text.trim()
        .chars()
        .filter(|c| !matches!(c, '\n' | '\r'))
        .collect()
}
fn syllables_valid(syllables: &[String]) -> bool {
    !syllables.is_empty()
        && syllables.len() <= L2_TEXT_SCALARS
        && syllables.iter().all(|s| canonical_syllable(s))
}
