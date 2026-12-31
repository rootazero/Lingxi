//! ai_host 集成测试的共享 helper。
//!
//! 文档锚点：brief Task 4 §4a 段、contract §5.1/§5.2、host.rs sample_dict
//! 样板（tests/host.rs:1-80）。
// 各测试二进制只用到部分共享 helper。
#![allow(clippy::unwrap_used, clippy::expect_used, dead_code)]

use core::mem::size_of;
use core::ptr;
use std::path::{Path, PathBuf};

use engine::testkit::SAMPLE_TSV;
use ffi::abi::{LX_HOST_CONFIG_VERSION, LxBytes, LxHostConfig, LxStatus};
use ffi::ai_abi::{LxAiBatch, LxAiEffect, LxAiEvent, LxAiIdentity, LxAiResult};
use ffi::host::{LxHost, lx_host_create};

pub mod flow;
pub mod wire;

pub use flow::*;
// Integration test binaries use different subsets of the shared wire helpers.
#[allow(unused_imports)]
pub use wire::*;

pub fn sample_dict() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sample.tsv");
    std::fs::write(&path, SAMPLE_TSV).unwrap();
    (dir, path)
}

pub fn lx_bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

pub fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    }
}

pub fn config(dict: &Path) -> LxHostConfig {
    let dict = dict.to_str().unwrap();
    LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: lx_bytes(dict),
        learn_dir: empty_bytes(),
        // These AI/learning fixtures inspect every candidate, including partial choices.
        page_size: 45,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: ffi::abi::LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: empty_bytes(),
        emoji_path: empty_bytes(),
        english_candidates_enabled: 1,
        emoji_candidates_enabled: 1,
    }
}

/// 带学习目录的配置（4d 学习恰一次的对照）。
pub fn config_with_learn(dict: &Path, learn: &Path) -> LxHostConfig {
    LxHostConfig {
        learn_dir: lx_bytes(learn.to_str().unwrap()),
        ..config(dict)
    }
}

pub fn create_host(cfg: &LxHostConfig) -> *mut LxHost {
    let mut out: *mut LxHost = ptr::null_mut();
    let status = unsafe { lx_host_create(cfg, &mut out) };
    assert_eq!(status, LxStatus::Ok, "create should succeed");
    assert!(!out.is_null(), "create must write a handle");
    out
}

// === LE payload helpers (mirror ai_wire test helpers) ===

pub fn u32le(v: u32) -> Vec<u8> {
    v.to_le_bytes().to_vec()
}

pub fn u64le(v: u64) -> Vec<u8> {
    v.to_le_bytes().to_vec()
}

pub fn join(parts: &[Vec<u8>]) -> Vec<u8> {
    parts.concat()
}

#[allow(dead_code)]
pub fn string(v: &str) -> Vec<u8> {
    let mut bytes = u32le(v.len().try_into().unwrap());
    bytes.extend_from_slice(v.as_bytes());
    bytes.resize(bytes.len() + (4 - v.len() % 4) % 4, 0);
    bytes
}

pub fn schema(body: Vec<u8>) -> Vec<u8> {
    join(&[u32le(1), body])
}

/// `LxAiEvent` 头大小常量。
pub const LX_AI_EVENT_SIZE: u32 = size_of::<LxAiEvent>() as u32;
/// `LxAiResult` 头大小常量。
pub const LX_AI_RESULT_SIZE: u32 = size_of::<LxAiResult>() as u32;
/// `LxAiBatch` 头大小常量。
pub const LX_AI_BATCH_SIZE: u32 = size_of::<LxAiBatch>() as u32;

/// 全部事件 kind 共用一份 base identity：Activate 要求（session_id, client_token,
/// activation_token）匹配；其它事件经同 host 校验同此三字段。
pub fn base_identity() -> LxAiIdentity {
    LxAiIdentity {
        session_id: 1,
        generation: 1,
        request_id: 0,
        cohort_id: 0,
        client_token: 3,
        activation_token: 4,
        input_epoch: 5,
        composition_revision: 0,
        context_revision: 0,
        candidate_revision: 0,
        publication_revision: 0,
        anchor_revision: 0,
        frame_generation: 0,
        transaction_id: 0,
        apply_nonce: 0,
    }
}

pub fn make_event(
    identity: LxAiIdentity,
    kind: u32,
    flags: u32,
    reserved0: u64,
    reserved1: u64,
    now_ms: u64,
    payload: &[u8],
) -> LxAiEvent {
    LxAiEvent {
        size: LX_AI_EVENT_SIZE,
        version: 1,
        identity,
        kind,
        flags,
        now_ms,
        payload: LxBytes {
            ptr: if payload.is_empty() {
                ptr::null()
            } else {
                payload.as_ptr()
            },
            len: payload.len().try_into().unwrap(),
            _pad: 0,
        },
        reserved0,
        reserved1,
    }
}

pub fn activate_payload() -> Vec<u8> {
    // tag 9 (Activate): u64 activation_token, u64 client_token, u64 session_id
    schema(join(&[u64le(4), u64le(3), u64le(1)]))
}

pub fn config_changed_payload() -> Vec<u8> {
    // tag 12 (ConfigChanged): u64 config_revision, u64 provider_capability_revision,
    // u8 local_enabled, u8 continuation_enabled, u32 cloud_policy (MockOnly = 1)
    schema(join(&[
        u64le(0x1_0000_0001),
        u64le(17),
        vec![1, 0],
        u32le(1),
    ]))
}

