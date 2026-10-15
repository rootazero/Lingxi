//! 三值物理 status 与三种 Provider output；proof 不来自 Provider。
use super::{WireError, check_bytes, check_layout, decode_result_v2, identity, reader::Reader};
use crate::ai_abi::LxAiResult;
use ai::{MAX_CONTINUATION_BYTES, MAX_REWRITE_BYTES, TRACK_BC_RESULT_BYTES, track_bc::*};

/// 校验 envelope、空 proof 与严格 status/error 组合；registry 匹配留给 runtime。
pub fn decode_track_bc_result(
    result: &LxAiResult,
    payload: &[u8],
) -> Result<TrackBCProviderResult, WireError> {
    check_layout::<LxAiResult>(result.size, result.version)?;
    if result.reserved0 != 0 || result.reserved1 != 0 {
        return Err(WireError::Header);
    }
    check_bytes(result.payload, payload, TRACK_BC_RESULT_BYTES)?;
    check_bytes(result.proof, &[], 0)?;
    if result.kind == super::correction::RANK_WITH_CORRECTIONS_V2 {
        return decode_result_v2(result, payload);
    }
    let status = TrackBCPhysicalStatus::from_wire(result.status).ok_or(WireError::Tag)?;
    let kind = TrackBCKind::from_wire(result.kind).ok_or(WireError::Tag)?;
    let identity = identity(result.identity);
    identity.validate_request(kind)?;
    valid_status(status, result.error_code)?;
    let mut reader = Reader::new(payload)?;
    let (output, payload_error_code) = read_output(&mut reader, status, kind)?;
    reader.finish()?;
    let decoded = TrackBCProviderResult {
        identity,
        status,
        kind,
        error_code: result.error_code,
        payload_error_code,
        flags: 0,
        proof: Vec::new(),
        output,
    };
    decoded.validate()?;
    Ok(decoded)
}

fn valid_status(status: TrackBCPhysicalStatus, error: u64) -> Result<(), WireError> {
    match (status, error) {
        (TrackBCPhysicalStatus::Success, 0)
        | (TrackBCPhysicalStatus::Failure, 1..=5)
        | (TrackBCPhysicalStatus::Cancelled, 6) => Ok(()),
        _ => Err(WireError::Domain(TrackBCError::Result)),
    }
}

fn read_output(
    r: &mut Reader<'_>,
    status: TrackBCPhysicalStatus,
    kind: TrackBCKind,
) -> Result<(Option<TrackBCProviderOutput>, u64), WireError> {
    if status != TrackBCPhysicalStatus::Success {
        return Ok((None, r.u64()?));
    }
    let output = match kind {
        TrackBCKind::Rank => TrackBCProviderOutput::SuccessRank { order: r.ids()? },
        TrackBCKind::Continuation => TrackBCProviderOutput::SuccessContinuation {
            suffix: r.string(MAX_CONTINUATION_BYTES)?,
        },
        TrackBCKind::Rewrite => TrackBCProviderOutput::SuccessRewrite {
            result: r.string(MAX_REWRITE_BYTES)?,
        },
    };
    Ok((Some(output), 0))
}
