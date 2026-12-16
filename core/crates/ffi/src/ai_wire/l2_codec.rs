//! L2 provider wire codec (Task 5 bridge).
//!
//! Three envelopes are encoded here, each prefixed with `[u32(L2_SCHEMA=4), u32(KIND)]`:
//! - `L2_REQUEST_KIND = 27` (LxAiEffect.kind, L2Request runtime → host):
//!   `request_id:u64, generation:u64, deadline_ms:u64, privacy:u32, L2RequestStamp, L2ProviderRequest`.
//! - `L2_DISPATCH_KIND = 27` (LxAiEvent.kind, L2Dispatch host → runtime):
//!   `privacy:u32, L2RequestStamp, L2ProviderRequest`. `generation`/`now_ms` come from
//!   `LxAiEvent.identity` / `LxAiEvent.now_ms`.
//! - `L2_RESULT_KIND = 5` (LxAiResult.kind, L2Result host → runtime):
//!   `L2RequestStamp, replacement_candidates:Vec<ValidatedL2Candidate>, associations:Vec<Association>`.
//!
//! All multi-byte integers are LE; strings are `u32(len) + utf8 + 0-pad to 4`; arrays are
//! `u32(len) + items + 0-pad to 4`; optionals are `u8(0|1)`; digests are 32 fixed bytes.
//!
//! Wire byte budget for each envelope is `L2_OWNED_WIRE_BYTES = 16384` — strictly above the
//! in-memory `L2_OWNED_BYTES = 8192` cap to leave headroom for length prefixes + padding, while
//! still rejecting oversized buffers. Decoders fail closed (`WireError::Capacity`) when the
//! payload length, nested count, or accumulated bytes exceed the cap.

use ai::l2_contract::{
    Association, AssociationAnchor, AssociationMode, BoundedLocalCandidate, L2ProviderRequest,
    L2RequestStamp, L2Result,
};
use ai::{
    ContextRecord, DECISION_CLAIM_TEXT_BYTES, DecisionClaim,
    TrackBCContextSegment as ContextSegment,
};
use format::ai_contract::{
    ByteSpan, L2CandidateClaim, L2SentenceCandidateClaim, ProofKind, SentenceContextAnchor,
    ValidatedL2Candidate,
};

use super::WireError;
use super::reader::Reader;
use super::writer::Writer;

/// FFI L2 wire schema. Distinct from TrackBC (`SCHEMA=1`) and V2 (`V2_SCHEMA=2`).
pub const L2_SCHEMA: u32 = 4;

/// L2 effect kind — emitted by `SchedulerEffect::L2Request`.
pub const L2_REQUEST_KIND: u32 = 27;
/// L2 dispatch event kind — accepted by `process_impl` to drive `AiRuntime::dispatch_l2`.
pub const L2_DISPATCH_KIND: u32 = 27;
/// L2 result kind — accepted by `deliver_impl` to drive `AiRuntime::deliver_l2`.
pub const L2_RESULT_KIND: u32 = 5;

/// Privacy discriminator. Matches `ai::L2Privacy` (Local=0, Cloud=1).
pub const PRIVACY_LOCAL: u32 = 0;
pub const PRIVACY_CLOUD: u32 = 1;

/// Hard cap on L2 wire bytes. Doubles the in-memory 8 KiB budget to absorb length prefixes.
pub const L2_OWNED_WIRE_BYTES: usize = 16 * 1024;
/// Hard cap on `u32(len)` field for any single string/array inside the L2 envelope.
pub const L2_LEN_FIELD_CAP: usize = L2_OWNED_WIRE_BYTES;

// MARK: - Constants mirrored from `format::constants`

const AI_CONTRACT_SCHEMA: u32 = 1;
const L2_MAX_CANDIDATES: usize = format::constants::L2_MAX_CANDIDATES;
const L2_TEXT_SCALARS: usize = 16;
const L2_TEXT_BYTES: usize = 64;
const L1_PREVIEW_MAX_ITEMS: usize = format::constants::L1_PREVIEW_MAX_ITEMS;
const ASSOCIATION_MAX_ITEMS: usize = 3;
const ASSOCIATION_TEXT_BYTES: usize = 128;
const SYLLABLE_BYTES: usize = 16;
const MAX_SCHEME_BYTES: usize = 16;
const MAX_CONTEXT_SEGMENTS: usize = 64;
const MAX_CONTEXT_SEGMENT_BYTES: usize = 4096;
const MAX_CONTEXT_BYTES: usize = 4096;
const SENTENCE_TEXT_BYTES: usize = 256;
const SENTENCE_MAX_SYLLABLES: usize = 64;
const SENTENCE_SYLLABLE_BYTES: usize = 6;

// MARK: - L2 envelope types (FFI carrier; no Engine selection authority)

/// Full L2 wire request envelope — emitted by runtime, consumed by host.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2RequestEnvelope {
    pub request_id: u64,
    pub generation: u64,
    pub deadline_ms: u64,
    pub privacy: u32,
    pub stamp: L2RequestStamp,
    pub payload: L2ProviderRequest,
}

