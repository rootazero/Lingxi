use super::*;
use ai::l2_contract::*;
use format::ai_contract::{CandidateSource, ProofKind, ValidatedL2Candidate};
use format::constants::*;

fn mode(r: &mut Reader<'_>) -> Result<AssociationMode, WireError> {
    match r.u32()? {
        0 => Ok(AssociationMode::DisabledWithoutContext),
        1 => Ok(AssociationMode::Enabled),
        _ => Err(WireError::Tag),
    }
}
fn write_mode(w: &mut Writer, m: AssociationMode) -> Result<(), WireError> {
    w.u32(match m {
        AssociationMode::DisabledWithoutContext => 0,
        AssociationMode::Enabled => 1,
    })
}
fn stamp(r: &mut Reader<'_>) -> Result<L2RequestStamp, WireError> {
    let value = L2RequestStamp {
        schema_version: r.u32()?,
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
    w.u64(s.context_revision)
}
fn candidate(r: &mut Reader<'_>) -> Result<ValidatedL2Candidate, WireError> {
    let c = ValidatedL2Candidate {
        text: r.string(L2_TEXT_BYTES)?,
        normalized_syllables: strings(r)?,
        key_span: span(r)?,
        proof_digest: digest(r)?,
        proof_kind: match r.u32()? {
            0 => ProofKind::Exact,
            1 => ProofKind::DeterministicNormalized,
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
fn write_candidate(w: &mut Writer, c: &ValidatedL2Candidate) -> Result<(), WireError> {
    w.string(&c.text)?;
    write_strings(w, &c.normalized_syllables)?;
    write_span(w, c.key_span)?;
    w.bytes(&c.proof_digest)?;
    w.u32(match c.proof_kind {
        ProofKind::Exact => 0,
        ProofKind::DeterministicNormalized => 1,
    })?;
    w.u32(2)
}
pub fn encode_l2_request_stamp(s: &L2RequestStamp) -> Result<Vec<u8>, WireError> {
    s.validate()?;
    encode(STAMP, |w| write_stamp(w, s))
}
pub fn decode_l2_request_stamp(bytes: &[u8]) -> Result<L2RequestStamp, WireError> {
    let mut r = reader(bytes, STAMP)?;
    let s = stamp(&mut r)?;
    r.finish()?;
    Ok(s)
}
pub fn encode_l2_candidate(c: &ValidatedL2Candidate) -> Result<Vec<u8>, WireError> {
    c.validate()?;
    encode(CANDIDATE, |w| write_candidate(w, c))
}
pub fn decode_l2_candidate(bytes: &[u8]) -> Result<ValidatedL2Candidate, WireError> {
    let mut r = reader(bytes, CANDIDATE)?;
    let c = candidate(&mut r)?;
    r.finish()?;
    Ok(c)
}
pub fn encode_l2_result(result: &L2Result) -> Result<Vec<u8>, WireError> {
    result.validate_against(&result.request)?;
    encode(L2_RESULT, |w| {
        w.u32(result.schema_version)?;
        write_stamp(w, &result.request)?;
        w.count(result.replacement_candidates.len())?;
        for c in &result.replacement_candidates {
            write_candidate(w, c)?;
        }
        w.count(result.associations.len())?;
        for a in &result.associations {
            w.string(&a.text)?;
            w.u64(a.anchor.composition_revision)?;
            w.bytes(&a.anchor.remaining_key_digest)?;
            w.u64(a.anchor.context_revision)?;
        }
        Ok(())
    })
}
pub fn decode_l2_result(bytes: &[u8]) -> Result<L2Result, WireError> {
    let mut r = reader(bytes, L2_RESULT)?;
    let schema_version = r.u32()?;
    let request = stamp(&mut r)?;
    let count = r.count(L2_MAX_CANDIDATES, 4)?;
    let replacement_candidates = (0..count)
        .map(|_| candidate(&mut r))
        .collect::<Result<_, _>>()?;
    let count = r.count(ASSOCIATION_MAX_ITEMS, 4)?;
    let mut associations = Vec::with_capacity(count);
    for _ in 0..count {
        associations.push(Association {
            text: r.string(ASSOCIATION_TEXT_BYTES)?,
            anchor: AssociationAnchor {
                composition_revision: r.u64()?,
                remaining_key_digest: digest(&mut r)?,
                context_revision: r.u64()?,
            },
        });
    }
    r.finish()?;
    let value = L2Result {
        schema_version,
        request,
        replacement_candidates,
        associations,
    };
    value.validate_against(&value.request)?;
    Ok(value)
}
pub fn encode_l2_provider_request(request: &L2ProviderRequest) -> Result<Vec<u8>, WireError> {
    request.validate()?;
    encode(L2_REQUEST, |w| {
        w.u32(request.schema_version)?;
        w.string(&request.scheme)?;
        w.string(&request.normalized_pinyin)?;
        w.string(&request.selected_prefix)?;
        w.bytes(&request.remaining_key_digest)?;
        write_mode(w, request.association_mode)?;
        w.optional_v2(&request.context, Writer::context)?;
        w.count(request.l1_preview.len())?;
        for c in &request.l1_preview {
            w.string(&c.text)?;
            write_strings(w, &c.normalized_syllables)?;
            write_span(w, c.key_span)?;
            w.bytes(&c.source_digest)?;
        }
        Ok(())
    })
}
pub fn decode_l2_provider_request(bytes: &[u8]) -> Result<L2ProviderRequest, WireError> {
    let mut r = reader(bytes, L2_REQUEST)?;
    let schema_version = r.u32()?;
    let scheme = r.string(16)?;
    let normalized_pinyin = r.string(L2_TEXT_SCALARS * (SYLLABLE_BYTES + 1))?;
    let selected_prefix = r.string(ai::MAX_CONTEXT_BYTES)?;
    let remaining_key_digest = digest(&mut r)?;
    let association_mode = mode(&mut r)?;
    let context = r.optional_v2(Reader::context)?;
    let count = r.count(L1_PREVIEW_MAX_ITEMS, 4)?;
    let mut l1_preview = Vec::with_capacity(count);
    for _ in 0..count {
        l1_preview.push(BoundedLocalCandidate {
            text: r.string(L2_TEXT_BYTES)?,
            normalized_syllables: strings(&mut r)?,
            key_span: span(&mut r)?,
            source_digest: digest(&mut r)?,
        });
    }
    r.finish()?;
    let request = L2ProviderRequest {
        schema_version,
        scheme,
        normalized_pinyin,
        selected_prefix,
        remaining_key_digest,
        association_mode,
        context,
        l1_preview,
    };
    request.validate()?;
    Ok(request)
}
