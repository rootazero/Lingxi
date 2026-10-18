use super::*;
use ai::l3_contract::*;
use format::constants::*;

fn correction_kind(r: &mut Reader<'_>) -> Result<CorrectionKind, WireError> {
    match r.u32()? {
        1 => Ok(CorrectionKind::TypoOnly),
        _ => Err(WireError::Tag),
    }
}
pub fn encode_l3_provider_request(value: &L3ProviderRequest) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode(L3_REQUEST, |w| {
        w.u32(value.schema_version)?;
        w.u32(1)?;
        w.string(&value.expected_text)?;
        w.bytes(&value.expected_utf8_digest)?;
        w.u32(value.sentence_length_scalars)?;
        w.u32(match value.provider_scope {
            L3ProviderScope::CloudAuto => 1,
            L3ProviderScope::ByokAuto => 2,
        })
    })
}
pub fn decode_l3_provider_request(bytes: &[u8]) -> Result<L3ProviderRequest, WireError> {
    let mut r = reader(bytes, L3_REQUEST)?;
    let value = L3ProviderRequest {
        schema_version: r.u32()?,
        correction_kind: correction_kind(&mut r)?,
        expected_text: r.string(L3_TEXT_BYTES)?,
        expected_utf8_digest: digest(&mut r)?,
        sentence_length_scalars: r.u32()?,
        provider_scope: match r.u32()? {
            1 => L3ProviderScope::CloudAuto,
            2 => L3ProviderScope::ByokAuto,
            _ => return Err(WireError::Tag),
        },
    };
    r.finish()?;
    value.validate()?;
    Ok(value)
}
pub fn encode_l3_provider_response(value: &L3ProviderResponse) -> Result<Vec<u8>, WireError> {
    value.validate_shape()?;
    encode(L3_RESPONSE, |w| {
        w.u32(value.schema_version)?;
        w.u32(1)?;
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
    let mut r = reader(bytes, L3_RESPONSE)?;
    let schema_version = r.u32()?;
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
