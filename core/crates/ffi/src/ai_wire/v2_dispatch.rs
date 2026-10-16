//! V2 双向分派；提供 codec，不提前连接 Scheduler/install 状态流。
use super::*;
use crate::ai_abi::LxAiEvent;
use ai::{TrackBCProviderOutput, TrackBCProviderResult, TrackBEffectV2, TrackBEventV2};

pub fn encode_track_b_event_v2(value: &TrackBEventV2) -> Result<Vec<u8>, WireError> {
    match value {
        TrackBEventV2::ConfigChanged(v) => encode_config_changed_v2(v),
        TrackBEventV2::CandidateChanged(v) => encode_candidate_changed_v2(v),
        TrackBEventV2::OrderInstall(v) => encode_order_install_v2(v),
        TrackBEventV2::SelectCandidate(v) => encode_selection_v2(v),
        TrackBEventV2::DisplayPreview(v) => encode_display_preview_v2(v),
        TrackBEventV2::DisplayFinalize(v) => encode_display_finalize_v2(v),
    }
}
pub fn decode_track_b_event_v2(
    event: &LxAiEvent,
    bytes: &[u8],
) -> Result<TrackBEventV2, WireError> {
    super::check_layout::<LxAiEvent>(event.size, event.version)?;
    super::check_bytes(event.payload, bytes, ai::TRACK_BC_INPUT_BYTES)?;
    super::identity(event.identity).validate()?;
    if event.flags != 0 || event.reserved0 != 0 || event.reserved1 != 0 {
        return Err(WireError::Header);
    }
    Ok(match event.kind {
        CONFIG_CHANGED_V2 => TrackBEventV2::ConfigChanged(decode_config_changed_v2(bytes)?),
        CANDIDATE_CHANGED_V2 => {
            TrackBEventV2::CandidateChanged(decode_candidate_changed_v2(bytes)?)
        }
        ORDER_INSTALL_V2 => TrackBEventV2::OrderInstall(decode_order_install_v2(bytes)?),
        SELECT_CANDIDATE_V2 => {
            TrackBEventV2::SelectCandidate(decode_selection_event(event, bytes)?)
        }
        DISPLAY_PREVIEW_V2 => TrackBEventV2::DisplayPreview(decode_display_preview_v2(bytes)?),
        DISPLAY_FINALIZE_V2 => TrackBEventV2::DisplayFinalize(decode_display_finalize_v2(bytes)?),
        _ => return Err(WireError::Tag),
    })
}
pub fn encode_track_b_effect_v2(value: &TrackBEffectV2) -> Result<Vec<u8>, WireError> {
    match value {
        TrackBEffectV2::RankRequest(v) => encode_rank_request_v2(v),
        TrackBEffectV2::RankPrepared(v) => encode_rank_prepared_v2(v),
        TrackBEffectV2::RankInstalled(v) => encode_rank_installed_v2(v),
        TrackBEffectV2::ContinuationRequest(v) => encode_continuation_request_v2(v),
        TrackBEffectV2::DisplayPreviewReady(v) => encode_display_preview_ready_v2(v),
    }
}
pub fn decode_track_b_effect_v2(kind: u32, bytes: &[u8]) -> Result<TrackBEffectV2, WireError> {
    Ok(match kind {
        RANK_REQUEST_V2 => TrackBEffectV2::RankRequest(decode_rank_request_v2(bytes)?),
        RANK_PREPARED_V2 => TrackBEffectV2::RankPrepared(decode_rank_prepared_v2(bytes)?),
        RANK_INSTALLED_V2 => TrackBEffectV2::RankInstalled(decode_rank_installed_v2(bytes)?),
        CONTINUATION_REQUEST_V2 => {
            TrackBEffectV2::ContinuationRequest(decode_continuation_request_v2(bytes)?)
        }
        DISPLAY_PREVIEW_READY_V2 => {
            TrackBEffectV2::DisplayPreviewReady(decode_display_preview_ready_v2(bytes)?)
        }
        _ => return Err(WireError::Tag),
    })
}
pub fn encode_result_v2(value: &TrackBCProviderResult) -> Result<Vec<u8>, WireError> {
    value.validate()?;
    if value.kind != ai::TrackBCKind::Rank {
        return Err(WireError::Tag);
    }
    match &value.output {
        Some(TrackBCProviderOutput::SuccessRankWithCorrections(v)) => {
            encode_rank_with_corrections(v)
        }
        None => {
            super::writer::encode_v2(ai::TRACK_BC_RESULT_BYTES, RANK_WITH_CORRECTIONS_V2, |w| {
                w.u64(value.error_code)
            })
        }
        _ => Err(WireError::Tag),
    }
}
