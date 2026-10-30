//! Task 2e：Track A C ABI 入口的 panic containment 集成回归。
//!
//! 集成测试链接的是**非** `cfg(test)` 的 `ffi` rlib，看不到 crate 内部的
//! `#[cfg(test)]` panic 注入钩子（该钩子刻意不进入生产 ABI）。因此本文件从外部
//! ABI 契约角度回归：
//!
//! 1. 非法/空指针参数如实返回 `INVALID_ARGUMENT`，任何路径都不得 panic（panic 会
//!    因 `extern "C"` 语义 abort 整个测试进程，测试失败）；
//! 2. 正常宿主生命周期 `create → process → persist → maintain → destroy` 不被
//!    panic containment wrapper 改变行为；
//! 3. `destroy(null)` 与重复释放空句柄是安全的 no-op。
//!
//! 注入式（受控 panic）回归位于 `ffi::host` 的 `#[cfg(test)] mod tests`。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::size_of;
use core::ptr;
use std::path::{Path, PathBuf};

use engine::testkit::SAMPLE_TSV;
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_EV_SPACE, LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame,
    LxHostConfig, LxStatus,
};
use ffi::host::{
    LxHost, lx_host_create, lx_host_destroy, lx_host_maintain, lx_host_persist, lx_host_process,
};

fn sample_dict() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sample.tsv");
    std::fs::write(&path, SAMPLE_TSV).unwrap();
    (dir, path)
}

fn lx_bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

fn empty_bytes() -> LxBytes {
    LxBytes {
        ptr: ptr::null(),
        len: 0,
        _pad: 0,
    }
}

fn config(dict: &Path, learn: Option<&Path>) -> LxHostConfig {
    LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: lx_bytes(dict.to_str().unwrap()),
        learn_dir: match learn {
            Some(dir) => lx_bytes(dir.to_str().unwrap()),
            None => empty_bytes(),
        },
        page_size: 9,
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

fn event(kind: u32, arg0: u64) -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 0,
        arg0,
        arg1: 0,
    }
}

/// 空指针参数一律返回 `INVALID_ARGUMENT`，不得 panic（否则 C ABI 语义下 abort）。
#[test]
fn null_arguments_are_rejected_without_panic() {
    let mut out_host: *mut LxHost = ptr::null_mut();
    let mut out_frame: *const LxFrame = ptr::null();
    let ev = event(LX_EV_CHAR, b'a' as u64);

    assert_eq!(
        unsafe { lx_host_create(ptr::null(), &mut out_host) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_process(ptr::null_mut(), &ev, &mut out_frame) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_process(ptr::null_mut(), &ev, ptr::null_mut()) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_maintain(ptr::null_mut(), 0, &mut out_frame) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_persist(ptr::null_mut()) },
        LxStatus::InvalidArgument
    );
}

/// `destroy(null)` 是安全 no-op；可重复调用。
#[test]
fn destroy_null_is_a_noop() {
    unsafe { lx_host_destroy(ptr::null_mut()) };
    unsafe { lx_host_destroy(ptr::null_mut()) };
}

/// 正常生命周期不受 containment wrapper 影响：仍返回 OK 与有效帧。
#[test]
fn normal_lifecycle_unaffected_by_guard() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let cfg = config(&dict, Some(learn.path()));

    let mut host: *mut LxHost = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut host) }, LxStatus::Ok);
    assert!(!host.is_null());

    let mut frame: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_process(host, &event(LX_EV_CHAR, b'n' as u64), &mut frame) },
        LxStatus::Ok
    );
    assert!(!frame.is_null());
    assert!(unsafe { (*frame).candidate_count } > 0, "『n』应有候选");

    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);

    let mut maintained: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_maintain(host, 0, &mut maintained) },
        LxStatus::Ok
    );
    assert!(!maintained.is_null());

    // Space 上屏：commit 非空，证明正常路径未被破坏。
    let mut committed: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_process(host, &event(LX_EV_SPACE, 0), &mut committed) },
        LxStatus::Ok
    );
    assert!(
        unsafe { (*committed).commit.len } > 0,
        "Space 应上屏非空 commit"
    );

    unsafe { lx_host_destroy(host) };
}