/// Full L2 wire dispatch envelope — sent by host, consumed by runtime.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2DispatchEnvelope {
    pub privacy: u32,
    pub stamp: L2RequestStamp,
    pub payload: L2ProviderRequest,
}

// MARK: - Encode

pub fn encode_l2_request(envelope: &L2RequestEnvelope) -> Result<Vec<u8>, WireError> {
    envelope.privacy_check()?;
    envelope.stamp.validate().map_err(domain)?;
    envelope.payload.validate().map_err(domain)?;
    encode_v2_l2(L2_REQUEST_KIND, L2_OWNED_WIRE_BYTES, |w| {
        w.u64(envelope.request_id)?;
        w.u64(envelope.generation)?;
        w.u64(envelope.deadline_ms)?;
        w.u32(envelope.privacy)?;
        write_stamp(w, &envelope.stamp)?;
        write_provider_request(w, &envelope.payload)?;
        Ok(())
    })
}

pub fn encode_l2_dispatch(envelope: &L2DispatchEnvelope) -> Result<Vec<u8>, WireError> {
    envelope.privacy_check()?;
    envelope.stamp.validate().map_err(domain)?;
    envelope.payload.validate().map_err(domain)?;
    encode_v2_l2(L2_DISPATCH_KIND, L2_OWNED_WIRE_BYTES, |w| {
        w.u32(envelope.privacy)?;
        write_stamp(w, &envelope.stamp)?;
        write_provider_request(w, &envelope.payload)?;
        Ok(())
    })
}

pub fn encode_l2_result(result: &L2Result) -> Result<Vec<u8>, WireError> {
    result.request.validate().map_err(domain)?;
    if result.replacement_candidates.len() > L2_MAX_CANDIDATES
        || result.associations.len() > ASSOCIATION_MAX_ITEMS
    {
        return Err(WireError::Capacity);
    }
    encode_v2_l2(L2_RESULT_KIND, L2_OWNED_WIRE_BYTES, |w| {
        write_stamp(w, &result.request)?;
        write_candidate_list(w, &result.replacement_candidates)?;
        write_association_list(w, &result.associations)?;
        // Appended optional section: V1 producers write nothing here at all, so
        // their bytes stay byte-identical and still decode (`decision == None`).
        if let Some(claim) = &result.sentence_candidate {
            write_sentence_candidate(w, claim)?;
        }
        if let Some(claim) = &result.decision {
            write_decision(w, claim)?;
        }
        Ok(())
    })
}

// MARK: - Decode

pub fn decode_l2_request(bytes: &[u8]) -> Result<L2RequestEnvelope, WireError> {
    let mut reader = Reader::l2(bytes, L2_REQUEST_KIND, L2_OWNED_WIRE_BYTES)?;
    let request_id = reader.u64()?;
    let generation = reader.u64()?;
    let deadline_ms = reader.u64()?;
    let privacy = reader.u32()?;
    let stamp = read_stamp(&mut reader)?;
    let payload = read_provider_request(&mut reader)?;
    reader.finish()?;
    let envelope = L2RequestEnvelope {
        request_id,
        generation,
        deadline_ms,
        privacy,
        stamp,
        payload,
    };
    envelope.privacy_check()?;
    envelope.stamp.validate().map_err(domain)?;
    envelope.payload.validate().map_err(domain)?;
    Ok(envelope)
}

pub fn decode_l2_dispatch(bytes: &[u8]) -> Result<L2DispatchEnvelope, WireError> {
    let mut reader = Reader::l2(bytes, L2_DISPATCH_KIND, L2_OWNED_WIRE_BYTES)?;
    let privacy = reader.u32()?;
    let stamp = read_stamp(&mut reader)?;
    let payload = read_provider_request(&mut reader)?;
    reader.finish()?;
    let envelope = L2DispatchEnvelope {
        privacy,
        stamp,
        payload,
    };
    envelope.privacy_check()?;
    envelope.stamp.validate().map_err(domain)?;
    envelope.payload.validate().map_err(domain)?;
    Ok(envelope)
}

pub fn decode_l2_result(bytes: &[u8]) -> Result<L2Result, WireError> {
    let mut reader = Reader::l2(bytes, L2_RESULT_KIND, L2_OWNED_WIRE_BYTES)?;
    let stamp = read_stamp(&mut reader)?;
    stamp.validate().map_err(domain)?;
    let candidates = read_candidate_list(&mut reader, &stamp)?;
    let associations = read_association_list(&mut reader, &stamp)?;
    let (sentence_candidate, decision) = read_trailing(&mut reader)?;
    reader.finish()?;
    Ok(L2Result {
        schema_version: AI_CONTRACT_SCHEMA,
        request: stamp,
        replacement_candidates: candidates,
        associations,
        sentence_candidate,
        decision,
    })
}

/// Section tag for the appended structured sentence candidate.
pub const L2_SENTENCE_SECTION: u32 = 2;

