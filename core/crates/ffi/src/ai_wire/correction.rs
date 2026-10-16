//! schema2 的顶层记录；旧 schema1 codec 留在 event/result/effect。
use super::{
    WireError, identity,
    reader::Reader,
    writer::{Writer, encode_v2},
};
use crate::ai_abi::{LxAiEvent, LxAiResult};
use ai::{
    CandidateChangedV2, ContinuationRequestV2, DisplayFinalizeV2, DisplayPreviewCandidateV2,
    DisplayPreviewReadyV2, DisplayPreviewV2, L2ConfigV2, OrderInstallV2, RankInstalledV2,
    RankPreparedV2, RankRequestV2, RankWithCorrections, SelectionRecordV2, TrackBCError,
    TrackBCIdentity, TrackBCKind, TrackBCPhysicalStatus, TrackBCProviderOutput,
    TrackBCProviderResult,
};

pub const CONFIG_CHANGED_V2: u32 = 21;
pub const CANDIDATE_CHANGED_V2: u32 = 22;
pub const ORDER_INSTALL_V2: u32 = 23;
pub const SELECT_CANDIDATE_V2: u32 = 24;
pub const DISPLAY_PREVIEW_V2: u32 = 25;
pub const DISPLAY_FINALIZE_V2: u32 = 26;
pub const RANK_REQUEST_V2: u32 = 16;
pub const RANK_PREPARED_V2: u32 = 17;
pub const RANK_INSTALLED_V2: u32 = 18;
pub const CONTINUATION_REQUEST_V2: u32 = 19;
pub const DISPLAY_PREVIEW_READY_V2: u32 = 20;
pub const RANK_WITH_CORRECTIONS_V2: u32 = 4;

