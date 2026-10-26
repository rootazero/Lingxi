//! Provider codecs only. No request/session/generation, local proof or accept token.
use super::*;
use ai::l2_contract::*;
use format::constants::*;

pub(super) fn mode(r: &mut Reader<'_>) -> Result<AssociationMode, WireError> {
    AssociationMode::from_wire(&r.string(32)?).map_err(|_| WireError::Tag)
}
pub(super) fn write_mode(w: &mut Writer, m: AssociationMode) -> Result<(), WireError> {
    w.string(m.wire_value())
}
pub fn encode_l2_provider_request(request: &L2ProviderRequest) -> Result<Vec<u8>, WireError> {
    request.validate()?;
    encode(ContractTag::L2ProviderRequest, |w| {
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
    let mut r = reader(bytes, ContractTag::L2ProviderRequest)?;
    let schema_version = schema(&mut r)?;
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
        timing_eligible: false,
    };

    request.validate()?;
    Ok(request)
}
/// Raw strings are bounded by the response/owned budget, NOT cleaned/truncated
/// here. AI owns per-item cleaning/drop and ordered 2/3 truncation semantics.
/// Association anchors are local-only: AI derives them from its retained stamp.
pub fn encode_l2_provider_response(value: &L2ProviderResponse) -> Result<Vec<u8>, WireError> {
    raw_budget(value)?;
    encode(ContractTag::L2ProviderResponse, |w| {
        w.u32(AI_CONTRACT_SCHEMA)?;
        w.count(value.words.len())?;
        for word in &value.words {
            w.string(&word.text)?;
            w.string(&word.pinyin)?;
            w.u32(word.model_confidence_bps as u32)?;
            w.optional_v2(&word.evidence, |w, e| {
                w.bytes(&e.raw_key_digest)?;
                w.bytes(&e.normalized_key_digest)
            })?;
        }
        w.count(value.associations.len())?;
        for a in &value.associations {
            w.string(&a.text)?;
            w.string(a.kind.wire_value())?;
        }
        Ok(())
    })
}
pub fn decode_l2_provider_response(bytes: &[u8]) -> Result<L2ProviderResponse, WireError> {
    let mut r = reader(bytes, ContractTag::L2ProviderResponse)?;
    schema(&mut r)?;
    let count = r.count(
        PROVIDER_RESPONSE_BYTES / std::mem::size_of::<L2ProviderWord>(),
        12,
    )?;
    let mut words = Vec::with_capacity(count);
    for _ in 0..count {
        words.push(L2ProviderWord {
            text: r.string(PROVIDER_RESPONSE_BYTES)?,
            pinyin: r.string(PROVIDER_RESPONSE_BYTES)?,
            model_confidence_bps: r.u32()?.try_into().map_err(|_| WireError::Header)?,
            evidence: r.optional_v2(|r| {
                Ok(ProviderL2Evidence {
                    raw_key_digest: digest(r)?,
                    normalized_key_digest: digest(r)?,
                })
            })?,
        });
    }
    let count = r.count(
        PROVIDER_RESPONSE_BYTES / std::mem::size_of::<L2ProviderAssociation>(),
        8,
    )?;
    let mut associations = Vec::with_capacity(count);
    for _ in 0..count {
        associations.push(L2ProviderAssociation {
            text: r.string(PROVIDER_RESPONSE_BYTES)?,
            kind: AssociationKind::from_wire(&r.string(16)?).map_err(|_| WireError::Tag)?,
        });
    }
    r.finish()?;
    let result = L2ProviderResponse {
        words,
        associations,
        sentence_candidate: None,
        // Provider-level codecs carry no decision; the typed claim rides the
        // result wire (`ai_wire::l2_codec`) that actually reaches the host.
        decision: None,
    };
    raw_budget(&result)?;
    Ok(result)
}
fn raw_budget(value: &L2ProviderResponse) -> Result<(), WireError> {
    let mut size = std::mem::size_of_val(value)
        .saturating_add(
            value
                .words
                .capacity()
                .saturating_mul(std::mem::size_of::<L2ProviderWord>()),
        )
        .saturating_add(
            value
                .associations
                .capacity()
                .saturating_mul(std::mem::size_of::<L2ProviderAssociation>()),
        );
    for w in &value.words {
        size = size
            .saturating_add(w.text.capacity())
            .saturating_add(w.pinyin.capacity());
    }
    for a in &value.associations {
        size = size.saturating_add(a.text.capacity());
    }
    if size > PROVIDER_RESPONSE_BYTES {
        return Err(WireError::Capacity);
    }
    Ok(())
}