fn write_sentence_candidate(
    w: &mut Writer,
    claim: &L2SentenceCandidateClaim,
) -> Result<(), WireError> {
    claim.validate().map_err(|_| WireError::Header)?;
    w.u32(L2_SENTENCE_SECTION)?;
    w.string_bounded(&claim.text, SENTENCE_TEXT_BYTES)?;
    w.list_bounded(&claim.typed_syllables, SENTENCE_MAX_SYLLABLES, |w, s| {
        w.string_bounded(s, SENTENCE_SYLLABLE_BYTES)
    })?;
    w.list_bounded(
        &claim.normalized_syllables,
        SENTENCE_MAX_SYLLABLES,
        |w, s| w.string_bounded(s, SENTENCE_SYLLABLE_BYTES),
    )?;
    w.byte_span(&claim.source_span)?;
    w.byte_span(&claim.completion_span)?;
    w.u64(claim.context_anchor.revision)?;
    w.digest(&claim.context_anchor.digest)?;
    w.u8(u8::from(claim.terminal))?;
    Ok(())
}

fn read_trailing(
    r: &mut Reader<'_>,
) -> Result<(Option<L2SentenceCandidateClaim>, Option<DecisionClaim>), WireError> {
    if r.is_empty() {
        return Ok((None, None));
    }
    let tag = r.u32()?;
    let sentence = if tag == L2_SENTENCE_SECTION {
        Some(read_sentence_candidate_body(r)?)
    } else {
        None
    };
    let decision = if tag == L2_DECISION_SECTION {
        Some(read_decision_body(r)?)
    } else if sentence.is_some() && !r.is_empty() {
        if r.u32()? != L2_DECISION_SECTION {
            return Err(WireError::Tag);
        }
        Some(read_decision_body(r)?)
    } else {
        None
    };
    if tag != L2_SENTENCE_SECTION && tag != L2_DECISION_SECTION {
        return Err(WireError::Tag);
    }
    Ok((sentence, decision))
}

fn read_sentence_candidate_body(r: &mut Reader<'_>) -> Result<L2SentenceCandidateClaim, WireError> {
    let claim = L2SentenceCandidateClaim {
        text: r.string_bounded(SENTENCE_TEXT_BYTES)?,
        typed_syllables: r.list_bounded(SENTENCE_MAX_SYLLABLES, |r| {
            r.string_bounded(SENTENCE_SYLLABLE_BYTES)
        })?,
        normalized_syllables: r.list_bounded(SENTENCE_MAX_SYLLABLES, |r| {
            r.string_bounded(SENTENCE_SYLLABLE_BYTES)
        })?,
        source_span: r.byte_span()?,
        completion_span: r.byte_span()?,
        context_anchor: SentenceContextAnchor {
            revision: r.u64()?,
            digest: r.digest()?,
        },
        terminal: r.boolean()?,
    };
    claim.validate().map_err(|_| WireError::Header)?;
    Ok(claim)
}

/// Section tag for the appended structured decision. Frozen: it is the only
/// section the reader accepts in the trailing position today; a different value
/// is a wire error (never silently ignored).
pub const L2_DECISION_SECTION: u32 = 1;

/// Frozen trailing layout, little-endian, written **only** when a decision exists:
///
/// ```text
/// u32 section_tag          == L2_DECISION_SECTION (1)
/// u32 action               1 = supplement, 2 = promote (0 = none is meaningless here)
/// u32 has_span             0 | 1
/// u64 span_start           present only when has_span == 1
/// u64 span_end             present only when has_span == 1
/// string target            u32 len + bytes + zero pad to 4
/// string pinyin            idem
/// string quote             idem (byte-verbatim local source excerpt)
/// u32 model_confidence     f32::to_bits, observability only
/// ```
pub(super) fn write_decision(w: &mut Writer, claim: &DecisionClaim) -> Result<(), WireError> {
    w.u32(L2_DECISION_SECTION)?;
    w.u32(claim.action)?;
    w.u32(u32::from(claim.span.is_some()))?;
    if let Some(span) = claim.span {
        w.u64(span.start)?;
        w.u64(span.end)?;
    }
    w.string(&claim.target)?;
    w.string(&claim.pinyin)?;
    w.string(&claim.quote)?;
    w.u32(claim.model_confidence_bits)?;
    Ok(())
}

pub(super) fn read_decision_body(r: &mut Reader<'_>) -> Result<DecisionClaim, WireError> {
    let action = r.u32()?;
    let span = match r.u32()? {
        0 => None,
        1 => Some(ByteSpan {
            start: r.u64()?,
            end: r.u64()?,
        }),
        _ => return Err(WireError::Tag),
    };
    Ok(DecisionClaim {
        action,
        target: r.string(DECISION_CLAIM_TEXT_BYTES)?,
        pinyin: r.string(DECISION_CLAIM_TEXT_BYTES)?,
        quote: r.string(DECISION_CLAIM_TEXT_BYTES)?,
        span,
        model_confidence_bits: r.u32()?,
    })
}

// MARK: - Shared write helpers

pub(super) fn encode_v2_l2(
    kind: u32,
    cap: usize,
    record: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    // Local two-pass encode to keep Reader/Writer::v2 readers used for V2 unchanged.
    let mut measure = Writer::new_measure(cap);
    measure.u32(L2_SCHEMA)?;
    measure.u32(kind)?;
    record(&mut measure)?;
    let measured = measure.length();
    let mut writer = Writer::new_alloc(cap, measured);
    writer.u32(L2_SCHEMA)?;
    writer.u32(kind)?;
    record(&mut writer)?;
    writer.into_bytes()
}

