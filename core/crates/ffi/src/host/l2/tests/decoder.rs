//! Local pinyin decode admission: only engine-proven readings publish, and a
//! stale generation publishes nothing.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use super::*;
use crate::ai_abi::{LxAiResult, lx_host_ai_deliver};
use crate::ai_wire::local_decode::{LOCAL_DECODE_RESULT_KIND, encode_local_decode};
use ai::l2_contract::{L2DecodeCandidate, L2DecodeResult};
use core::{mem::size_of, ptr};

/// A whole-sentence candidate whose reading the engine can prove for `hao`.
const PROVEN_WORD: &str = "浩";
/// A structurally valid candidate whose reading does not match the input.
const WRONG_READING_WORD: &str = "是";

fn decode_result(stamp: &L2RequestStamp, candidates: &[(&str, f32)]) -> L2DecodeResult {
    L2DecodeResult {
        schema_version: L2DecodeResult::SCHEMA_VERSION,
        request: stamp.clone(),
        model_digest: crate::host::local_decode::LOCAL_DECODE_MODEL_DIGEST,
        policy_version: 1,
        candidates: candidates
            .iter()
            .map(|(text, score)| L2DecodeCandidate {
                text: (*text).into(),
                score: *score,
            })
            .collect(),
    }
}

fn deliver_decode(
    host: &Host,
    result: &L2DecodeResult,
    now_ms: u64,
) -> (LxStatus, *const LxAiBatch) {
    deliver_decode_with_identity(host, result, now_ms, |_| {})
}

fn deliver_decode_with_identity(
    host: &Host,
    result: &L2DecodeResult,
    now_ms: u64,
    change: impl FnOnce(&mut crate::ai_abi::LxAiIdentity),
) -> (LxStatus, *const LxAiBatch) {
    let payload = encode_local_decode(result).unwrap();
    let mut identity = host.inner().ai.last_identity();
    identity.generation = result.request.generation;
    identity.request_id = result.request.request_id;
    change(&mut identity);
    let native = LxAiResult {
        size: size_of::<LxAiResult>() as u32,
        version: 1,
        identity,
        status: 0,
        kind: LOCAL_DECODE_RESULT_KIND,
        error_code: 0,
        payload: bytes(&payload),
        proof: bytes(&[]),
        reserved0: 0,
        reserved1: 0,
    };
    let mut batch = ptr::null();
    let status = unsafe { lx_host_ai_deliver(host.0, &native, now_ms, &mut batch) };
    (status, batch)
}

