//! `lx_host_create_with_domain`（additive 领域词典入口）的 ABI 测试。
//!
//! 覆盖四类输入：
//! - 空路径 ⇒ 与 `lx_host_create` 完全等价（旧 ABI 行为不变）；
//! - 非法路径（相对路径 / 空指针 / 非 UTF-8）⇒ `INVALID_ARGUMENT` / `INVALID_UTF8`；
//! - 缺失文件 ⇒ `NOT_FOUND`，且不改写 `out_host`；
//! - 合法 `domain.lx` ⇒ `OK`，领域词进入候选，且 base 词条仍可见。
//!
//! 领域产物用 `Dictionary::parse_tsv` + `save` 现场生成：测试不依赖 38 MB 的
//! `core/data/out/domain.lx`，也不改既有数据构建。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::size_of;
use core::ptr;
use std::path::{Path, PathBuf};

use engine::testkit::SAMPLE_TSV;
use engine::{Base, Dictionary};
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxEvent,
    LxFrame, LxHostConfig, LxStatus,
};
use ffi::host::{
    LxHost, lx_host_create, lx_host_create_with_domain, lx_host_destroy, lx_host_process,
};

/// 走 `Base::open` 的样例词库（`.tsv`；base 入口两条路径都支持 `.tsv`）。
fn sample_dict(dir: &Path) -> PathBuf {
    let path = dir.join("sample.tsv");
    std::fs::write(&path, SAMPLE_TSV).unwrap();
    path
}

/// 领域词典包含一个 base 里不存在的专名，音节链在 base 里也没有任何候选。
const DOMAIN_TSV: &str = "渊海子平\tyuan hai zi ping\t9000\n";

fn domain_dict(dir: &Path) -> PathBuf {
    let path = dir.join("domain.lx");
    let dict = Dictionary::parse_tsv(DOMAIN_TSV).unwrap();
    dict.save(&path, 11).unwrap();
    path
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

fn config(dict: &Path, page_size: u32) -> LxHostConfig {
    LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: lx_bytes(dict.to_str().unwrap()),
        learn_dir: empty_bytes(),
        page_size,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: empty_bytes(),
        emoji_path: empty_bytes(),
        english_candidates_enabled: 1,
        emoji_candidates_enabled: 1,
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

/// 建宿主（可带领域路径），成功时返回句柄；调用方负责 destroy。
fn create(cfg: &LxHostConfig, domain: LxBytes) -> *mut LxHost {
    let mut out: *mut LxHost = ptr::null_mut();
    let status = unsafe { lx_host_create_with_domain(cfg, domain, &mut out) };
    assert_eq!(status, LxStatus::Ok, "create_with_domain should succeed");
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

unsafe fn candidate_texts(frame: *const LxFrame) -> Vec<String> {
    let frame = unsafe { &*frame };
    if frame.candidate_count == 0 {
        return Vec::new();
    }
    let candidates = unsafe {
        core::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize)
    };
    candidates
        .iter()
        .map(|candidate| {
            let bytes = candidate.text;
            assert!(!bytes.ptr.is_null(), "candidate text must not be null");
            let raw = unsafe { core::slice::from_raw_parts(bytes.ptr, bytes.len as usize) };
            String::from_utf8(raw.to_vec()).unwrap()
        })
        .collect()
}

#[test]
fn empty_domain_path_matches_legacy_create() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);

    // 旧入口：直接 lx_host_create。
    let mut legacy: *mut LxHost = ptr::null_mut();
    let legacy_status = unsafe { lx_host_create(&cfg, &mut legacy) };
    assert_eq!(legacy_status, LxStatus::Ok);

    // 新入口 + 空路径：ptr = NULL / len = 0。
    let domain = create(&cfg, empty_bytes());

    let legacy_frame = feed_chars(legacy, "nihao");
    let domain_frame = feed_chars(domain, "nihao");
    let legacy_texts = unsafe { candidate_texts(legacy_frame) };
    let domain_texts = unsafe { candidate_texts(domain_frame) };
    assert!(
        legacy_texts.iter().any(|text| text == "你好"),
        "legacy create should still produce 你好: {legacy_texts:?}"
    );
    assert_eq!(
        legacy_texts, domain_texts,
        "empty domain path must not change candidates"
    );

    unsafe {
        lx_host_destroy(legacy);
        lx_host_destroy(domain);
    }
}