pub(super) fn write_stamp(w: &mut Writer, s: &L2RequestStamp) -> Result<(), WireError> {
    w.u32(s.schema_version)?;
    w.u64(s.request_id)?;
    w.u64(s.session_id)?;
    w.u64(s.activation_id)?;
    w.u64(s.generation)?;
    w.u64(s.config_revision)?;
    w.u64(s.privacy_revision)?;
    w.u64(s.composition_revision)?;
    w.digest(&s.raw_key_digest)?;
    w.digest(&s.normalized_key_digest)?;
    w.byte_span(&s.remaining_key_span)?;
    w.digest(&s.selected_prefix_digest)?;
    w.u64(s.l1_revision)?;
    w.digest(&s.l1_candidate_digest)?;
    w.u64(s.engine_instance)?;
    w.u64(s.dictionary_epoch)?;
    w.string_bounded(&s.scheme, MAX_SCHEME_BYTES)?;
    w.u32(association_mode_wire(s.association_mode))?;
    w.u64(s.context_revision)?;
    w.digest(&s.context_digest)?;
    Ok(())
}

fn write_provider_request(w: &mut Writer, r: &L2ProviderRequest) -> Result<(), WireError> {
    w.u32(r.schema_version)?;
    w.string_bounded(&r.scheme, MAX_SCHEME_BYTES)?;
    w.string_bounded(&r.normalized_pinyin, L2_TEXT_BYTES)?;
    w.string_bounded(&r.selected_prefix, MAX_CONTEXT_BYTES)?;
    w.digest(&r.remaining_key_digest)?;
    w.u32(association_mode_wire(r.association_mode))?;
    w.optional(&r.context, write_context)?;
    w.list_bounded(&r.l1_preview, L1_PREVIEW_MAX_ITEMS, |w, c| {
        write_bounded_candidate(w, c)
    })?;
    w.u8(u8::from(r.timing_eligible))?;
    Ok(())
}

fn write_context(w: &mut Writer, c: &ContextRecord) -> Result<(), WireError> {
    w.list_bounded(&c.segments, MAX_CONTEXT_SEGMENTS, |w, s| {
        w.u64(s.segment_id)?;
        w.string_bounded(&s.text, MAX_CONTEXT_SEGMENT_BYTES)
    })?;
    Ok(())
}

fn write_bounded_candidate(w: &mut Writer, c: &BoundedLocalCandidate) -> Result<(), WireError> {
    w.string_bounded(&c.text, L2_TEXT_BYTES)?;
    w.list_bounded(&c.normalized_syllables, L2_TEXT_SCALARS, |w, s| {
        w.string_bounded(s, SYLLABLE_BYTES)
    })?;
    w.byte_span(&c.key_span)?;
    w.digest(&c.source_digest)?;
    Ok(())
}

fn write_candidate_list(w: &mut Writer, list: &[ValidatedL2Candidate]) -> Result<(), WireError> {
    w.list_bounded(list, L2_MAX_CANDIDATES, |w, c| {
        w.string_bounded(&c.text, SENTENCE_TEXT_BYTES)?;
        w.list_bounded(&c.typed_syllables, SENTENCE_MAX_SYLLABLES, |w, s| {
            w.string_bounded(s, SYLLABLE_BYTES)
        })?;
        w.list_bounded(&c.normalized_syllables, SENTENCE_MAX_SYLLABLES, |w, s| {
            w.string_bounded(s, SYLLABLE_BYTES)
        })?;
        w.list_bounded(&c.continuation_syllables, SENTENCE_MAX_SYLLABLES, |w, s| {
            w.string_bounded(s, SYLLABLE_BYTES)
        })?;
        // Compatibility slots carry no provider authority. The host rebuilds
        // key span, proof and source from the current Engine state.
        w.byte_span(&format::ai_contract::ByteSpan { start: 0, end: 0 })?;
        w.digest(&[0; 32])?;
        w.u32(match c.proof_kind {
            ProofKind::Exact => 0,
            ProofKind::DeterministicNormalized => 1,
            ProofKind::Correction => 2,
            ProofKind::BoundedContinuation => 3,
            ProofKind::ContextSentence => 4,
            ProofKind::ExpressionCompletion => 5,
        })?;
        w.u32(0)?;
        w.u32(c.model_confidence_bps() as u32)?;
        Ok(())
    })?;
    Ok(())
}

fn write_association_list(w: &mut Writer, list: &[Association]) -> Result<(), WireError> {
    w.list_bounded(list, ASSOCIATION_MAX_ITEMS, |w, a| {
        w.string_bounded(&a.text, ASSOCIATION_TEXT_BYTES)?;
        // Association anchors are rebuilt by the Rust local validator too.
        w.u64(0)?;
        w.digest(&[0; 32])?;
        w.u64(0)?;
        w.digest(&[0; 32])?;
        Ok(())
    })?;
    Ok(())
}

// MARK: - Shared read helpers

