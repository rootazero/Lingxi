#![allow(clippy::unwrap_used)]
use std::mem::size_of;

use engine::testkit::SAMPLE_TSV;
use ffi::{abi::*, host::*};
use std::{
    path::{Path, PathBuf},
    ptr,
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
        version: LX_HOST_CONFIG_VERSION,
        dict_path: lx_bytes(dict),
        learn_dir: match learn {
            Some(dir) => lx_bytes(dir.to_str().unwrap()),
            None => empty_bytes(),
        },
        page_size,
        scheme,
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

fn current_frame(host: *mut LxHost) -> *const LxFrame {
    let mut frame = ptr::null();
    assert_eq!(
        unsafe { ffi::host::lx_host_current_frame(host, &mut frame) },
        LxStatus::Ok
    );
    assert!(!frame.is_null());
    frame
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
fn create_host(cfg: *const LxHostConfig) -> *mut LxHost {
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

#[test]
fn missing_wubi_table_does_not_replace_the_published_frame() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict, None, 9, 0));
    let generation = unsafe { (*feed_chars(host, "ni")).generation };
    let mut ready = 99;
    assert_eq!(
        unsafe { lx_host_wubi86_ready(host, &mut ready) },
        LxStatus::Ok
    );
    assert_eq!(ready, 0);
    assert_eq!(unsafe { lx_host_set_scheme(host, 9) }, LxStatus::NotFound);
    assert_eq!(unsafe { (*current_frame(host)).generation }, generation);
    assert_eq!(
        unsafe { lx_host_set_scheme(host, 10) },
        LxStatus::InvalidArgument
    );
    unsafe { lx_host_destroy(host) };
}
