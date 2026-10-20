//! Owned FFI view of an installed overlay, distinct from provider result kind=5.
//! Schema 3/kind 28: nested result bytes, token ids, L1 prefix/displaced base indices,
//! append index. Associations in the result carry request-scoped IDs
//! (1-based order); frame_id=request_id, never an L1 candidate identity.
use super::l2_codec::{L2_OWNED_WIRE_BYTES, L2_SCHEMA, decode_l2_result, encode_l2_result};
use super::{WireError, reader::Reader, writer::Writer};
use ai::{L2Overlay, l2_contract::L2Result};

pub const L2_OVERLAY_KIND: u32 = 28;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct L2OverlayView {
    pub result: L2Result,
    pub token_ids: Vec<u64>,
    pub l1_prefix: Vec<u32>,
    pub displaced_l1: Vec<u32>,
    pub append_index: u32,
    pub frame_generation: u64,
    pub associations: Vec<ai::l2_contract::ValidatedAssociation>,
}
impl L2OverlayView {
    pub(crate) fn from_installed(
        overlay: &L2Overlay,
        result: L2Result,
        token_ids: Vec<u64>,
        frame_generation: u64,
    ) -> Result<Self, WireError> {
        let view = Self {
            result,
            token_ids,
            l1_prefix: overlay
                .l1_prefix()
                .iter()
                .map(|c| c.base_rank() as u32)
                .collect(),
            displaced_l1: overlay
                .displaced_l1()
                .iter()
                .map(|c| c.base_rank() as u32)
                .collect(),
            append_index: overlay.append_index() as u32,
            frame_generation,
            associations: overlay
                .associations()
                .iter()
                .map(|a| a.association().clone())
                .collect(),
        };
        view.validate()?;
        Ok(view)
    }
    fn validate(&self) -> Result<(), WireError> {
        self.result.validate_against(&self.result.request)?;
        if self.token_ids.len() != self.result.replacement_candidates.len()
            || self.token_ids.len() > 2
            || self.token_ids.contains(&0)
            || self
                .token_ids
                .iter()
                .enumerate()
                .any(|(i, id)| self.token_ids[..i].contains(id))
            || self.l1_prefix.len() > ai::MAX_CANDIDATE_ITEMS
            || self.displaced_l1.len() > 2
            || self.append_index as usize != self.l1_prefix.len()
            || self
                .l1_prefix
                .iter()
                .chain(&self.displaced_l1)
                .enumerate()
                .any(|(i, base)| *base as usize != i)
        {
            return Err(WireError::Capacity);
        }
        Ok(())
    }
}

pub fn encode_l2_overlay(view: &L2OverlayView) -> Result<Vec<u8>, WireError> {
    view.validate()?;
    let result = encode_l2_result(&view.result)?;
    let write = |w: &mut Writer| {
        w.u32(L2_SCHEMA)?;
        w.u32(L2_OVERLAY_KIND)?;
        w.bytes_v2(&result)?;
        w.list_bounded(&view.token_ids, 2, |w, id| w.u64(*id))?;
        w.list_bounded(&view.l1_prefix, ai::MAX_CANDIDATE_ITEMS, |w, i| w.u32(*i))?;
        w.list_bounded(&view.displaced_l1, 2, |w, i| w.u32(*i))?;
        w.u32(view.append_index)?;
        w.u64(view.frame_generation)?;
        w.list_bounded(&view.associations, 3, |w, a| {
            w.u64(a.identity.frame_id)?;
            w.u64(a.identity.id)?;
            w.digest(&a.identity.anchor_digest)?;
            w.u64(a.accept_token.request_id)?;
            w.u64(a.accept_token.frame_id)?;
            w.u64(a.accept_token.association_id)
        })
    };
    let mut measure = Writer::new_measure(L2_OWNED_WIRE_BYTES);
    write(&mut measure)?;
    let mut writer = Writer::new_alloc(L2_OWNED_WIRE_BYTES, measure.length());
    write(&mut writer)?;
    writer.into_bytes()
}

/// FFI consumers decode a value, never borrowed Rust overlay references.
pub fn decode_l2_overlay(bytes: &[u8]) -> Result<L2OverlayView, WireError> {
    let mut r = Reader::l2(bytes, L2_OVERLAY_KIND, L2_OWNED_WIRE_BYTES)?;
    let result = decode_l2_result(&r.bytes_v2(L2_OWNED_WIRE_BYTES)?)?;
    let mut view = L2OverlayView {
        result,
        token_ids: r.list_bounded(2, |r| r.u64())?,
        l1_prefix: r.list_bounded(ai::MAX_CANDIDATE_ITEMS, |r| r.u32())?,
        displaced_l1: r.list_bounded(2, |r| r.u32())?,
        append_index: r.u32()?,
        frame_generation: r.u64()?,
        associations: Vec::new(),
    };
    let bindings = r.list_bounded(3, |r| {
        Ok((
            r.u64()?,
            r.u64()?,
            r.digest()?,
            r.u64()?,
            r.u64()?,
            r.u64()?,
        ))
    })?;
    if bindings.len() != view.result.associations.len() {
        return Err(WireError::Capacity);
    }
    for (a, (frame_id, id, anchor_digest, request_id, token_frame, association_id)) in
        view.result.associations.iter().zip(bindings)
    {
        if anchor_digest != a.anchor.binding_digest()
            || frame_id != view.result.request.request_id
            || token_frame != frame_id
            || request_id != frame_id
            || association_id != id
            || id == 0
        {
            return Err(WireError::Tag);
        }
        view.associations
            .push(ai::l2_contract::ValidatedAssociation {
                kind: ai::l2_contract::AssociationKind::Association,
                identity: format::ai_contract::AssociationIdentity {
                    frame_id,
                    id,
                    source: format::ai_contract::CommitSource::Association,
                    text: a.text.clone(),
                    anchor_digest,
                },
                anchor: a.anchor.clone(),
                accept_token: ai::l2_contract::AssociationAcceptToken {
                    request_id,
                    frame_id: token_frame,
                    association_id,
                },
            });
    }
    r.finish()?;
    view.validate()?;
    Ok(view)
}