pub(super) fn read_stamp(r: &mut Reader<'_>) -> Result<L2RequestStamp, WireError> {
    let schema_version = r.u32()?;
    let request_id = r.u64()?;
    let session_id = r.u64()?;
    let activation_id = r.u64()?;
    let generation = r.u64()?;
    let config_revision = r.u64()?;
    let privacy_revision = r.u64()?;
    let composition_revision = r.u64()?;
    let raw_key_digest = r.digest()?;
    let normalized_key_digest = r.digest()?;
    let remaining_key_span = r.byte_span()?;
    let selected_prefix_digest = r.digest()?;
    let l1_revision = r.u64()?;
    let l1_candidate_digest = r.digest()?;
    let engine_instance = r.u64()?;
    let dictionary_epoch = r.u64()?;
    let scheme = r.string_bounded(MAX_SCHEME_BYTES)?;
    let association_mode = association_mode_wire_to(r.u32()?)?;
    let context_revision = r.u64()?;
    let context_digest = r.digest()?;
    Ok(L2RequestStamp {
        schema_version,
        request_id,
        session_id,
        activation_id,
        generation,
        config_revision,
        privacy_revision,
        composition_revision,
        raw_key_digest,
        normalized_key_digest,
        remaining_key_span,
        selected_prefix_digest,
        l1_revision,
        l1_candidate_digest,
        engine_instance,
        dictionary_epoch,
        scheme,
        association_mode,
        context_revision,
        context_digest,
    })
}

fn read_provider_request(r: &mut Reader<'_>) -> Result<L2ProviderRequest, WireError> {
    let schema_version = r.u32()?;
    let scheme = r.string_bounded(MAX_SCHEME_BYTES)?;
    let normalized_pinyin = r.string_bounded(L2_TEXT_BYTES)?;
    let selected_prefix = r.string_bounded(MAX_CONTEXT_BYTES)?;
    let remaining_key_digest = r.digest()?;
    let association_mode = association_mode_wire_to(r.u32()?)?;
    let context = r.optional(|r| read_context(r))?;
    let l1_preview = r.list_bounded(L1_PREVIEW_MAX_ITEMS, |r| read_bounded_candidate(r))?;
    let timing_eligible = if r.is_empty() { false } else { r.boolean()? };
    Ok(L2ProviderRequest {
        schema_version,
        scheme,
        normalized_pinyin,
        selected_prefix,
        remaining_key_digest,
        association_mode,
        context,
        l1_preview,
        timing_eligible,
    })
}

fn read_context(r: &mut Reader<'_>) -> Result<ContextRecord, WireError> {
    let segments = r.list_bounded(MAX_CONTEXT_SEGMENTS, |r| read_context_segment(r))?;
    Ok(ContextRecord { segments })
}

fn read_context_segment(r: &mut Reader<'_>) -> Result<ContextSegment, WireError> {
    let segment_id = r.u64()?;
    let text = r.string_bounded(MAX_CONTEXT_SEGMENT_BYTES)?;
    Ok(ContextSegment { segment_id, text })
}

fn read_bounded_candidate(r: &mut Reader<'_>) -> Result<BoundedLocalCandidate, WireError> {
    let text = r.string_bounded(L2_TEXT_BYTES)?;
    let normalized_syllables =
        r.list_bounded(L2_TEXT_SCALARS, |r| r.string_bounded(SYLLABLE_BYTES))?;
    let key_span = r.byte_span()?;
    let source_digest = r.digest()?;
    Ok(BoundedLocalCandidate {
        text,
        normalized_syllables,
        key_span,
        source_digest,
    })
}

fn read_candidate_list(
    r: &mut Reader<'_>,
    stamp: &L2RequestStamp,
) -> Result<Vec<ValidatedL2Candidate>, WireError> {
    r.list_bounded(L2_MAX_CANDIDATES, |r| {
        let text = r.string_bounded(SENTENCE_TEXT_BYTES)?;
        let typed_syllables =
            r.list_bounded(SENTENCE_MAX_SYLLABLES, |r| r.string_bounded(SYLLABLE_BYTES))?;
        let normalized_syllables =
            r.list_bounded(SENTENCE_MAX_SYLLABLES, |r| r.string_bounded(SYLLABLE_BYTES))?;
        let continuation_syllables =
            r.list_bounded(SENTENCE_MAX_SYLLABLES, |r| r.string_bounded(SYLLABLE_BYTES))?;
        // These fields remain in the ABI for layout compatibility only. Swift
        // provider results must leave them empty/zero; accepting a provider
        // supplied proof or identity would make the raw boundary authoritative.
        let key_span = r.byte_span()?;
        let proof_digest = r.digest()?;
        let proof_kind = match r.u32()? {
            0 => ProofKind::Exact,
            1 => ProofKind::DeterministicNormalized,
            2 => ProofKind::Correction,
            3 => ProofKind::BoundedContinuation,
            4 => ProofKind::ContextSentence,
            5 => ProofKind::ExpressionCompletion,
            _ => return Err(WireError::Header),
        };
        let source = r.u32()?;
        let model_confidence_bps = r.u32()?.try_into().map_err(|_| WireError::Header)?;
        if key_span.start != 0 || key_span.end != 0 || proof_digest != [0; 32] || source != 0 {
            return Err(WireError::Header);
        }
        let mut claim = L2CandidateClaim {
            text,
            typed_syllables,
            normalized_syllables,
            continuation_syllables,
            key_span: stamp.remaining_key_span,
            proof_digest: [0; 32],
            proof_kind,
            source: format::ai_contract::CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&stamp.registration_stamp());
        ValidatedL2Candidate::from_wire_with_confidence(claim, model_confidence_bps)
            .map_err(|_| WireError::Header)
    })
}

