//! Task 2d 宿主 ABI 集成测试：create / process / persist / maintain / destroy，
//! 以及 FFI 与直接 `Engine` 的 L1 候选一致性。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::size_of;
use core::ptr;
use std::path::{Path, PathBuf};

use engine::testkit::SAMPLE_TSV;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_EV_MOVE_SELECTION, LX_EV_RESET, LX_EV_SPACE, LxBytes, LxEvent,
    LxFrame, LxHostConfig, LxStatus,
};
use ffi::host::{
    LxHost, lx_host_create, lx_host_destroy, lx_host_maintain, lx_host_persist, lx_host_process,
};

/// 写样例词库（.tsv）到临时目录，返回其绝对路径与目录守卫。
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

fn config(dict: &Path, learn: Option<&Path>, page_size: u32, scheme: u32) -> LxHostConfig {
    let dict = dict.to_str().unwrap();
    LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_ABI_VERSION,
        dict_path: lx_bytes(dict),
        learn_dir: match learn {
            Some(dir) => lx_bytes(dir.to_str().unwrap()),
            None => empty_bytes(),
        },
        page_size,
        scheme,
    }
}

fn event(kind: u32, arg0: u64, arg1: u64) -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 0,
        arg0,
        arg1,
    }
}

/// 建立宿主；断言成功。返回裸句柄（调用方负责 destroy）。
fn create_host(cfg: &LxHostConfig) -> *mut LxHost {
    let mut out: *mut LxHost = ptr::null_mut();
    let status = unsafe { lx_host_create(cfg, &mut out) };
    assert_eq!(status, LxStatus::Ok, "create should succeed");
    assert!(!out.is_null(), "create must write a handle");
    out
}

fn process(host: *mut LxHost, ev: &LxEvent) -> *const LxFrame {
    let mut frame: *const LxFrame = ptr::null();
    let status = unsafe { lx_host_process(host, ev, &mut frame) };
    assert_eq!(status, LxStatus::Ok, "process should succeed");
    assert!(!frame.is_null(), "process must write a frame");
    frame
}

fn feed_chars(host: *mut LxHost, keys: &str) -> *const LxFrame {
    let mut last: *const LxFrame = ptr::null();
    for b in keys.bytes() {
        last = process(host, &event(LX_EV_CHAR, u64::from(b), 0));
    }
    last
}

unsafe fn read_bytes(bytes: LxBytes) -> Vec<u8> {
    if bytes.len == 0 {
        return Vec::new();
    }
    assert!(!bytes.ptr.is_null());
    unsafe { core::slice::from_raw_parts(bytes.ptr, bytes.len as usize) }.to_vec()
}

unsafe fn candidate_texts(frame: *const LxFrame) -> Vec<String> {
    let frame = unsafe { &*frame };
    if frame.candidate_count == 0 {
        return Vec::new();
    }
    let candidates =
        unsafe { core::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) };
    candidates
        .iter()
        .map(|c| String::from_utf8(unsafe { read_bytes(c.text) }).unwrap())
        .collect()
}

#[test]
fn create_process_destroy_shape() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "ni");
    let frame = unsafe { &*frame };
    assert!(frame.candidate_count > 0, "『ni』应有候选");
    assert_eq!(frame.commit.len, 0, "组合未完成时不应有 commit");

    unsafe { lx_host_destroy(host) };
}

#[test]
fn space_commits_when_preedit_non_empty() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "ni");
    assert!(unsafe { &*frame }.preedit_count > 0, "『ni』应有 preedit");

    let frame = process(host, &event(LX_EV_SPACE, 0, 0));
    let commit = unsafe { read_bytes((*frame).commit) };
    assert!(!commit.is_empty(), "Space 应提交非空 commit");
    assert!(String::from_utf8(commit).is_ok());

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reset_clears_composition_and_frame() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "hao");
    assert!(unsafe { &*frame }.candidate_count > 0);

    let frame = process(host, &event(LX_EV_RESET, 0, 0));
    let frame = unsafe { &*frame };
    assert_eq!(frame.preedit_count, 0);
    assert_eq!(frame.candidate_count, 0);
    assert_eq!(frame.commit.len, 0);
    assert_eq!(frame.highlight, 0);
    assert_eq!(frame.window_start, 0);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn move_selection_advances_highlight() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "hao");
    let before = unsafe { (*frame).highlight };
    let total = unsafe { (*frame).candidate_count };
    assert!(total >= 2, "『hao』候选应≥2，实际 {total}");

    let frame = process(host, &event(LX_EV_MOVE_SELECTION, 0, 1));
    let after = unsafe { (*frame).highlight };
    assert_eq!(after, before + 1, "MoveSelection(+1) 应使 highlight 前进 1");

    // delta == 0 不改变状态。
    let frame = process(host, &event(LX_EV_MOVE_SELECTION, 0, 0));
    assert_eq!(unsafe { (*frame).highlight }, after);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn persist_ok_and_maintain_returns_frame() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);
    feed_chars(host, "hao");

    let status = unsafe { lx_host_persist(host) };
    assert_eq!(status, LxStatus::Ok);

    let mut frame: *const LxFrame = ptr::null();
    let status = unsafe { lx_host_maintain(host, 1_000, &mut frame) };
    assert_eq!(status, LxStatus::Ok);
    assert!(!frame.is_null());
    let frame = unsafe { &*frame };
    assert_eq!(frame.size, size_of::<LxFrame>() as u32);
    assert_eq!(frame.version, LX_ABI_VERSION);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn destroy_handles_null_and_real_handle() {
    unsafe { lx_host_destroy(ptr::null_mut()) };

    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn create_rejects_bad_config_without_writing_handle() {
    let (_dir, dict) = sample_dict();
    let sentinel = 0xdead_beef_usize as *mut LxHost;

    // 每次都用非空 out_host，确保错误来自 config 校验而非 out_host 为 null。
    let attempt = |cfg: &LxHostConfig| {
        let mut out: *mut LxHost = sentinel;
        let status = unsafe { lx_host_create(cfg, &mut out) };
        assert_eq!(out, sentinel, "失败时 out_host 不得被写入");
        status
    };

    // size 不匹配。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.size = size_of::<LxHostConfig>() as u32 - 1;
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // version 不匹配。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.version = LX_ABI_VERSION + 1;
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // page_size 越界。
    let cfg = config(&dict, None, 0, 0);
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // 空 dict_path。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.dict_path = empty_bytes();
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // null out_host。
    let cfg = config(&dict, None, 9, 0);
    let status = unsafe { lx_host_create(&cfg, ptr::null_mut()) };
    assert_eq!(status, LxStatus::InvalidArgument);
}

#[test]
fn l1_parity_ffi_vs_engine() {
    let (_dir, dict) = sample_dict();

    // 直接引擎。
    let base = Base::open(&dict).unwrap();
    let mut engine = Engine::new(base, EngineConfig::new(InputScheme::QuanPin));
    for b in b"hao" {
        engine.handle(KeyEvent::Char(*b));
    }
    let frame = engine.frame();
    let direct: Vec<String> = frame
        .candidates
        .iter()
        .map(|c| engine.resolve(&c.text).to_string())
        .collect();
    assert!(!direct.is_empty(), "直接引擎应有候选");

    // FFI 宿主：同样按键序列。
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);
    let frame = feed_chars(host, "hao");
    let via_ffi = unsafe { candidate_texts(frame) };
    unsafe { lx_host_destroy(host) };

    assert_eq!(via_ffi, direct, "FFI 与直接引擎的候选文本应逐字节一致");
}
