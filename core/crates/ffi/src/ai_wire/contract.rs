//! Behavior-revision records: schema=1, magic=LXR1, closed tag, exact length.
//! This namespace is deliberately disjoint from old schema1/schema2 rank/continuation.
mod commit;
mod l2;
mod l3;
pub use commit::*;
pub use l2::*;
pub use l3::*;

use super::{
    WireError,
    reader::Reader,
    writer::{self, Writer},
};
use format::ai_contract::{ByteSpan, ContractError, Digest};
use format::constants::{AI_CONTRACT_SCHEMA, L2_OWNED_BYTES};
const MAGIC: u32 = 0x3152584c; // LE "LXR1"
const STAMP: u32 = 101;
const CANDIDATE: u32 = 102;
const L2_RESULT: u32 = 103;
const L2_REQUEST: u32 = 104;
const L3_RESPONSE: u32 = 105;
const L3_REQUEST: u32 = 106;
const CANDIDATE_ID: u32 = 107;
const ASSOCIATION_ID: u32 = 108;
const COMMIT_RECEIPT: u32 = 109;
const PREPARED_COMMIT: u32 = 110;

impl From<ContractError> for WireError {
    fn from(_: ContractError) -> Self {
        Self::Domain(ai::TrackBCError::Proof)
    }
}
fn reader(bytes: &[u8], tag: u32) -> Result<Reader<'_>, WireError> {
    if bytes.len() > L2_OWNED_BYTES {
        return Err(WireError::Capacity);
    }
    let mut r = Reader::new(bytes)?;
    if r.u32()? != MAGIC || r.u32()? != tag {
        return Err(WireError::Tag);
    }
    Ok(r)
}
fn encode(
    tag: u32,
    f: impl Fn(&mut Writer) -> Result<(), WireError>,
) -> Result<Vec<u8>, WireError> {
    debug_assert_eq!(AI_CONTRACT_SCHEMA, 1);
    writer::encode(L2_OWNED_BYTES, |w| {
        w.u32(MAGIC)?;
        w.u32(tag)?;
        f(w)
    })
}
fn span(r: &mut Reader<'_>) -> Result<ByteSpan, WireError> {
    let span = ByteSpan {
        start: r.u64()?,
        end: r.u64()?,
    };
    if !span.valid() {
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