/// 严格符合 `validate_request(Rank)` 的 Result envelope：request_id=9999（与任何 pending
/// 都不可能匹配），cohort/composition/candidate/publication/frame revision 全部非 0。
/// payload 编码零个 order id；`stale_rank_result` 用于在无 pending 状态下驱动 `deliver`。
pub fn stale_rank_result() -> (LxAiResult, Vec<u8>) {
    let identity = LxAiIdentity {
        session_id: 1,
        generation: 1,
        request_id: 9999,
        cohort_id: 7,
        client_token: 3,
        activation_token: 4,
        input_epoch: 5,
        composition_revision: 11,
        context_revision: 0,
        candidate_revision: 13,
        publication_revision: 17,
        anchor_revision: 0,
        frame_generation: 19,
        transaction_id: 0,
        apply_nonce: 0,
    };
    // 合法 Rank 输出（一个 id）；wire 严格拒绝空 order，stale 由 runtime 的 registry 判定。
    let payload = schema(join(&[u32le(1), u64le(1)]));
    let result = LxAiResult {
        size: LX_AI_RESULT_SIZE,
        version: 1,
        identity,
        status: 0, // Success
        kind: 1,   // Rank
        error_code: 0,
        payload: LxBytes {
            ptr: payload.as_ptr(),
            len: payload.len().try_into().unwrap(),
            _pad: 0,
        },
        proof: empty_bytes(),
        reserved0: 0,
        reserved1: 0,
    };
    (result, payload)
}

/// 校验 `*const LxAiBatch` 头：size / version 正确、identity 字段与传入一致、
/// effect_count 与 effects 字节长度（`effect_count * sizeof(LxAiEffect)`）一致。
///
/// # Safety
/// `batch` 必须是先前成功调用返回的、且期间未发生同 handle 调用的指针。
pub unsafe fn assert_batch_header(
    batch: *const LxAiBatch,
    expected_identity: &LxAiIdentity,
    expected_effect_count: u32,
) {
    assert!(!batch.is_null(), "batch pointer must be non-null");
    let b = unsafe { &*batch };
    assert_eq!(b.size, LX_AI_BATCH_SIZE, "batch.size must match sizeof");
    assert_eq!(b.version, 1, "batch.version must be 1");
    assert_eq!(b.reserved0, 0, "batch.reserved0 must be 0");
    assert_eq!(
        b.effect_count, expected_effect_count,
        "effect_count mismatch"
    );
    let expected_len = (expected_effect_count as usize) * size_of::<LxAiEffect>();
    assert_eq!(
        b.effects.len as usize, expected_len,
        "effects.len must equal effect_count * sizeof(LxAiEffect)"
    );
    if expected_effect_count == 0 {
        assert!(
            b.effects.ptr.is_null(),
            "empty batch must have NULL effects.ptr"
        );
    } else {
        assert!(
            !b.effects.ptr.is_null(),
            "non-empty batch must have non-NULL effects.ptr"
        );
    }
    assert_eq!(b.identity.session_id, expected_identity.session_id);
    assert_eq!(
        b.identity.activation_token,
        expected_identity.activation_token
    );
    assert_eq!(b.identity.client_token, expected_identity.client_token);
}

#[derive(Clone, PartialEq, Eq, Default)]
pub struct ReplayCandidate {
    pub text: String,
    pub key_span: u32,
    pub kind: u32,
    pub source: u32,
    pub flags: u32,
}

// Failing equality checks must not dump dictionary windows.
impl std::fmt::Debug for ReplayCandidate {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("<candidate>")
    }
}

/// Copy the window before the next host event invalidates the borrowed frame.
// Avoid Debug so a failing archive assertion cannot print candidate or commit text.
#[derive(Clone, PartialEq, Eq)]
pub struct ReplayPage {
    pub start: u32,
    pub candidates: Vec<ReplayCandidate>,
    pub more: bool,
    pub commit: String,
}

impl HostHandle {
    pub fn replay(&self, event: &ffi::abi::LxEvent) -> ReplayPage {
        let frame = track_a(self.0, event);
        // SAFETY: track_a succeeded and no intervening event has changed the frame.
        unsafe { ReplayPage::copy_from(frame) }
    }

    pub fn all_pages(&self, first: ReplayPage) -> Vec<ReplayPage> {
        assert_eq!(first.start, 0);
        let mut pages = vec![first];
        while let Some(last) = pages.last().filter(|page| page.more) {
            let next = self.replay(&ffi::abi::LxEvent {
                kind: ffi::abi::LX_EV_MOVE_PAGE,
                arg1: 1,
                ..noop_refresh()
            });
            assert!(next.start > last.start, "page did not advance");
            assert_eq!(
                next.start as usize,
                last.start as usize + last.candidates.len()
            );
            assert!(
                !next.candidates.is_empty(),
                "has_more promised another item"
            );
            pages.push(next);
        }
        pages
    }
}

impl ReplayPage {
    /// The frame must remain valid for the duration of the copy.
    pub unsafe fn copy_from(frame: *const ffi::abi::LxFrame) -> Self {
        unsafe {
            ReplayPage {
                start: (*frame).window_start,
                candidates: (0..(*frame).candidate_count as usize)
                    .map(|i| {
                        let item = &*(*frame).candidates_ptr.add(i);
                        ReplayCandidate {
                            text: candidate_text(item),
                            key_span: item.key_span,
                            kind: item.kind,
                            source: item.source,
                            flags: item.flags,
                        }
                    })
                    .collect(),
                more: (*frame).has_more != 0,
                commit: frame_commit(frame),
            }
        }
    }
}
