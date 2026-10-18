use super::*;
use ai::l3_contract::*;
use format::constants::*;

fn correction_kind(r: &mut Reader<'_>) -> Result<CorrectionKind, WireError> {
    CorrectionKind::from_wire(&r.string(16)?).map_err(|_| WireError::Tag)
}
pub fn encode_l3_provider_request(value: &L3ProviderRequest) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode(ContractTag::L3ProviderRequest, |w| {
        w.u32(value.schema_version)?;
        w.string(value.correction_kind.wire_value())?;
        w.string(&value.expected_text)?;
        w.bytes(&value.expected_utf8_digest)?;
        w.u32(value.sentence_length_scalars)?;
        w.string(value.provider_scope.wire_value())
    })
}
pub fn decode_l3_provider_request(bytes: &[u8]) -> Result<L3ProviderRequest, WireError> {
    let mut r = reader(bytes, ContractTag::L3ProviderRequest)?;
    let value = L3ProviderRequest {
        schema_version: schema(&mut r)?,
        correction_kind: correction_kind(&mut r)?,
        expected_text: r.string(L3_TEXT_BYTES)?,
        expected_utf8_digest: digest(&mut r)?,
        sentence_length_scalars: r.u32()?,
        provider_scope: L3ProviderScope::from_wire(&r.string(64)?).map_err(|_| WireError::Tag)?,
    };
    r.finish()?;
    value.validate()?;
    Ok(value)
}
pub fn encode_l3_provider_response(value: &L3ProviderResponse) -> Result<Vec<u8>, WireError> {
    value.validate_shape()?;
    encode(ContractTag::L3ProviderResponse, |w| {
        w.u32(value.schema_version)?;
        w.string(value.correction_kind.wire_value())?;
        w.bytes(&value.expected_utf8_digest)?;
        w.string(&value.replacement_text)?;
        w.count(value.edits.len())?;
        for e in &value.edits {
            w.u64(e.relative_utf16_start)?;
            w.u64(e.relative_utf16_end)?;
            w.string(&e.expected_text)?;
            w.string(&e.replacement_text)?;
        }
        Ok(())
    })
}
pub fn decode_l3_provider_response(bytes: &[u8]) -> Result<L3ProviderResponse, WireError> {
    let mut r = reader(bytes, ContractTag::L3ProviderResponse)?;
    let schema_version = schema(&mut r)?;
    let correction_kind = correction_kind(&mut r)?;
    let expected_utf8_digest = digest(&mut r)?;
    let replacement_text = r.string(L3_TEXT_BYTES)?;
    let count = r.count(L3_MAX_EDITS, 24)?;
    let mut edits = Vec::with_capacity(count);
    for _ in 0..count {
        edits.push(LocalEdit {
            relative_utf16_start: r.u64()?,
            relative_utf16_end: r.u64()?,
            expected_text: r.string(4)?,
            replacement_text: r.string(4)?,
        });
    }
    r.finish()?;
    let value = L3ProviderResponse {
        schema_version,
        correction_kind,
        expected_utf8_digest,
        replacement_text,
        edits,
    };
    value.validate_shape()?;
    Ok(value)
}
/// Transport shape alone cannot prove a replacement. Bind to the retained local
/// request before constructing an L3CorrectionResult; no network range is used.
pub fn decode_l3_provider_response_for_request(
    bytes: &[u8],
    request: &L3ProviderRequest,
) -> Result<L3ProviderResponse, WireError> {
    request.validate()?;
    let value = decode_l3_provider_response(bytes)?;
    value.validate_against(&request.expected_text)?;
    Ok(value)
}