/// The supplements one delivery published. A refused delivery publishes none.
fn published_supplements(batch: *const LxAiBatch) -> Vec<String> {
    if batch.is_null() {
        return Vec::new();
    }
    let batch = unsafe { &*batch };
    if batch.effect_count == 0 {
        return Vec::new();
    }
    let effect = unsafe { &*batch.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    if effect.kind != crate::ai_wire::l2_overlay::L2_OVERLAY_KIND {
        return Vec::new();
    }
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    view.result
        .replacement_candidates
        .iter()
        .map(|candidate| candidate.text.clone())
        .collect()
}

#[test]
fn decoder_rejects_stale_and_wrong_reading() {
    let host = Host::new();
    let stamp = host.prepare();
    let l1_len = host.inner().l2_snapshot().unwrap().candidates().len();

    // A wrong reading never reaches the candidate list, the proven one does.
    let result = decode_result(&stamp, &[(WRONG_READING_WORD, 0.9), (PROVEN_WORD, 0.4)]);
    let (status, batch) = deliver_decode(&host, &result, 110);
    assert_eq!(status, LxStatus::Ok);
    assert_eq!(
        published_supplements(batch),
        vec![PROVEN_WORD.to_owned()],
        "a candidate without a local reading proof must not publish"
    );

    // The decode only supplements: the L1 prefix stays and no slot is claimed.
    let batch_ref = unsafe { &*batch };
    let effect = unsafe { &*batch_ref.effects.ptr.cast::<crate::ai_abi::LxAiEffect>() };
    let payload =
        unsafe { core::slice::from_raw_parts(effect.payload.ptr, effect.payload.len as usize) };
    let view = crate::ai_wire::l2_overlay::decode_l2_overlay(payload).unwrap();
    assert_eq!(view.l1_prefix, (0..l1_len as u32).collect::<Vec<_>>());
    assert!(view.displaced_l1.is_empty());
    assert!(view.result.decision.is_none(), "no promotion claim");

    // An edit retires the pending request: the same decode publishes nothing.
    host.inner()
        .handle_key(engine::KeyEvent::Char(b'a'), false)
        .unwrap();
    let (status, batch) = deliver_decode(&host, &result, 120);
    assert_eq!(status, LxStatus::StaleResult);
    let published_after_edit = published_supplements(batch).len();
    assert_eq!(published_after_edit, 0);
}

#[test]
fn decoder_rejects_foreign_identity_before_consuming_the_request() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = decode_result(&stamp, &[(PROVEN_WORD, 0.5)]);
    let (status, batch) =
        deliver_decode_with_identity(&host, &result, 110, |id| id.client_token += 1);
    assert_eq!(status, LxStatus::StaleResult);
    assert!(batch.is_null());
    assert_eq!(deliver_decode(&host, &result, 111).0, LxStatus::Ok);
    assert_eq!(deliver_decode(&host, &result, 112).0, LxStatus::StaleResult);
}

#[test]
fn decoder_rejects_unapproved_weights_and_changed_prefix() {
    let host = Host::new();
    let stamp = host.prepare();
    let mut result = decode_result(&stamp, &[(PROVEN_WORD, 0.5)]);
    result.request.selected_prefix_digest[0] ^= 1;
    assert_eq!(deliver_decode(&host, &result, 110).0, LxStatus::StaleResult);
    result.request = stamp;
    result.model_digest[0] ^= 1;
    assert_eq!(
        deliver_decode(&host, &result, 111).0,
        LxStatus::InvalidArgument
    );
}

#[test]
fn decoder_rejects_cloud_dispatch() {
    let host = Host::new();
    let mut envelope = host.envelope();
    envelope.privacy = crate::ai_wire::l2_codec::PRIVACY_CLOUD;
    let input = host.inner().bind_l2_dispatch(envelope).unwrap();
    host.inner().record_l2_request(&input, 650);
    let generation = host.inner().generation;
    host.inner().set_first_row_count(generation, 2).unwrap();
    let result = decode_result(input.request(), &[(PROVEN_WORD, 0.5)]);
    assert_eq!(deliver_decode(&host, &result, 110).0, LxStatus::StaleResult);
}

#[test]
fn decoder_unproven_text_does_not_replay_dispatch() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = decode_result(&stamp, &[("龘", 0.5)]);
    let (status, batch) = deliver_decode(&host, &result, 110);
    assert_eq!(status, LxStatus::Ok);
    assert!(!batch.is_null());
    // SAFETY: successful delivery returns a live batch until the next host operation.
    assert_eq!(unsafe { (*batch).effect_count }, 1);
    assert!(published_supplements(batch).is_empty());
    assert!(host.inner().l2_input.is_none());
    assert!(host.inner().overlay_token_ids().is_empty());
}

#[test]
fn decoder_rejects_cancelled_or_expired_slot() {
    let host = Host::new();
    let stamp = host.prepare();
    let result = decode_result(&stamp, &[(PROVEN_WORD, 0.5)]);
    let deadline = host.inner().l2_input.as_ref().unwrap().deadline_ms;
    assert_eq!(
        deliver_decode(&host, &result, deadline).0,
        LxStatus::StaleResult
    );
    let _ = host.inner().ai.runtime.cancel_l2();
    assert_eq!(deliver_decode(&host, &result, 110).0, LxStatus::StaleResult);
}
