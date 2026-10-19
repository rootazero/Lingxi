//! LXR1 behavior contracts, separate from legacy schema1/schema2 rank/continuation.
//! Provider records never contain local stamps, selectable ids or host ranges.
mod commit;
mod dispatch;
mod l2;
mod l2_local;
mod l3;
mod l3_auto;
mod l3_observation;
pub use commit::*;
pub use dispatch::*;
pub use l2::*;
pub use l2_local::*;
pub use l3::*;
pub use l3_auto::*;
pub use l3_observation::*;

use super::{
    WireError,
    reader::Reader,
    writer::{self, Writer},
};
use format::ai_contract::{ByteSpan, ContractError, Digest};
use format::constants::AI_CONTRACT_SCHEMA;

impl From<ContractError> for WireError {
    fn from(error: ContractError) -> Self {
        match error {
            ContractError::Capacity => Self::Capacity,
            ContractError::Text => Self::Domain(ai::TrackBCError::Field),
            ContractError::Binding => Self::Domain(ai::TrackBCError::Identity),
            ContractError::Proof => Self::Domain(ai::TrackBCError::Proof),
        }
    }
}
fn reader(bytes: &[u8], tag: ContractTag) -> Result<Reader<'_>, WireError> {
    if contract_tag(bytes)? != tag {
        return Err(WireError::Tag);
    }
    let mut r = Reader::new(bytes)?;
    r.u32()?; // LXR1 magic, already checked by dispatch.
    r.u32()?; // Closed record tag, already checked by dispatch.
    Ok(r)
}
fn encode(
    tag: ContractTag,
    f: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    debug_assert_eq!(AI_CONTRACT_SCHEMA, 1);
    writer::encode(tag.byte_cap(), |w| {
        w.u32(CONTRACT_MAGIC)?;
        w.u32(tag as u32)?;
        f(w)
    })
}
fn schema(r: &mut Reader<'_>) -> Result<u32, WireError> {
    let value = r.u32()?;
    if value != AI_CONTRACT_SCHEMA {
        return Err(WireError::Schema);
    }
    Ok(value)
}
fn span(r: &mut Reader<'_>) -> Result<ByteSpan, WireError> {
    let span = ByteSpan {
        start: r.u64()?,
        end: r.u64()?,
    };
    if !format::ai_contract::bounded_key_span(span) {
        return Err(WireError::Domain(ai::TrackBCError::Span));
    }
    Ok(span)
}
fn write_span(w: &mut Writer, s: ByteSpan) -> Result<(), WireError> {
    w.u64(s.start)?;
    w.u64(s.end)
}
fn digest(r: &mut Reader<'_>) -> Result<Digest, WireError> {
    r.take(32)?.try_into().map_err(|_| WireError::Truncated)
}
fn strings(r: &mut Reader<'_>) -> Result<Vec<String>, WireError> {
    let count = r.count(format::constants::L2_TEXT_SCALARS, 4)?;
    (0..count)
        .map(|_| r.string(format::constants::SYLLABLE_BYTES))
        .collect()
}
fn write_strings(w: &mut Writer, strings: &[String]) -> Result<(), WireError> {
    w.count(strings.len())?;
    for s in strings {
        w.string(s)?;
    }
    Ok(())
}
