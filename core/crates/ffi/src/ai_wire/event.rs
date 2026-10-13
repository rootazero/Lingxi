//! Native event 校验与 20 个明确 tag 的映射。
use super::{WireError, check_bytes, check_layout, identity, reader::Reader};
use crate::ai_abi::LxAiEvent;
use ai::{MAX_CONTINUATION_BYTES, MAX_REWRITE_BYTES, TRACK_BC_INPUT_BYTES, track_bc::*};

/// 校验 native header 与独立可读 payload slice，再解码；不解引用 raw pointer。
pub fn decode_track_bc_event(event: &LxAiEvent, payload: &[u8]) -> Result<TrackBCEvent, WireError> {
    check_layout::<LxAiEvent>(event.size, event.version)?;
    if event.flags != 0 || event.reserved0 != 0 || event.reserved1 != 0 {
        return Err(WireError::Header);
    }
    check_bytes(event.payload, payload, TRACK_BC_INPUT_BYTES)?;
    let identity = identity(event.identity);
    identity.validate()?;
    let mut reader = Reader::new(payload)?;
    let payload = read_event(&mut reader, event.kind)?;
    reader.finish()?;
    let decoded = TrackBCEvent {
        identity,
        now_ms: event.now_ms,
        flags: event.flags,
        payload,
    };
    decoded.validate()?;
    Ok(decoded)
}

fn read_event(r: &mut Reader<'_>, tag: u32) -> Result<TrackBCEventPayload, WireError> {
    match tag {
        1..=4 => input(r, tag),
        5..=8 => state(r, tag),
        9..=13 => lifecycle(r, tag),
        14..=16 => rewrite(r, tag),
        17..=20 => publication(r, tag),
        _ => Err(WireError::Tag),
    }
}

fn input(r: &mut Reader<'_>, tag: u32) -> Result<TrackBCEventPayload, WireError> {
    use TrackBCEventPayload::*;
    Ok(match tag {
        1 => KeyInput {
            key: r.enumeration(KeyMutationKind::from_wire)?,
            metadata_generation: r.u64()?,
        },
        2 => Delete { count: r.u32()? },
        3 => L1Commit {
            kind: r.enumeration(CommitKind::from_wire)?,
            outcome: r.enumeration(CommitOutcome::from_wire)?,
            segment_id: r.u64()?,
            proof: r.optional(Reader::proof)?,
        },
        4 => UserNavigate {
            display_index: r.u32()?,
            stable_id: r.optional(Reader::u64)?,
            navigation_kind: r.enumeration(NavKind::from_wire)?,
        },
        _ => return Err(WireError::Tag),
    })
}

fn state(r: &mut Reader<'_>, tag: u32) -> Result<TrackBCEventPayload, WireError> {
    use TrackBCEventPayload::*;
    Ok(match tag {
        5 => CandidateChanged(r.change()?),
        6 => ContextChanged {
            context_revision: r.u64()?,
            context: r.context()?,
        },
        7 => Timer {
            timer_kind: r.enumeration(TimerKind::from_wire)?,
            deadline_ms: r.u64()?,
            timer_token: r.u64()?,
        },
        8 => OrderInstall {
            order: r.order()?,
            prepared_request_id: r.u64()?,
            prepared_publication_revision: r.u64()?,
        },
        _ => return Err(WireError::Tag),
    })
}

fn lifecycle(r: &mut Reader<'_>, tag: u32) -> Result<TrackBCEventPayload, WireError> {
    use TrackBCEventPayload::*;
    Ok(match tag {
        9 => Activate {
            activation_token: r.u64()?,
            client_token: r.u64()?,
            session_id: r.u64()?,
        },
        10 => Deactivate {
            activation_token: r.u64()?,
            reason: r.enumeration(Reason::from_wire)?,
        },
        11 => SecureChanged {
            secure: r.boolean()?,
        },
        12 => ConfigChanged {
            config_revision: r.u64()?,
            provider_capability_revision: r.u64()?,
            local_enabled: r.boolean()?,
            continuation_enabled: r.boolean()?,
            cloud_policy: r.enumeration(CloudPolicy::from_wire)?,
        },
        13 => Cancel {
            request_id: r.u64()?,
            cancel_kind: r.enumeration(CancelKind::from_wire)?,
        },
        _ => return Err(WireError::Tag),
    })
}

fn rewrite(r: &mut Reader<'_>, tag: u32) -> Result<TrackBCEventPayload, WireError> {
    use TrackBCEventPayload::*;
    Ok(match tag {
        14 => RewritePreview {
            target: r.target()?,
        },
        15 => RewriteConfirm {
            transaction_id: r.u64()?,
            confirm_nonce: r.u64()?,
            confirmed_redacted: r.string(MAX_REWRITE_BYTES)?,
            config_revision: r.u64()?,
        },
        16 => RewriteApply {
            transaction_id: r.u64()?,
            apply_nonce: r.u64()?,
            result_revision: r.u64()?,
            intent: r.enumeration(OrderIntent::from_wire)?,
        },
        _ => return Err(WireError::Tag),
    })
}

fn publication(r: &mut Reader<'_>, tag: u32) -> Result<TrackBCEventPayload, WireError> {
    use TrackBCEventPayload::*;
    Ok(match tag {
        17 => ContinuationAccept {
            continuation_nonce: r.u64()?,
            anchor: r.anchor()?,
            suffix: r.string(MAX_CONTINUATION_BYTES)?,
        },
        18 => ContinuationDismiss {
            continuation_nonce: r.u64()?,
        },
        19 => Reset {
            reason: r.enumeration(Reason::from_wire)?,
        },
        20 => OrderPublished {
            prepared_request_id: r.u64()?,
            publication_revision: r.u64()?,
            frame_generation: r.u64()?,
            geometry_revision: r.u64()?,
        },
        _ => return Err(WireError::Tag),
    })
}
