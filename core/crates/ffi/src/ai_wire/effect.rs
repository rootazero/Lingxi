//! Effect tag 与 native arg0/arg1 由 T1 给出；此处仅编码 payload。
use super::{
    WireError,
    writer::{Writer, encode},
};
use ai::{TRACK_BC_EFFECT_BYTES, TRACK_BC_INPUT_BYTES, track_bc::*};

pub fn encode_track_bc_effect(effect: &TrackBCEffect) -> Result<Vec<u8>, WireError> {
    effect.validate()?;
    encode(TRACK_BC_EFFECT_BYTES, |writer| {
        write_effect(writer, &effect.payload)
    })
}

pub fn encode_candidate_changed(change: &CandidateChangedRecord) -> Result<Vec<u8>, WireError> {
    change.validate()?;
    encode(TRACK_BC_INPUT_BYTES, |writer| writer.change(change))
}

fn write_effect(w: &mut Writer, value: &TrackBCEffectPayload) -> Result<(), WireError> {
    match value.wire_tag() {
        1..=4 => rank(w, value),
        5..=11 => prediction(w, value),
        12..=15 => rewrite(w, value),
        _ => Err(WireError::Tag),
    }
}

fn rank(w: &mut Writer, value: &TrackBCEffectPayload) -> Result<(), WireError> {
    use TrackBCEffectPayload::*;
    match value {
        RankWake { timer_token, .. } => w.u64(*timer_token),
        RankRequest { request, .. } => {
            w.snapshot(&request.snapshot)?;
            w.context(&request.context)
        }
        RankPrepared { order, .. } => w.order(order),
        RankInstalled { receipt, .. } => w.receipt(receipt),
        _ => Err(WireError::Tag),
    }
}

fn prediction(w: &mut Writer, value: &TrackBCEffectPayload) -> Result<(), WireError> {
    use TrackBCEffectPayload::*;
    match value {
        ContinuationRequest { request, .. } => {
            w.anchor(&request.anchor)?;
            w.context(&request.context)
        }
        ContinuationReady { continuation, .. } => w.continuation(continuation),
        HideContinuation { .. } => Ok(()),
        CancelRequest { cancel, .. } => w.u32(cancel.reason.wire_value()),
        LocalBusy { busy, .. } => w.u32(busy.reason.wire_value()),
        LocalUnavailable { unavailable, .. } => w.u32(unavailable.reason.wire_value()),
        StaleDropped { stale, .. } => w.u32(stale.reason.wire_value()),
        _ => Err(WireError::Tag),
    }
}

fn rewrite(w: &mut Writer, value: &TrackBCEffectPayload) -> Result<(), WireError> {
    use TrackBCEffectPayload::*;
    match value {
        RewritePreview { target, .. } => w.target(target),
        RewriteResult { preview, .. } => w.preview(preview),
        ApplyDecision { payload, .. } => w.decision(payload),
        RewriteRequest { send, .. } => w.send(send),
        _ => Err(WireError::Tag),
    }
}
