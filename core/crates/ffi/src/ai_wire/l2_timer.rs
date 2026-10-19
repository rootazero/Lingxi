//! Bounded L2 wake effect / timer event, separate from legacy Track B/C timers.
//! Native effect kind 29 and event kind 28 share this schema-3/kind-29 payload.
//! Host echoes the owned generation/deadline; runtime remains the one-shot authority.
use super::{WireError, reader::Reader};

pub const L2_WAKE_KIND: u32 = 29;
pub const L2_TIMER_KIND: u32 = 28;
pub const L2_TIMER_BYTES: usize = 24;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct L2Wake {
    pub generation: u64,
    pub deadline_ms: u64,
}

pub fn encode_l2_wake(wake: L2Wake) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(L2_TIMER_BYTES);
    bytes.extend_from_slice(&super::l2_codec::L2_SCHEMA.to_le_bytes());
    bytes.extend_from_slice(&L2_WAKE_KIND.to_le_bytes());
    bytes.extend_from_slice(&wake.generation.to_le_bytes());
    bytes.extend_from_slice(&wake.deadline_ms.to_le_bytes());
    bytes
}

pub fn decode_l2_wake(bytes: &[u8]) -> Result<L2Wake, WireError> {
    let mut reader = Reader::l2(bytes, L2_WAKE_KIND, L2_TIMER_BYTES)?;
    let wake = L2Wake {
        generation: reader.u64()?,
        deadline_ms: reader.u64()?,
    };
    reader.finish()?;
    Ok(wake)
}
