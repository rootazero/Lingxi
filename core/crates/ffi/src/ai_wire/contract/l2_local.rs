//! Local-only projections. Decoding never manufactures a ValidatedL2Candidate.
use super::l2::{mode, write_mode};
use super::*;
use ai::l2_contract::*;
use format::ai_contract::{
    AssociationIdentity, CandidateSource, CommitSource, L2CandidateClaim, ProofKind,
    ValidatedL2Candidate,
};
use format::constants::*;

fn stamp(r: &mut Reader<'_>) -> Result<L2RequestStamp, WireError> {
    let value = L2RequestStamp {
        schema_version: schema(r)?,
        request_id: r.u64()?,
        session_id: r.u64()?,
        activation_id: r.u64()?,
        generation: r.u64()?,
        config_revision: r.u64()?,
        privacy_revision: r.u64()?,
        composition_revision: r.u64()?,
        raw_key_digest: digest(r)?,
        normalized_key_digest: digest(r)?,
        remaining_key_span: span(r)?,
        selected_prefix_digest: digest(r)?,
        l1_revision: r.u64()?,
        l1_candidate_digest: digest(r)?,
        engine_instance: r.u64()?,
        dictionary_epoch: r.u64()?,
        scheme: r.string(16)?,
        association_mode: mode(r)?,
        context_revision: r.u64()?,
        context_digest: digest(r)?,
    };
    value.validate()?;
    Ok(value)
}
fn write_stamp(w: &mut Writer, s: &L2RequestStamp) -> Result<(), WireError> {
    w.u32(s.schema_version)?;
    for n in [
        s.request_id,
        s.session_id,
        s.activation_id,
        s.generation,
        s.config_revision,
        s.privacy_revision,
        s.composition_revision,
    ] {
        w.u64(n)?;
    }
    w.bytes(&s.raw_key_digest)?;
    w.bytes(&s.normalized_key_digest)?;
    write_span(w, s.remaining_key_span)?;
    w.bytes(&s.selected_prefix_digest)?;
    w.u64(s.l1_revision)?;
    w.bytes(&s.l1_candidate_digest)?;
    w.u64(s.engine_instance)?;
    w.u64(s.dictionary_epoch)?;
    w.string(&s.scheme)?;
    write_mode(w, s.association_mode)?;
    w.u64(s.context_revision)?;
    w.bytes(&s.context_digest)
}
fn claim(r: &mut Reader<'_>) -> Result<L2CandidateClaim, WireError> {
    let c = L2CandidateClaim {
        text: r.string(SENTENCE_TEXT_BYTES)?,
        typed_syllables: claim_strings(r)?, // Phase 2: Read typed_syllables first
        normalized_syllables: claim_strings(r)?,
        continuation_syllables: claim_strings(r)?,
        key_span: span(r)?,
        proof_digest: digest(r)?,
        proof_kind: match r.u32()? {
            0 => ProofKind::Exact,
            1 => ProofKind::DeterministicNormalized,
            2 => ProofKind::Correction,          // Phase 2
            3 => ProofKind::BoundedContinuation, // Phase 3
            4 => ProofKind::ContextSentence,
            5 => ProofKind::ExpressionCompletion,
            _ => return Err(WireError::Tag),
        },
        source: match r.u32()? {
            2 => CandidateSource::L2Candidate,
            _ => return Err(WireError::Tag),
        },
    };
    c.validate()?;
    Ok(c)
}
fn claim_strings(r: &mut Reader<'_>) -> Result<Vec<String>, WireError> {
    let count = r.count(SENTENCE_MAX_SYLLABLES, 4)?;
    (0..count)
        .map(|_| r.string(SYLLABLE_BYTES))
        .collect()
}
fn write_claim(w: &mut Writer, c: &L2CandidateClaim) -> Result<(), WireError> {
    w.string(&c.text)?;
    write_strings(w, &c.typed_syllables)?; // Phase 2: Write typed_syllables first
    write_strings(w, &c.normalized_syllables)?;
    write_strings(w, &c.continuation_syllables)?;
    write_span(w, c.key_span)?;
    w.bytes(&c.proof_digest)?;
    w.u32(match c.proof_kind {
        ProofKind::Exact => 0,
        ProofKind::DeterministicNormalized => 1,
        ProofKind::Correction => 2,          // Phase 2
        ProofKind::BoundedContinuation => 3, // Phase 3
        ProofKind::ContextSentence => 4,
        ProofKind::ExpressionCompletion => 5,
    })?;
    w.u32(match c.source {
        CandidateSource::L1 => 1,
        CandidateSource::L2Candidate => 2,
    })
}
pub fn encode_l2_request_stamp(s: &L2RequestStamp) -> Result<Vec<u8>, WireError> {
    s.validate()?;
    encode(ContractTag::RequestStamp, |w| write_stamp(w, s))
}
pub fn decode_l2_request_stamp(bytes: &[u8]) -> Result<L2RequestStamp, WireError> {
    let mut r = reader(bytes, ContractTag::RequestStamp)?;
    let value = stamp(&mut r)?;
    r.finish()?;
    Ok(value)
}
pub fn encode_l2_candidate(c: &ValidatedL2Candidate) -> Result<Vec<u8>, WireError> {
    c.validate()?;
    encode(ContractTag::CandidateClaim, |w| write_claim(w, c))
}
/// An untrusted host claim, NOT a Provider response or a registration input.
pub fn decode_l2_candidate(bytes: &[u8]) -> Result<L2CandidateClaim, WireError> {
    let mut r = reader(bytes, ContractTag::CandidateClaim)?;
    let value = claim(&mut r)?;
    r.finish()?;
    Ok(value)
}
/// Local transport projection, intentionally NOT accepted by publish_l2 or Engine.
/// A round-trip is not authority: `validate_locally` must re-prove current readings.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2HostEnvelope {
    pub request: L2RequestStamp,
    pub candidates: Vec<L2CandidateClaim>,
    pub associations: Vec<ValidatedAssociation>,
}
impl L2HostEnvelope {
    fn validate_shape(&self) -> Result<(), WireError> {
        self.request.validate()?;
        if self.candidates.len() > L2_MAX_CANDIDATES
            || self.associations.len() > ASSOCIATION_MAX_ITEMS
        {
            return Err(WireError::Capacity);
        }
        let s = self.request.registration_stamp();
        for (index, c) in self.candidates.iter().enumerate() {
            c.validate()?;
            if c.key_span != s.remaining_key_span
                || c.proof_digest != c.digest_for(&s)
                || self.candidates[..index]
                    .iter()
                    .any(|old| old.text == c.text)
            {
                return Err(ContractError::Proof.into());
            }
        }
        for (index, a) in self.associations.iter().enumerate() {
            a.identity.validate()?;
            let t = &a.accept_token;
            if self.request.association_mode != AssociationMode::Enabled
                || a.anchor.composition_revision != s.composition_revision
                || a.anchor.remaining_key_digest != s.normalized_key_digest
                || a.anchor.context_revision != s.context_revision
                || a.anchor.context_digest != self.request.context_digest
                || a.identity.anchor_digest != a.anchor.binding_digest()
                || a.identity.frame_id != self.request.request_id
                || a.identity.id != index as u64 + 1
                || t.request_id != self.request.request_id
                || t.frame_id != a.identity.frame_id
                || t.association_id != a.identity.id
                || self.associations[..index]
                    .iter()
                    .any(|old| old.identity.text == a.identity.text)
            {
                return Err(ContractError::Binding.into());
            }
        }
        Ok(())
    }
    pub fn validate_locally(
        &self,
        current: &L2RequestStamp,
        context: Option<&ai::ContextRecord>,
        current_page: &[String],
        prove_reading: impl FnMut(
            &L2CandidateClaim,
            &format::ai_contract::L2RegistrationStamp,
        ) -> Option<format::parse_proof::ParseProof>,
    ) -> Result<LocallyValidatedL2Result, WireError> {
        self.validate_shape()?;
        let raw = L2ProviderResponse {
            words: self
                .candidates
                .iter()
                .map(|c| L2ProviderWord {
                    text: c.text.clone(),
                    pinyin: c.normalized_syllables.join(" "),
                    model_confidence_bps: 0,
                    evidence: Some(ProviderL2Evidence {
                        raw_key_digest: self.request.raw_key_digest,
                        normalized_key_digest: self.request.normalized_key_digest,
                    }),
                })
                .collect(),
            associations: self
                .associations
                .iter()
                .map(|a| L2ProviderAssociation {
                    text: a.identity.text.clone(),
                    kind: a.kind,
                })
                .collect(),
            // Re-proved through the local validator; decision stays on the result wire.
            sentence_candidate: None,
            decision: None,
        };
        let result =
            raw.validate_locally(&self.request, current, context, current_page, prove_reading)?;
        if result
            .as_result()
            .replacement_candidates
            .iter()
            .map(|c| &**c)
            .ne(self.candidates.iter())
            || result.associations() != self.associations
        {
            return Err(ContractError::Proof.into());
        }
        Ok(result)
    }
}
pub fn encode_l2_result(result: &LocallyValidatedL2Result) -> Result<Vec<u8>, WireError> {
    let r = result.as_result();
    r.validate_against(&r.request)?;
    encode(ContractTag::LocalL2Result, |w| {
        w.u32(r.schema_version)?;
        write_stamp(w, &r.request)?;
        w.count(r.replacement_candidates.len())?;
        for c in &r.replacement_candidates {
            write_claim(w, c)?;
        }
        w.count(result.associations().len())?;
        for a in result.associations() {
            write_association(w, a)?;
        }
        Ok(())
    })
}
pub fn decode_l2_result(bytes: &[u8]) -> Result<L2HostEnvelope, WireError> {
    let mut r = reader(bytes, ContractTag::LocalL2Result)?;
    schema(&mut r)?;
    let request = stamp(&mut r)?;
    let count = r.count(L2_MAX_CANDIDATES, 4)?;
    let candidates = (0..count)
        .map(|_| claim(&mut r))
        .collect::<Result<_, _>>()?;
    let count = r.count(ASSOCIATION_MAX_ITEMS, 4)?;
    let associations = (0..count)
        .map(|_| association(&mut r))
        .collect::<Result<_, _>>()?;
    r.finish()?;
    let value = L2HostEnvelope {
        request,
        candidates,
        associations,
    };
    value.validate_shape()?;
    Ok(value)
}
fn write_association(w: &mut Writer, a: &ValidatedAssociation) -> Result<(), WireError> {
    w.string(a.kind.wire_value())?;
    w.u32(3)?; // Association source, never an ordinary candidate.
    w.u64(a.identity.frame_id)?;
    w.u64(a.identity.id)?;
    w.string(&a.identity.text)?;
    w.bytes(&a.identity.anchor_digest)?;
    w.u64(a.anchor.composition_revision)?;
    w.bytes(&a.anchor.remaining_key_digest)?;
    w.u64(a.anchor.context_revision)?;
    w.bytes(&a.anchor.context_digest)?;
    w.u64(a.accept_token.request_id)?;
    w.u64(a.accept_token.frame_id)?;
    w.u64(a.accept_token.association_id)
}
fn association(r: &mut Reader<'_>) -> Result<ValidatedAssociation, WireError> {
    let kind = AssociationKind::from_wire(&r.string(16)?).map_err(|_| WireError::Tag)?;
    if r.u32()? != 3 {
        return Err(WireError::Tag);
    }
    Ok(ValidatedAssociation {
        kind,
        identity: AssociationIdentity {
            frame_id: r.u64()?,
            id: r.u64()?,
            source: CommitSource::Association,
            text: r.string(ASSOCIATION_TEXT_BYTES)?,
            anchor_digest: digest(r)?,
        },
        anchor: AssociationAnchor {
            composition_revision: r.u64()?,
            remaining_key_digest: digest(r)?,
            context_revision: r.u64()?,
            context_digest: digest(r)?,
        },
        accept_token: AssociationAcceptToken {
            request_id: r.u64()?,
            frame_id: r.u64()?,
            association_id: r.u64()?,
        },
    })
}