#[test]
fn empty_domain_bytes_ignore_null_pointer() {
    // 长度 0 时 ptr 不参与解引用：契约允许宿主传 NULL。
    assert_eq!(empty_bytes().len, 0);
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let host = create(&cfg, empty_bytes());
    unsafe { lx_host_destroy(host) };
}

#[test]
fn non_empty_domain_with_null_pointer_is_invalid() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let bogus = LxBytes {
        ptr: ptr::null(),
        len: 12,
        _pad: 0,
    };
    let mut out: *mut LxHost = ptr::null_mut();
    let status = unsafe { lx_host_create_with_domain(&cfg, bogus, &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null(), "failed create must not write a handle");
}

#[test]
fn relative_domain_path_is_invalid_argument() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let mut out: *mut LxHost = ptr::null_mut();
    let status =
        unsafe { lx_host_create_with_domain(&cfg, lx_bytes("relative/domain.lx"), &mut out) };
    assert_eq!(status, LxStatus::InvalidArgument);
    assert!(out.is_null());
}

#[test]
fn non_utf8_domain_path_is_invalid_utf8() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let raw = [b'/', 0xFF, b'd'];
    let bytes = LxBytes {
        ptr: raw.as_ptr(),
        len: raw.len() as u32,
        _pad: 0,
    };
    let mut out: *mut LxHost = ptr::null_mut();
    let status = unsafe { lx_host_create_with_domain(&cfg, bytes, &mut out) };
    assert_eq!(status, LxStatus::InvalidUtf8);
    assert!(out.is_null());
}

#[test]
fn missing_domain_file_is_not_found_and_keeps_out_host() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let missing = dir.path().join("absent-domain.lx");
    let missing_text = missing.to_str().unwrap();

    // out_host 预填哨兵：失败路径不得改写它。
    let sentinel = 0xdead_beefusize as *mut LxHost;
    let mut out: *mut LxHost = sentinel;
    let status = unsafe { lx_host_create_with_domain(&cfg, lx_bytes(missing_text), &mut out) };
    assert_eq!(status, LxStatus::NotFound);
    assert_eq!(out, sentinel, "failed create must not touch out_host");
}

#[test]
fn null_out_host_is_invalid_argument() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let status =
        unsafe { lx_host_create_with_domain(&cfg, empty_bytes(), ptr::null_mut::<*mut LxHost>()) };
    assert_eq!(status, LxStatus::InvalidArgument);
}

#[test]
fn valid_domain_adds_words_without_losing_base() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let domain_path = domain_dict(dir.path());
    let cfg = config(&dict, 9);

    let host = create(&cfg, lx_bytes(domain_path.to_str().unwrap()));

    // 领域专名：base 里没有任何同音词，只有领域词典能给出这个候选。
    let domain_frame = feed_chars(host, "yuanhaiziping");
    let domain_texts = unsafe { candidate_texts(domain_frame) };
    assert!(
        domain_texts.iter().any(|text| text == "渊海子平"),
        "domain word should be a candidate: {domain_texts:?}"
    );

    // base 词条不受影响：换一个 base 内部的音节链。
    let host2 = create(&cfg, lx_bytes(domain_path.to_str().unwrap()));
    let base_frame = feed_chars(host2, "nihao");
    let base_texts = unsafe { candidate_texts(base_frame) };
    assert!(
        base_texts.iter().any(|text| text == "你好"),
        "base words must survive domain loading: {base_texts:?}"
    );

    unsafe {
        lx_host_destroy(host);
        lx_host_destroy(host2);
    }
}

#[test]
fn invalid_domain_container_is_internal_error() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let cfg = config(&dict, 9);
    let broken = dir.path().join("broken-domain.lx");
    std::fs::write(&broken, b"not an lx container").unwrap();

    let mut out: *mut LxHost = ptr::null_mut();
    let status =
        unsafe { lx_host_create_with_domain(&cfg, lx_bytes(broken.to_str().unwrap()), &mut out) };
    assert_eq!(status, LxStatus::Internal);
    assert!(out.is_null());
}

/// 引擎侧对照：`Base::open_with_domain` 的结果与 FFI 入口一致（同一领域词可见）。
#[test]
fn base_open_with_domain_exposes_domain_words() {
    let dir = tempfile::tempdir().unwrap();
    let dict = sample_dict(dir.path());
    let domain_path = domain_dict(dir.path());
    let base = Base::open_with_domain(&dict, Some(&domain_path)).unwrap();
    let domain = base.domain.as_ref().expect("domain dictionary loaded");
    assert_eq!(domain.len(), 1);
    assert_eq!(domain.text(0), Some("渊海子平"));
}
