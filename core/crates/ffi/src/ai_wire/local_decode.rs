//! Local-only whole-sentence pinyin decode results. This wire is independent
//! from the legacy L2 result and from the local context score wire.

use crate::ai_abi::LxAiResult;
use ai::l2_contract::{L2DecodeCandidate, L2DecodeResult};

use super::l2_codec::{encode_v2_l2, read_stamp, write_stamp};
use super::reader::Reader;
use super::{WireError, check_bytes, check_layout};

/// Dedicated local decode result kind. Legacy L2 results remain kind 5 and the
/// local context scores remain kind 6.
pub const LOCAL_DECODE_RESULT_KIND: u32 = 7;
/// Maximum bytes for any local decode envelope.
pub const LOCAL_DECODE_WIRE_BYTES: usize = 16 * 1024;
/// Maximum number of decoded candidates in one result.
pub const LOCAL_DECODE_MAX_ITEMS: usize = format::constants::L2_MAX_CANDIDATES;
/// Smallest possible candidate record: a length field plus one f32 score.
pub const LOCAL_DECODE_ITEM_MIN_BYTES: usize = 8;

pub fn encode_local_decode(result: &L2DecodeResult) -> Result<Vec<u8>, WireError> {
    result.validate().map_err(|_| WireError::Header)?;
    encode_v2_l2(
        LOCAL_DECODE_RESULT_KIND,
        LOCAL_DECODE_WIRE_BYTES,
        |writer| {
            write_stamp(writer, &result.request)?;
            writer.digest(&result.model_digest)?;
            writer.u32(result.policy_version)?;
            writer.count(result.candidates.len())?;
            for candidate in &result.candidates {
                writer.string(&candidate.text)?;
                writer.u32(candidate.score.to_bits())?;
            }
            Ok(())
        },
    )
}

pub fn decode_local_decode(bytes: &[u8]) -> Result<L2DecodeResult, WireError> {
    let mut reader = Reader::l2(bytes, LOCAL_DECODE_RESULT_KIND, LOCAL_DECODE_WIRE_BYTES)?;
    let request = read_stamp(&mut reader)?;
    let model_digest = reader.digest()?;
    let policy_version = reader.u32()?;
    let count = reader.count(LOCAL_DECODE_MAX_ITEMS, LOCAL_DECODE_ITEM_MIN_BYTES)?;
    let mut candidates = Vec::with_capacity(count);
    for _ in 0..count {
        let text = reader.string(format::constants::L2_TEXT_BYTES)?;
        let score = f32::from_bits(reader.u32()?);
        candidates.push(L2DecodeCandidate { text, score });
    }
    reader.finish()?;
    let result = L2DecodeResult {
        schema_version: format::constants::AI_CONTRACT_SCHEMA,
        request,
        model_digest,
        policy_version,
        candidates,
    };
    result.validate().map_err(|_| WireError::Header)?;
    Ok(result)
}

/// Decode a native result after the caller has established the pending-local
/// authorization. The native kind and the nested schema/tag are both checked
/// here before any candidate is used.
pub fn decode_local_decode_result(
    result: &LxAiResult,
    payload: &[u8],
) -> Result<L2DecodeResult, WireError> {
    check_layout::<LxAiResult>(result.size, result.version)?;
    if result.kind != LOCAL_DECODE_RESULT_KIND {
        return Err(WireError::Tag);
    }
    if result.status != 0
        || result.error_code != 0
        || result.reserved0 != 0
        || result.reserved1 != 0
    {
        return Err(WireError::Header);
    }
    check_bytes(result.payload, payload, LOCAL_DECODE_WIRE_BYTES)?;
    check_bytes(result.proof, &[], 0)?;
    decode_local_decode(payload)
}