fn read_association_list(
    r: &mut Reader<'_>,
    stamp: &L2RequestStamp,
) -> Result<Vec<Association>, WireError> {
    r.list_bounded(ASSOCIATION_MAX_ITEMS, |r| {
        let text = r.string_bounded(ASSOCIATION_TEXT_BYTES)?;
        let composition_revision = r.u64()?;
        let remaining_key_digest = r.digest()?;
        let context_revision = r.u64()?;
        let context_digest = r.digest()?;
        // The anchor slots are layout placeholders only, exactly like the
        // candidate key span / proof / source slots: the host rebuilds the
        // anchor from the request stamp it owns (see `read_candidate_list`).
        // A producer that carries its own anchor here is rejected, so the
        // raw boundary stays non-authoritative.
        if composition_revision != 0
            || remaining_key_digest != [0; 32]
            || context_revision != 0
            || context_digest != [0; 32]
        {
            return Err(WireError::Header);
        }
        Ok(Association {
            text,
            anchor: AssociationAnchor {
                composition_revision: stamp.composition_revision,
                remaining_key_digest: stamp.normalized_key_digest,
                context_revision: stamp.context_revision,
                context_digest: stamp.context_digest,
            },
        })
    })
}

// MARK: - Wire enums

fn association_mode_wire(mode: AssociationMode) -> u32 {
    match mode {
        AssociationMode::DisabledWithoutContext => 0,
        AssociationMode::Enabled => 1,
    }
}

fn association_mode_wire_to(wire: u32) -> Result<AssociationMode, WireError> {
    match wire {
        0 => Ok(AssociationMode::DisabledWithoutContext),
        1 => Ok(AssociationMode::Enabled),
        _ => Err(WireError::Tag),
    }
}

// MARK: - Error helpers

impl L2RequestEnvelope {
    fn privacy_check(&self) -> Result<(), WireError> {
        match self.privacy {
            PRIVACY_LOCAL => Ok(()),
            PRIVACY_CLOUD
                if self.payload.l1_preview.len()
                    <= format::constants::L1_CLOUD_PREVIEW_MAX_ITEMS =>
            {
                Ok(())
            }
            PRIVACY_CLOUD => Err(WireError::Capacity),
            _ => Err(WireError::Tag),
        }
    }
}

impl L2DispatchEnvelope {
    fn privacy_check(&self) -> Result<(), WireError> {
        match self.privacy {
            PRIVACY_LOCAL => Ok(()),
            PRIVACY_CLOUD
                if self.payload.l1_preview.len()
                    <= format::constants::L1_CLOUD_PREVIEW_MAX_ITEMS =>
            {
                Ok(())
            }
            PRIVACY_CLOUD => Err(WireError::Capacity),
            _ => Err(WireError::Tag),
        }
    }
}

