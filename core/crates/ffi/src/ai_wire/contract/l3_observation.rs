//! 宿主事实 namespace：绝不接受 Provider body/proof/绝对写入命令。
use super::commit::{
    cursor, document, range, source, write_cursor, write_document, write_range, write_source,
};
use super::*;
use ai::{l3_host_records::HostReadbackWindow, produced_span_ledger::ObservedSuccessfulCommit};
use format::constants::L3_TEXT_BYTES;

pub const L3_OBSERVE_EVENT: u32 = 70;
pub const L3_INVALIDATE_EVENT: u32 = 71;

pub fn encode_l3_observed_commit(c: &ObservedSuccessfulCommit) -> Result<Vec<u8>, WireError> {
    encode(ContractTag::ObservedSuccessfulCommit, |w| {
        w.u64(c.session_id)?;
        w.u64(c.activation_id)?;
        w.u64(c.generation)?;
        w.u64(c.commit_id)?;
        w.u64(c.commit_sequence)?;
        write_source(w, c.source)?;
        w.string(&c.text)?;
        write_range(w, c.committed_range)?;
        write_range(w, c.l1_range)?;
        w.optional_v2(&c.association_range, |w, r| write_range(w, *r))?;
        let p = &c.post_write;
        write_document(w, &p.document_anchor)?;
        write_cursor(w, &p.cursor_anchor)?;
        write_range(w, p.window_range)?;
        w.string(&p.window_text)?;
        w.bytes(&p.window_utf8_digest)?;
        w.u64(p.capability_revision)?;
        w.u32(u32::from(c.enter_confirmation))
    })
}
pub fn decode_l3_observed_commit(bytes: &[u8]) -> Result<ObservedSuccessfulCommit, WireError> {
    let mut r = reader(bytes, ContractTag::ObservedSuccessfulCommit)?;
    let session_id = r.u64()?;
    let activation_id = r.u64()?;
    let generation = r.u64()?;
    let commit_id = r.u64()?;
    let commit_sequence = r.u64()?;
    let source = source(&mut r)?;
    let text = r.string(L3_TEXT_BYTES)?;
    let committed_range = range(&mut r)?;
    let l1_range = range(&mut r)?;
    let association_range = match r.u32()? {
        0 => None,
        1 => Some(range(&mut r)?),
        _ => return Err(WireError::Tag),
    };
    let document_anchor = document(&mut r)?;
    let cursor_anchor = cursor(&mut r)?;
    let window_range = range(&mut r)?;
    let window_text = r.string(L3_TEXT_BYTES)?;
    let window_utf8_digest = digest(&mut r)?;
    let capability_revision = r.u64()?;
    let enter_confirmation = match r.u32()? {
        0 => false,
        1 => true,
        _ => return Err(WireError::Tag),
    };
    r.finish()?;
    Ok(ObservedSuccessfulCommit {
        session_id,
        activation_id,
        generation,
        commit_id,
        commit_sequence,
        source,
        text,
        committed_range,
        l1_range,
        association_range,
        enter_confirmation,
        post_write: HostReadbackWindow {
            session_id,
            activation_id,
            document_anchor,
            cursor_anchor,
            window_range,
            window_text,
            window_utf8_digest,
            capability_revision,
        },
    })
}
/// reason 仅供 closed schema 校验；不将宿主未知范围变成可写范围。
pub fn encode_l3_invalidation(reason: u32) -> Result<Vec<u8>, WireError> {
    if !(1..=8).contains(&reason) {
        return Err(WireError::Tag);
    }
    encode(ContractTag::ProducedSpanInvalidation, |w| w.u32(reason))
}
pub fn decode_l3_invalidation(bytes: &[u8]) -> Result<u32, WireError> {
    let mut r = reader(bytes, ContractTag::ProducedSpanInvalidation)?;
    let reason = r.u32()?;
    r.finish()?;
    if !(1..=8).contains(&reason) {
        return Err(WireError::Tag);
    }
    Ok(reason)
}
