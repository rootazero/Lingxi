//! 通过真实 C 入口与真实 Engine token 验证可信目标；不引入公开信任入口。
#![allow(clippy::unwrap_used, clippy::expect_used)]
use super::*;
mod mixed_input;
mod selection_intent_tests;
mod versioned;
use crate::abi::{LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxHostConfig};
use crate::ai_abi::{LxAiEvent, LxAiIdentity, lx_host_select_candidate_v2};
use crate::host::{LxHost, lx_host_create, lx_host_destroy};
use ai::{KeyboardCorrectionProposal, KeyboardEditV2};
use engine::testkit::{CORRECTION_TSV, FakeLearner, LearnLog, correction_engine};

fn bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}
pub(super) fn setup() -> (*mut LxHost, LearnLog) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("correction.tsv");
    std::fs::write(&path, CORRECTION_TSV).unwrap();
    let cfg = LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: bytes(path.to_str().unwrap()),
        learn_dir: bytes(""),
        page_size: 9,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: bytes(""),
        emoji_path: bytes(""),
        english_candidates_enabled: 1,
        emoji_candidates_enabled: 1,
    };
    let mut host = core::ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    let learner = FakeLearner::default();
    let log = learner.log.clone();
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner.engine = correction_engine("quanpin").with_learner(Box::new(learner));
    for key in b"nihap" {
        inner
            .handle_key(engine::KeyEvent::Char(*key), false)
            .unwrap();
    }
    (host, log)
}
fn identity(inner: &LxHostInner) -> LxAiIdentity {
    LxAiIdentity {
        session_id: 1,
        generation: 1,
        request_id: 1,
        cohort_id: 1,
        client_token: 1,
        activation_token: 1,
        input_epoch: 1,
        composition_revision: 1,
        context_revision: 1,
        candidate_revision: inner.ai.candidate_revision().unwrap(),
        publication_revision: 7,
        anchor_revision: 1,
        frame_generation: inner.generation,
        transaction_id: 0,
        apply_nonce: 0,
    }
}
fn event(identity: LxAiIdentity, payload: &[u8]) -> LxAiEvent {
    LxAiEvent {
        size: size_of::<LxAiEvent>() as u32,
        version: 1,
        identity,
        kind: 24,
        flags: 0,
        now_ms: 0,
        payload: LxBytes {
            ptr: payload.as_ptr(),
            len: payload.len() as u32,
            _pad: 0,
        },
        reserved0: 0,
        reserved1: 0,
    }
}
fn wire() -> Vec<u8> {
    [
        2u32.to_le_bytes().as_slice(),
        24u32.to_le_bytes().as_slice(),
        7u64.to_le_bytes().as_slice(),
        9u64.to_le_bytes().as_slice(),
        1001u64.to_le_bytes().as_slice(),
    ]
    .concat()
}
pub(super) fn proposal() -> KeyboardCorrectionProposal {
    KeyboardCorrectionProposal {
        original_keys: b"nihap".to_vec(),
        corrected_keys: b"nihao".to_vec(),
        text: "你好".into(),
        syllables: vec![
            engine::syllable_id("ni").unwrap(),
            engine::syllable_id("hao").unwrap(),
        ],
        edits: vec![KeyboardEditV2 {
            at: 4,
            from: Some(u32::from(b'p')),
            to: Some(u32::from(b'o')),
        }],
        confidence_bps: 9000,
    }
}
fn install(host: *mut LxHost, correction: bool) -> (LxAiIdentity, Vec<u8>) {
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let id = identity(inner);
    inner.ai.set_last_identity(id);
    let payload = wire();
    let selection = crate::ai_wire::decode_selection_event(&event(id, &payload), &payload).unwrap();
    let target = if correction {
        let prepared = inner.prepare_keyboard_correction(&proposal()).unwrap();
        let token = inner.engine.install_corrections(vec![prepared]).unwrap()[0];
        assert_ne!(token.id(), selection.stable_id);
        TrustedTargetKind::Correction(token)
    } else {
        TrustedTargetKind::L1(0)
    };
    inner.install_trusted_for_test(selection, target);
    (id, payload)
}
#[test]
fn domain_conversion_checks_width_and_real_reading() {
    let (host, log) = setup();
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let mut invalid = proposal();
    invalid.edits[0].to = Some(256);
    assert!(matches!(
        inner.prepare_keyboard_correction(&invalid),
        Err(engine::correction::CorrectionError::Capacity)
    ));
    invalid = proposal();
    invalid.confidence_bps = 10001;
    assert!(inner.prepare_keyboard_correction(&invalid).is_err());
    invalid = proposal();
    invalid.text = "测试".into();
    assert!(matches!(
        inner.prepare_keyboard_correction(&invalid),
        Err(engine::correction::CorrectionError::Reading)
    ));
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}
fn output(host: *mut LxHost) -> LxFrame {
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    let frame = inner.engine.frame();
    unsafe { *inner.publish_frame(&frame, 9).unwrap() }
}
fn reject(host: *mut LxHost, event: &LxAiEvent, log: &LearnLog) {
    let mut out = output(host);
    out.error_code = 0x12345678;
    let generation = unsafe { (*host.cast::<LxHostInner>()).generation };
    let before = log.commits().len();
    assert_ne!(
        unsafe { lx_host_select_candidate_v2(host, event, &mut out) },
        LxStatus::Ok
    );
    assert_eq!(out.error_code, 0x12345678);
    assert_eq!(log.commits().len(), before);
    assert_eq!(
        unsafe { (*host.cast::<LxHostInner>()).generation },
        generation
    );
}

#[test]
fn correction_selects_and_learns_once_then_rejects_reuse() {
    let (host, log) = setup();
    let (id, payload) = install(host, true);
    assert!(log.commits().is_empty());
    let ev = event(id, &payload);
    let mut out = output(host);
    assert_eq!(
        unsafe { lx_host_select_candidate_v2(host, &ev, &mut out) },
        LxStatus::Ok
    );
    assert_eq!(
        unsafe { core::slice::from_raw_parts(out.commit.ptr, out.commit.len as usize) },
        "你好".as_bytes()
    );
    let commits = log.commits();
    assert_eq!(commits.len(), 1);
    assert_eq!(commits[0].segments[0].syllables, proposal().syllables);
    reject(host, &ev, &log);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn l1_target_uses_real_engine_select() {
    let (host, log) = setup();
    let (id, payload) = install(host, false);
    let mut out = output(host);
    assert_eq!(
        unsafe { lx_host_select_candidate_v2(host, &event(id, &payload), &mut out) },
        LxStatus::Ok
    );
    assert!(out.commit.len > 0);
    assert_eq!(log.commits().len(), 1);
    unsafe { lx_host_destroy(host) };
}
#[test]
fn unknown_geometry_identity_and_input_staleness_never_select() {
    let (host, log) = setup();
    let (id, payload) = install(host, true);
    let mut wrong = payload.clone();
    wrong[24..32].copy_from_slice(&9999u64.to_le_bytes());
    reject(host, &event(id, &wrong), &log);
    wrong = payload.clone();
    wrong[16..24].copy_from_slice(&10u64.to_le_bytes());
    reject(host, &event(id, &wrong), &log);
    let mut stale = id;
    stale.context_revision += 1;
    reject(host, &event(stale, &payload), &log);
    let inner = unsafe { &mut *host.cast::<LxHostInner>() };
    inner
        .handle_key(engine::KeyEvent::Backspace, false)
        .unwrap();
    reject(host, &event(id, &payload), &log);
    assert!(log.commits().is_empty());
    unsafe { lx_host_destroy(host) };
}
