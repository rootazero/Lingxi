//! Track B/C LE payload codec。安全 API 从不解引用 native 裸指针。
pub mod contract;
mod correction;
mod effect;
mod event;
pub mod l2_codec;
pub mod l2_overlay;
pub(crate) mod l2_promotion_wire;
pub mod l2_timer;
pub mod local_context_score;
pub mod local_decode;
mod reader;
mod records;
mod result;
mod v2_dispatch;
mod v2_records;
mod write_records;
mod writer;

pub use correction::*;
pub use effect::{encode_candidate_changed, encode_track_bc_effect};
pub use event::decode_track_bc_event;
pub use l2_codec::{
    L2_DISPATCH_KIND, L2_REQUEST_KIND, L2_RESULT_KIND, L2_SCHEMA, L2DispatchEnvelope,
    L2RequestEnvelope, decode_l2_dispatch, decode_l2_request, decode_l2_result, encode_l2_dispatch,
    encode_l2_request, encode_l2_result,
};
pub use result::decode_track_bc_result;
pub use v2_dispatch::*;

use crate::{LxBytes, ai_abi::LxAiIdentity};
use ai::track_bc::{TrackBCError, TrackBCIdentity};

// Wire 固定布局常量集中区；领域容量直接使用 ai::constants。
const SCHEMA: u32 = 1;
const NATIVE_VERSION: u32 = crate::LX_ABI_VERSION;
const ALIGNMENT: usize = 4;
const U32_BYTES: usize = 4;
const U64_BYTES: usize = 8;
const CANDIDATE_MIN_BYTES: usize = 24;
const CONTEXT_MIN_BYTES: usize = 12;

/// 不含输入文本的本地解码错误。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WireError {
    Header,
    Schema,
    Truncated,
    Trailing,
    Tag,
    Utf8,
    Padding,
    Capacity,
    Overflow,
    Domain(TrackBCError),
}
impl From<TrackBCError> for WireError {
    fn from(error: TrackBCError) -> Self {
        Self::Domain(error)
    }
}
impl core::fmt::Display for WireError {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        write!(f, "Track B/C wire error: {self:?}")
    }
}
impl std::error::Error for WireError {}

pub(crate) fn identity(id: LxAiIdentity) -> TrackBCIdentity {
    TrackBCIdentity {
        session_id: id.session_id,
        generation: id.generation,
        request_id: id.request_id,
        cohort_id: id.cohort_id,
        client_token: id.client_token,
        activation_token: id.activation_token,
        input_epoch: id.input_epoch,
        composition_revision: id.composition_revision,
        context_revision: id.context_revision,
        candidate_revision: id.candidate_revision,
        publication_revision: id.publication_revision,
        anchor_revision: id.anchor_revision,
        frame_generation: id.frame_generation,
        transaction_id: id.transaction_id,
        apply_nonce: id.apply_nonce,
    }
}

fn check_bytes(bytes: LxBytes, payload: &[u8], cap: usize) -> Result<(), WireError> {
    let length = usize::try_from(bytes.len).map_err(|_| WireError::Overflow)?;
    if length > cap {
        return Err(WireError::Capacity);
    }
    let pointer_matches = if payload.is_empty() {
        bytes.ptr.is_null()
    } else {
        bytes.ptr == payload.as_ptr()
    };
    if bytes._pad != 0 || length != payload.len() || !pointer_matches {
        return Err(WireError::Header);
    }
    Ok(())
}

fn check_layout<T>(size: u32, version: u32) -> Result<(), WireError> {
    check_native_layout::<T>(size, version)
}

fn check_native_layout<T>(size: u32, version: u32) -> Result<(), WireError> {
    let expected = u32::try_from(core::mem::size_of::<T>()).map_err(|_| WireError::Overflow)?;
    if size != expected || version != NATIVE_VERSION {
        return Err(WireError::Header);
    }
    Ok(())
}

/// Map original local indices to their current display slots without exposing L2 tokens.
pub fn promotion_local_indices(bytes: &[u8], generation: u64) -> Option<Vec<u32>> {
    promotion_layout(bytes, generation).map(|(locals, _)| locals)
}

/// Original local slots and the exact display position bound to the installed identity.
pub fn promotion_layout(bytes: &[u8], generation: u64) -> Option<(Vec<u32>, u32)> {
    use crate::host::l2_promotion::SlotTarget;
    let snapshot = l2_promotion_wire::decode_snapshot(bytes).ok()?;
    let first = snapshot.slots.first()?;
    if snapshot.frame_generation != generation {
        return None;
    }
    // In-place recommendations can mark several locals. Only their installed
    // primary identity authorizes the projection. No index translation is needed.
    if snapshot.slots.iter().enumerate().all(|(index, slot)| {
        matches!(slot.target, SlotTarget::L1 { base_index } if base_index as usize == index)
    }) {
        let mut primary = snapshot
            .slots
            .iter()
            .enumerate()
            .filter(|(_, slot)| slot.stable_id == snapshot.promoted_stable_id);
        let (index, slot) = primary.next()?;
        if !slot.ai_promoted || primary.next().is_some() {
            return None;
        }
        return Some(((0..snapshot.slots.len() as u32).collect(), index as u32));
    }
    // Older snapshots moved an existing entry or prepended one extra token.
    if first.stable_id != snapshot.promoted_stable_id || !first.ai_promoted {
        return None;
    }
    let extra = usize::from(matches!(first.target, SlotTarget::L2Token { .. }));
    let mut indices = vec![u32::MAX; snapshot.slots.len() - extra];
    for (position, slot) in snapshot.slots.iter().enumerate().skip(extra) {
        let SlotTarget::L1 { base_index } = slot.target else {
            return None;
        };
        let index = indices.get_mut(base_index as usize)?;
        if *index != u32::MAX || slot.ai_promoted != (position == 0) {
            return None;
        }
        *index = u32::try_from(position).ok()?;
    }
    (!indices.contains(&u32::MAX)).then_some((indices, 0))
}