fn domain(_: ai::TrackBCError) -> WireError {
    // We deliberately do not propagate the inner domain tag through the FFI — callers
    // can re-run `validate()` to introspect, but the wire layer is binary.
    WireError::Header
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stamp() -> L2RequestStamp {
        L2RequestStamp {
            schema_version: format::constants::AI_CONTRACT_SCHEMA,
            request_id: 7,
            session_id: 1,
            activation_id: 2,
            generation: 3,
            config_revision: 4,
            privacy_revision: 5,
            composition_revision: 6,
            raw_key_digest: [1; 32],
            normalized_key_digest: [2; 32],
            remaining_key_span: format::ai_contract::ByteSpan { start: 0, end: 2 },
            selected_prefix_digest: [3; 32],
            l1_revision: 8,
            l1_candidate_digest: [4; 32],
            engine_instance: 9,
            dictionary_epoch: 10,
            scheme: "quanpin".to_owned(),
            association_mode: AssociationMode::DisabledWithoutContext,
            context_revision: 11,
            context_digest: [5; 32],
        }
    }

    fn envelope() -> L2RequestEnvelope {
        let stamp = stamp();
        L2RequestEnvelope {
            request_id: stamp.request_id,
            generation: stamp.generation,
            deadline_ms: 753,
            privacy: PRIVACY_LOCAL,
            stamp: stamp.clone(),
            payload: L2ProviderRequest {
                schema_version: format::constants::AI_CONTRACT_SCHEMA,
                scheme: "quanpin".to_owned(),
                normalized_pinyin: "ni".to_owned(),
                selected_prefix: String::new(),
                remaining_key_digest: stamp.normalized_key_digest,
                association_mode: AssociationMode::DisabledWithoutContext,
                context: None,
                l1_preview: Vec::new(),
                timing_eligible: false,
            },
        }
    }

    #[test]
    fn l2_request_round_trip_keeps_schema_four_and_full_stamp() {
        let expected = envelope();
        let bytes = encode_l2_request(&expected).expect("valid L2 request");
        assert_eq!(
            u32::from_le_bytes(bytes[..4].try_into().unwrap()),
            L2_SCHEMA
        );
        assert_eq!(decode_l2_request(&bytes).expect("round trip"), expected);
    }

    #[test]
    fn cloud_preview_allows_exactly_five_request_and_dispatch_round_trips() {
        let mut cloud = envelope();
        cloud.privacy = PRIVACY_CLOUD;
        cloud.payload.l1_preview = (0..5).map(preview_candidate).collect();
        let bytes = encode_l2_request(&cloud).expect("cloud preview cap is five");
        assert_eq!(
            decode_l2_request(&bytes).expect("cloud request round trip"),
            cloud
        );

        let dispatch = L2DispatchEnvelope {
            privacy: cloud.privacy,
            stamp: cloud.stamp,
            payload: cloud.payload,
        };
        let bytes = encode_l2_dispatch(&dispatch).expect("cloud preview cap is five");
        assert_eq!(
            decode_l2_dispatch(&bytes).expect("cloud dispatch round trip"),
            dispatch
        );
    }

    #[test]
    fn local_preview_allows_twelve_but_cloud_rejects_six() {
        let mut local = envelope();
        local.payload.l1_preview = (0..format::constants::L1_PREVIEW_MAX_ITEMS)
            .map(preview_candidate)
            .collect();
        let bytes = encode_l2_request(&local).expect("local preview cap is twelve");
        assert_eq!(decode_l2_request(&bytes).expect("local round trip"), local);

        let mut cloud = local;
        cloud.privacy = PRIVACY_CLOUD;
        cloud
            .payload
            .l1_preview
            .truncate(format::constants::L1_CLOUD_PREVIEW_MAX_ITEMS + 1);
        assert_eq!(encode_l2_request(&cloud), Err(WireError::Capacity));
        assert_eq!(
            encode_l2_dispatch(&L2DispatchEnvelope {
                privacy: PRIVACY_CLOUD,
                stamp: cloud.stamp,
                payload: cloud.payload,
            }),
            Err(WireError::Capacity)
        );
    }

    fn preview_candidate(index: usize) -> BoundedLocalCandidate {
        BoundedLocalCandidate {
            text: "你".to_owned(),
            normalized_syllables: vec!["ni".to_owned()],
            key_span: format::ai_contract::ByteSpan { start: 0, end: 2 },
            source_digest: [index as u8 + 1; 32],
        }
    }

    fn plain_result(decision: Option<DecisionClaim>) -> L2Result {
        L2Result {
            schema_version: AI_CONTRACT_SCHEMA,
            request: stamp(),
            replacement_candidates: Vec::new(),
            associations: Vec::new(),
            sentence_candidate: None,
            decision,
        }
    }

    fn promote_claim() -> DecisionClaim {
        DecisionClaim {
            action: ai::DECISION_ACTION_PROMOTE,
            target: "阻止".to_owned(),
            pinyin: "zu zhi".to_owned(),
            span: Some(format::ai_contract::ByteSpan { start: 0, end: 5 }),
            quote: "我赶紧".to_owned(),
            model_confidence_bits: 0.5f32.to_bits(),
        }
    }

    /// 冻结的向后兼容性：V1 base 布局逐字节不变，decision 只能追加在末尾。
    #[test]
    fn l2_result_decision_section_is_appended_after_an_unchanged_v1_base() {
        let v1 = encode_l2_result(&plain_result(None)).expect("v1 result");
        let with_decision =
            encode_l2_result(&plain_result(Some(promote_claim()))).expect("result + decision");
        assert!(
            with_decision.starts_with(&v1),
            "base layout must not move when a decision is appended"
        );
        let appended = &with_decision[v1.len()..];
        assert_eq!(
            u32::from_le_bytes(appended[..4].try_into().unwrap()),
            L2_DECISION_SECTION
        );
        assert_eq!(
            decode_l2_result(&with_decision)
                .expect("round trip")
                .decision,
            Some(promote_claim())
        );
        // V1 生产者不写任何字节 → 解码为 None（不是默认决策）。
        assert_eq!(decode_l2_result(&v1).expect("v1 decode").decision, None);
    }

    #[test]
    fn continuation_candidate_wire_projection_carries_full_text_reading() {
        let request = stamp();
        let registration = request.registration_stamp();
        let mut claim = L2CandidateClaim {
            text: "好的".into(),
            normalized_syllables: vec!["hao".into(), "de".into()],
            typed_syllables: vec!["hao".into()],
            continuation_syllables: vec!["de".into()],
            key_span: request.remaining_key_span,
            proof_digest: [1; 32],
            proof_kind: ProofKind::BoundedContinuation,
            source: format::ai_contract::CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&registration);
        let candidate = ValidatedL2Candidate::from_wire_with_confidence(claim, 4200).unwrap();
        let mut result = plain_result(None);
        result.replacement_candidates = vec![candidate];
        let decoded = decode_l2_result(&encode_l2_result(&result).unwrap()).unwrap();
        assert_eq!(decoded.replacement_candidates[0].text, "好的");
        assert_eq!(
            decoded.replacement_candidates[0].model_confidence_bps(),
            4200
        );
        assert_eq!(
            decoded.replacement_candidates[0].typed_syllables,
            vec![String::from("hao")]
        );
        assert_eq!(
            decoded.replacement_candidates[0].normalized_syllables,
            vec![String::from("hao"), String::from("de")]
        );
        assert_eq!(
            decoded.replacement_candidates[0].continuation_syllables,
            vec![String::from("de")]
        );
    }

    #[test]
    fn l2_result_decoder_rejects_unknown_sections_and_trailing_junk() {
        let v1 = encode_l2_result(&plain_result(None)).expect("v1 result");
        let mut unknown = v1.clone();
        unknown.extend_from_slice(&3u32.to_le_bytes());
        assert_eq!(decode_l2_result(&unknown), Err(WireError::Tag));

        let mut junk = encode_l2_result(&plain_result(Some(promote_claim()))).expect("result");
        junk.push(0);
        assert_eq!(decode_l2_result(&junk), Err(WireError::Trailing));
    }

    #[test]
    fn expression_completion_round_trip() {
        let request = stamp();
        let registration = request.registration_stamp();
        let mut claim = L2CandidateClaim {
            text: "一行白鹭上青天".into(),
            typed_syllables: vec!["yi".into(), "hang".into(), "bai".into(), "lu".into()],
            normalized_syllables: vec![
                "yi".into(),
                "hang".into(),
                "bai".into(),
                "lu".into(),
                "shang".into(),
                "qing".into(),
                "tian".into(),
            ],
            continuation_syllables: vec!["shang".into(), "qing".into(), "tian".into()],
            key_span: request.remaining_key_span,
            proof_digest: [0; 32],
            proof_kind: ProofKind::ExpressionCompletion,
            source: format::ai_contract::CandidateSource::L2Candidate,
        };
        claim.proof_digest = claim.digest_for(&registration);
        let candidate = ValidatedL2Candidate::from_wire_with_confidence(claim, 9500).unwrap();
        let mut result = plain_result(None);
        result.replacement_candidates = vec![candidate];

        let decoded = decode_l2_result(&encode_l2_result(&result).unwrap()).unwrap();

        assert_eq!(decoded, result);
        assert_eq!(
            decoded.replacement_candidates[0].proof_kind,
            ProofKind::ExpressionCompletion
        );
        assert_eq!(decoded.replacement_candidates[0].text, "一行白鹭上青天");
        assert_eq!(
            decoded.replacement_candidates[0].model_confidence_bps(),
            9500
        );
    }

    /// Hand-written Exact candidate wire bytes: the encoder can never produce an
    /// out-of-contract text, so the decoder's fail-closed bound is checked here.
    fn raw_exact_result(text: &str) -> Vec<u8> {
        let request = stamp();
        let syllables: Vec<String> = text.chars().map(|_| "yi".to_owned()).collect();
        encode_v2_l2(L2_RESULT_KIND, L2_OWNED_WIRE_BYTES, |w| {
            write_stamp(w, &request)?;
            w.list_bounded(std::slice::from_ref(&text), L2_MAX_CANDIDATES, |w, text| {
                w.string_bounded(text, SENTENCE_TEXT_BYTES)?;
                for _ in 0..2 {
                    w.list_bounded(&syllables, SENTENCE_MAX_SYLLABLES, |w, syllable| {
                        w.string_bounded(syllable, SYLLABLE_BYTES)
                    })?;
                }
                w.list_bounded(&[] as &[String], SENTENCE_MAX_SYLLABLES, |_, _| Ok(()))?;
                w.byte_span(&format::ai_contract::ByteSpan { start: 0, end: 0 })?;
                w.digest(&[0; 32])?;
                w.u32(0)?;
                w.u32(0)?;
                w.u32(0)
            })?;
            w.u32(0)?;
            Ok(())
        })
        .expect("raw Exact result bytes")
    }

    #[test]
    fn exact_candidate_longer_than_sixteen_characters_is_rejected_after_decode() {
        let sixteen = "一二三四五六七八九十一二三四五六";
        assert_eq!(sixteen.chars().count(), 16);
        assert!(
            decode_l2_result(&raw_exact_result(sixteen)).is_ok(),
            "16 characters is still a valid non-sentence candidate"
        );

        let seventeen = "一二三四五六七八九十一二三四五六七";
        assert_eq!(seventeen.chars().count(), 17);
        assert_eq!(
            decode_l2_result(&raw_exact_result(seventeen)),
            Err(WireError::Header),
            "decode must re-apply the non-sentence text bound"
        );
    }

    #[test]
    fn l2_reader_rejects_v2_schema_and_trailing_bytes() {
        let bytes = encode_l2_request(&envelope()).expect("valid L2 request");
        let mut trailing = bytes.clone();
        trailing.push(0);
        assert_eq!(decode_l2_request(&trailing), Err(WireError::Trailing));
        let mut stale = bytes;
        stale[..4].copy_from_slice(&ai::V2_SCHEMA.to_le_bytes());
        assert_eq!(decode_l2_request(&stale), Err(WireError::Schema));
    }
}