pub fn encode_display_preview_v2(value: &DisplayPreviewV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_INPUT_BYTES, DISPLAY_PREVIEW_V2, |w| {
        w.u32(u32::from(value.include_corrections))?;
        write_order_install_body(w, &value.install)
    })
}
pub fn decode_display_preview_v2(bytes: &[u8]) -> Result<DisplayPreviewV2, WireError> {
    let mut r = Reader::v2(bytes, DISPLAY_PREVIEW_V2, ai::TRACK_BC_INPUT_BYTES)?;
    let value = DisplayPreviewV2 {
        include_corrections: r.bool_v2()?,
        install: read_order_install_body(&mut r)?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_display_finalize_v2(value: &DisplayFinalizeV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_INPUT_BYTES, DISPLAY_FINALIZE_V2, |w| {
        w.u64(value.preview_revision)?;
        w.u64(value.prepared_request_id)?;
        w.u64(value.prepared_publication_revision)?;
        w.u64(value.geometry_revision)?;
        w.u32(value.first_page_count)
    })
}
pub fn decode_display_finalize_v2(bytes: &[u8]) -> Result<DisplayFinalizeV2, WireError> {
    let mut r = Reader::v2(bytes, DISPLAY_FINALIZE_V2, ai::TRACK_BC_INPUT_BYTES)?;
    let value = DisplayFinalizeV2 {
        preview_revision: r.u64()?,
        prepared_request_id: r.u64()?,
        prepared_publication_revision: r.u64()?,
        geometry_revision: r.u64()?,
        first_page_count: r.u32()?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}

fn write_order_install_body(w: &mut Writer, value: &OrderInstallV2) -> Result<(), WireError> {
    w.u64(value.prepared_request_id)?;
    w.u64(value.prepared_publication_revision)?;
    w.u64(value.geometry_revision)?;
    w.u32(value.first_page_count)?;
    w.order(&value.prepared.order)?;
    w.proposals_v2(&value.prepared.corrections)
}
fn read_order_install_body(r: &mut Reader<'_>) -> Result<OrderInstallV2, WireError> {
    Ok(OrderInstallV2 {
        prepared_request_id: r.u64()?,
        prepared_publication_revision: r.u64()?,
        geometry_revision: r.u64()?,
        first_page_count: r.u32()?,
        prepared: RankPreparedV2 {
            order: r.order()?,
            corrections: r.proposals_v2()?,
        },
    })
}

pub fn encode_display_preview_ready_v2(
    value: &DisplayPreviewReadyV2,
) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_EFFECT_BYTES, DISPLAY_PREVIEW_READY_V2, |w| {
        w.u64(value.preview_revision)?;
        w.u64(value.prepared_request_id)?;
        w.u64(value.prepared_publication_revision)?;
        w.u64(value.display_revision)?;
        w.u64(value.geometry_revision)?;
        w.u32(value.first_page_count)?;
        w.u32(value.tail_slots)?;
        w.u32(u32::from(value.include_corrections))?;
        w.count(value.candidates.len())?;
        for c in &value.candidates {
            w.u64(c.stable_id)?;
            w.u32(c.source.wire_value())?;
            w.string(&c.text)?;
        }
        Ok(())
    })
}
pub fn decode_display_preview_ready_v2(bytes: &[u8]) -> Result<DisplayPreviewReadyV2, WireError> {
    let mut r = Reader::v2(bytes, DISPLAY_PREVIEW_READY_V2, ai::TRACK_BC_EFFECT_BYTES)?;
    let preview_revision = r.u64()?;
    let prepared_request_id = r.u64()?;
    let prepared_publication_revision = r.u64()?;
    let display_revision = r.u64()?;
    let geometry_revision = r.u64()?;
    let first_page_count = r.u32()?;
    let tail_slots = r.u32()?;
    let include_corrections = r.bool_v2()?;
    let count = r.count(514, 20)?;
    let mut candidates = Vec::with_capacity(count);
    for _ in 0..count {
        candidates.push(DisplayPreviewCandidateV2 {
            stable_id: r.u64()?,
            source: r.enumeration(ai::DisplaySource::from_wire)?,
            text: r.string(1024)?,
        });
    }
    let value = DisplayPreviewReadyV2 {
        preview_revision,
        prepared_request_id,
        prepared_publication_revision,
        display_revision,
        geometry_revision,
        first_page_count,
        tail_slots,
        include_corrections,
        candidates,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}

pub fn encode_config_changed_v2(value: &L2ConfigV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_INPUT_BYTES, CONFIG_CHANGED_V2, |w| {
        w.config_v2(value)
    })
}
pub fn decode_config_changed_v2(bytes: &[u8]) -> Result<L2ConfigV2, WireError> {
    let mut r = Reader::v2(bytes, CONFIG_CHANGED_V2, ai::TRACK_BC_INPUT_BYTES)?;
    let value = r.config_v2()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_rank_request_v2(value: &RankRequestV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_EFFECT_BYTES, RANK_REQUEST_V2, |w| {
        w.snapshot(&value.request.snapshot)?;
        w.context(&value.request.context)?;
        w.request_config_v2(&value.config)?;
        w.optional_v2(&value.witness, Writer::witness_v2)
    })
}
pub fn decode_rank_request_v2(bytes: &[u8]) -> Result<RankRequestV2, WireError> {
    let mut r = Reader::v2(bytes, RANK_REQUEST_V2, ai::TRACK_BC_EFFECT_BYTES)?;
    let value = RankRequestV2 {
        request: ai::RankProviderRequest {
            snapshot: r.snapshot()?,
            context: r.context()?,
        },
        config: r.request_config_v2()?,
        witness: r.optional_v2(Reader::witness_v2)?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_continuation_request_v2(value: &ContinuationRequestV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_EFFECT_BYTES, CONTINUATION_REQUEST_V2, |w| {
        w.anchor(&value.request.anchor)?;
        w.context(&value.request.context)?;
        w.request_config_v2(&value.config)
    })
}
pub fn decode_continuation_request_v2(bytes: &[u8]) -> Result<ContinuationRequestV2, WireError> {
    let mut r = Reader::v2(bytes, CONTINUATION_REQUEST_V2, ai::TRACK_BC_EFFECT_BYTES)?;
    let value = ContinuationRequestV2 {
        request: ai::ContinuationProviderRequest {
            anchor: r.anchor()?,
            context: r.context()?,
        },
        config: r.request_config_v2()?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_rank_prepared_v2(value: &RankPreparedV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_EFFECT_BYTES, RANK_PREPARED_V2, |w| {
        w.order(&value.order)?;
        w.proposals_v2(&value.corrections)
    })
}
pub fn decode_rank_prepared_v2(bytes: &[u8]) -> Result<RankPreparedV2, WireError> {
    let mut r = Reader::v2(bytes, RANK_PREPARED_V2, ai::TRACK_BC_EFFECT_BYTES)?;
    let value = RankPreparedV2 {
        order: r.order()?,
        corrections: r.proposals_v2()?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_rank_installed_v2(value: &RankInstalledV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_EFFECT_BYTES, RANK_INSTALLED_V2, |w| {
        w.receipt(&value.receipt)?;
        w.display_order_v2(&value.order)
    })
}
pub fn decode_rank_installed_v2(bytes: &[u8]) -> Result<RankInstalledV2, WireError> {
    let mut r = Reader::v2(bytes, RANK_INSTALLED_V2, ai::TRACK_BC_EFFECT_BYTES)?;
    let value = RankInstalledV2 {
        receipt: r.receipt()?,
        order: r.display_order_v2()?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}

pub fn encode_candidate_changed_v2(value: &CandidateChangedV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_INPUT_BYTES, CANDIDATE_CHANGED_V2, |w| {
        w.change(&value.change)?;
        w.optional_v2(&value.witness, Writer::witness_v2)
    })
}
pub fn decode_candidate_changed_v2(bytes: &[u8]) -> Result<CandidateChangedV2, WireError> {
    let mut r = Reader::v2(bytes, CANDIDATE_CHANGED_V2, ai::TRACK_BC_INPUT_BYTES)?;
    let value = CandidateChangedV2 {
        change: r.change()?,
        witness: r.optional_v2(Reader::witness_v2)?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_order_install_v2(value: &OrderInstallV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_INPUT_BYTES, ORDER_INSTALL_V2, |w| {
        w.u64(value.prepared_request_id)?;
        w.u64(value.prepared_publication_revision)?;
        w.u64(value.geometry_revision)?;
        w.u32(value.first_page_count)?;
        w.order(&value.prepared.order)?;
        w.proposals_v2(&value.prepared.corrections)
    })
}
pub fn decode_order_install_v2(bytes: &[u8]) -> Result<OrderInstallV2, WireError> {
    let mut r = Reader::v2(bytes, ORDER_INSTALL_V2, ai::TRACK_BC_INPUT_BYTES)?;
    let value = OrderInstallV2 {
        prepared_request_id: r.u64()?,
        prepared_publication_revision: r.u64()?,
        geometry_revision: r.u64()?,
        first_page_count: r.u32()?,
        prepared: RankPreparedV2 {
            order: r.order()?,
            corrections: r.proposals_v2()?,
        },
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}

pub fn encode_rank_with_corrections(value: &RankWithCorrections) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_RESULT_BYTES, RANK_WITH_CORRECTIONS_V2, |w| {
        match &value.rank {
            Some(ids) => {
                w.u32(1)?;
                w.count(ids.len())?;
                for id in ids {
                    w.u64(*id)?;
                }
            }
            None => w.u32(0)?,
        }
        w.proposals_v2(&value.corrections)
    })
}
pub fn decode_rank_with_corrections(bytes: &[u8]) -> Result<RankWithCorrections, WireError> {
    let mut r = Reader::v2(bytes, RANK_WITH_CORRECTIONS_V2, ai::TRACK_BC_RESULT_BYTES)?;
    let rank = match r.u32()? {
        0 => None,
        1 => {
            let n = r.count(512, 8)?;
            let mut ids = Vec::with_capacity(n);
            for _ in 0..n {
                ids.push(r.u64()?);
            }
            Some(ids)
        }
        _ => return Err(WireError::Tag),
    };
    let corrections = r.proposals_v2()?;
    let value = RankWithCorrections { rank, corrections };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn encode_selection_v2(value: &SelectionRecordV2) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    encode_v2(ai::TRACK_BC_INPUT_BYTES, SELECT_CANDIDATE_V2, |w| {
        w.u64(value.display_revision)?;
        w.u64(value.geometry_revision)?;
        w.u64(value.stable_id)
    })
}
pub fn decode_selection_v2(
    identity: TrackBCIdentity,
    bytes: &[u8],
) -> Result<SelectionRecordV2, WireError> {
    let mut r = Reader::v2(bytes, SELECT_CANDIDATE_V2, ai::TRACK_BC_INPUT_BYTES)?;
    let value = SelectionRecordV2 {
        identity,
        display_revision: r.u64()?,
        geometry_revision: r.u64()?,
        stable_id: r.u64()?,
    };
    value.validate()?;
    r.finish()?;
    Ok(value)
}
pub fn decode_selection_event(
    event: &LxAiEvent,
    payload: &[u8],
) -> Result<SelectionRecordV2, WireError> {
    super::check_layout::<LxAiEvent>(event.size, event.version)?;
    super::check_bytes(event.payload, payload, ai::TRACK_BC_INPUT_BYTES)?;
    if event.flags != 0 || event.reserved0 != 0 || event.reserved1 != 0 {
        return Err(WireError::Header);
    }
    if event.kind != SELECT_CANDIDATE_V2 {
        return Err(WireError::Tag);
    }
    decode_selection_v2(identity(event.identity), payload)
}
pub fn decode_result_v2(
    result: &LxAiResult,
    payload: &[u8],
) -> Result<TrackBCProviderResult, WireError> {
    super::check_layout::<LxAiResult>(result.size, result.version)?;
    super::check_bytes(result.payload, payload, ai::TRACK_BC_RESULT_BYTES)?;
    super::check_bytes(result.proof, &[], 0)?;
    if result.version != 1
        || result.kind != RANK_WITH_CORRECTIONS_V2
        || result.reserved0 != 0
        || result.reserved1 != 0
    {
        return Err(WireError::Header);
    }
    let status = TrackBCPhysicalStatus::from_wire(result.status).ok_or(WireError::Tag)?;
    let (output, error) = result_body_v2(status, result.error_code, payload)?;
    let decoded = TrackBCProviderResult {
        identity: identity(result.identity),
        status,
        kind: TrackBCKind::Rank,
        error_code: error,
        payload_error_code: error,
        flags: 0,
        proof: Vec::new(),
        output,
    };
    decoded.validate()?;
    Ok(decoded)
}
fn result_body_v2(
    status: TrackBCPhysicalStatus,
    native_error: u64,
    payload: &[u8],
) -> Result<(Option<TrackBCProviderOutput>, u64), WireError> {
    if status == TrackBCPhysicalStatus::Success {
        if native_error != 0 {
            return Err(WireError::Domain(TrackBCError::Result));
        }
        return Ok((
            Some(TrackBCProviderOutput::SuccessRankWithCorrections(
                decode_rank_with_corrections(payload)?,
            )),
            0,
        ));
    }
    let mut r = Reader::v2(payload, RANK_WITH_CORRECTIONS_V2, ai::TRACK_BC_RESULT_BYTES)?;
    let error = r.u64()?;
    r.finish()?;
    if (status == TrackBCPhysicalStatus::Failure && !(1..=5).contains(&error))
        || (status == TrackBCPhysicalStatus::Cancelled && error != 6)
        || native_error != error
    {
        return Err(WireError::Domain(TrackBCError::Result));
    }
    Ok((None, error))
}
