//! 仅宿主控制面（与 Provider 105/106 namespace 严格隔离）。
use super::commit::{cursor, document, range, write_cursor, write_document, write_range};
use super::*;
use ai::l3_contract::L3ProviderResponse;
use ai::l3_host_records::{HostRangeProof, L3HostSnapshot};
use ai::produced_span_ledger::L3Admission;
use ai::{L3AutoEffect, L3AutoProviderMode};
use format::constants::L3_TEXT_BYTES;

pub const L3_CONFIG_EVENT: u32 = 72;
pub const L3_TIMER_EVENT: u32 = 73;
pub const L3_DELIVERY_EVENT: u32 = 74;
fn boolean(r: &mut Reader<'_>) -> Result<bool, WireError> {
    match r.u32()? {
        0 => Ok(false),
        1 => Ok(true),
        _ => Err(WireError::Tag),
    }
}
fn mode(raw: u32) -> Result<L3AutoProviderMode, WireError> {
    match raw {
        1 => Ok(L3AutoProviderMode::Local),
        2 => Ok(L3AutoProviderMode::Cloud),
        3 => Ok(L3AutoProviderMode::Cloud),
        _ => Err(WireError::Tag),
    }
}
pub fn encode_l3_auto_config(
    a: &L3Admission,
    mode: L3AutoProviderMode,
) -> Result<Vec<u8>, WireError> {
    encode(ContractTag::L3AutoConfig, |w| {
        w.u32(mode as u32)?;
        for b in [
            a.ai_master_enabled,
            a.l3_auto_enabled,
            a.independent_consent,
            a.provider_scope_matches,
            a.safe_target,
            a.privacy_allows_exact_text,
            a.macos_atomic_ready,
            a.ios_keyboard_v1,
        ] {
            w.u32(u32::from(b))?;
        }
        w.u64(a.config_revision)?;
        w.u64(a.privacy_revision)?;
        w.u64(a.capability_revision)
    })
}
pub fn decode_l3_auto_config(bytes: &[u8]) -> Result<(L3Admission, L3AutoProviderMode), WireError> {
    let mut r = reader(bytes, ContractTag::L3AutoConfig)?;
    let mode = mode(r.u32()?)?;
    let a = L3Admission {
        ai_master_enabled: boolean(&mut r)?,
        l3_auto_enabled: boolean(&mut r)?,
        independent_consent: boolean(&mut r)?,
        provider_scope_matches: boolean(&mut r)?,
        safe_target: boolean(&mut r)?,
        privacy_allows_exact_text: boolean(&mut r)?,
        macos_atomic_ready: boolean(&mut r)?,
        ios_keyboard_v1: boolean(&mut r)?,
        config_revision: r.u64()?,
        privacy_revision: r.u64()?,
        capability_revision: r.u64()?,
    };
    r.finish()?;
    Ok((a, mode))
}
pub fn encode_l3_auto_timer(id: u64, due: u64, deadline: u64) -> Result<Vec<u8>, WireError> {
    encode(ContractTag::L3AutoTimer, |w| {
        w.u64(id)?;
        w.u64(due)?;
        w.u64(deadline)
    })
}
pub fn decode_l3_auto_timer(bytes: &[u8]) -> Result<u64, WireError> {
    let mut r = reader(bytes, ContractTag::L3AutoTimer)?;
    let id = r.u64()?;
    r.u64()?;
    r.u64()?;
    r.finish()?;
    if id == 0 {
        return Err(WireError::Tag);
    }
    Ok(id)
}
pub fn encode_l3_host_range(p: &HostRangeProof) -> Result<Vec<u8>, WireError> {
    p.validate()?;
    encode(ContractTag::HostRangeProof, |w| {
        w.u64(p.source_sentence_id)?;
        write_range(w, p.utf16_range)?;
        w.string(&p.expected_text)?;
        w.bytes(&p.expected_utf8_digest)?;
        write_cursor(w, &p.pre_write_cursor_anchor)?;
        write_document(w, &p.pre_write_document_anchor)?;
        w.u64(p.capability_revision)
    })
}
pub fn decode_l3_host_range(bytes: &[u8]) -> Result<HostRangeProof, WireError> {
    let mut r = reader(bytes, ContractTag::HostRangeProof)?;
    let p = HostRangeProof {
        source_sentence_id: r.u64()?,
        utf16_range: range(&mut r)?,
        expected_text: r.string(L3_TEXT_BYTES)?,
        expected_utf8_digest: digest(&mut r)?,
        pre_write_cursor_anchor: cursor(&mut r)?,
        pre_write_document_anchor: document(&mut r)?,
        capability_revision: r.u64()?,
    };
    r.finish()?;
    p.validate()?;
    Ok(p)
}
pub fn encode_l3_auto_delivery(
    id: u64,
    response: &L3ProviderResponse,
    host: &L3HostSnapshot,
) -> Result<Vec<u8>, WireError> {
    let body = encode_l3_provider_response(response)?;
    let proof = encode_l3_host_range(&host.range_proof)?;
    encode(ContractTag::L3AutoDelivery, |w| {
        w.u64(id)?;
        w.bytes(&body)?;
        w.bytes(&proof)?;
        w.u32(u32::from(host.platform_atomic_replace_ready))
    })
}
pub fn decode_l3_auto_delivery(
    bytes: &[u8],
) -> Result<(u64, L3ProviderResponse, L3HostSnapshot), WireError> {
    let mut r = reader(bytes, ContractTag::L3AutoDelivery)?;
    let id = r.u64()?;
    let response =
        decode_l3_provider_response(&r.bytes_v2(ContractTag::L3ProviderResponse.byte_cap())?)?;
    let range_proof = decode_l3_host_range(&r.bytes_v2(ContractTag::HostRangeProof.byte_cap())?)?;
    let ready = boolean(&mut r)?;
    r.finish()?;
    Ok((
        id,
        response,
        L3HostSnapshot {
            range_proof,
            platform_atomic_replace_ready: ready,
        },
    ))
}
/// 返回 native effect kind/arguments + owned bounded payload；Provider 只能拿 nested 106。
pub fn encode_l3_auto_effect(e: &L3AutoEffect) -> Result<(u32, u32, u64, Vec<u8>), WireError> {
    Ok(match e {
        L3AutoEffect::Wake {
            request_id,
            due_ms,
            deadline_ms,
        } => (
            70,
            0,
            *due_ms,
            encode_l3_auto_timer(*request_id, *due_ms, *deadline_ms)?,
        ),
        L3AutoEffect::Cancel { request_id } => {
            (72, 0, *request_id, encode_l3_auto_timer(*request_id, 0, 0)?)
        }
        L3AutoEffect::Request {
            request_id,
            deadline_ms,
            mode,
            request,
            host_range_proof,
        } => {
            let body = encode_l3_provider_request(request)?;
            let proof = encode_l3_host_range(host_range_proof)?;
            let payload = encode(ContractTag::L3AutoDispatch, |w| {
                w.u64(*request_id)?;
                w.u64(*deadline_ms)?;
                w.u32(*mode as u32)?;
                w.bytes_v2(&body)?;
                w.bytes_v2(&proof)
            })?;
            (71, *mode as u32, *deadline_ms, payload)
        }
        L3AutoEffect::AtomicReplace {
            request_id,
            request: p,
        } => {
            let payload = encode(ContractTag::AtomicReplaceRequest, |w| {
                w.u64(p.source_sentence_id)?;
                w.u64(p.session_id)?;
                w.u64(p.activation_id)?;
                write_range(w, p.utf16_range)?;
                w.string(&p.expected_text)?;
                w.bytes(&p.expected_utf8_digest)?;
                w.string(&p.replacement_text)?;
                w.u64(p.correction_generation)?;
                write_cursor(w, &p.pre_write_cursor_anchor)?;
                write_document(w, &p.pre_write_document_anchor)
            })?;
            (73, 0, *request_id, payload)
        }
    })
}
