//! Task 2d 宿主 ABI 集成测试：create / process / persist / maintain / destroy，
//! 以及 FFI 与直接 `Engine` 的 L1 候选一致性。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::{align_of, size_of};
use core::ptr;
use std::path::{Path, PathBuf};

use dict::{LexiconCatalog, LexiconId, LexiconKind, LexiconManifest};
use engine::testkit::SAMPLE_TSV;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_EV_ESCAPE, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_RESET,
    LX_EV_SPACE, LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame, LxHostConfig, LxStatus,
};
use ffi::host::{
    LxHost, lx_host_create, lx_host_destroy, lx_host_maintain, lx_host_persist, lx_host_process,
    lx_host_reload_catalog,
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

fn catalog_manifest(id: &str, kind: LexiconKind, file_name: &str) -> LexiconManifest {
    LexiconManifest::parse(&format!(
        r#"{{
  "schema_version": 1,
  "id": "{id}",
  "kind": "{}",
  "origin": "user_installed",
  "name": "{id}",
  "license": "MIT",
  "attribution": "test",
  "source": "test",
  "source_revision": "1",
  "data_version": "1",
  "sha256": "",
  "entry_count": 0,
  "file_name": "{file_name}"
}}"#,
        kind.as_str()
    ))
    .unwrap()
}

fn write_catalog_resource(root: &Path, id: &str, kind: LexiconKind, file_name: &str, text: &str) {
    let dir = root.join(id);
    std::fs::create_dir_all(&dir).unwrap();
    let entry_count = dict::tsv::parse_tsv(text)
        .map(|entries| entries.len())
        .unwrap_or(0);
    let manifest = catalog_manifest(id, kind, file_name)
        .to_json_string()
        .replace(
            "\"entry_count\": 0",
            &format!("\"entry_count\": {entry_count}"),
        );
    std::fs::write(dir.join("manifest.json"), manifest).unwrap();
    let path = dir.join(file_name);
    if file_name.ends_with(".lx") {
        dict::Dictionary::parse_tsv(text)
            .unwrap()
            .save(&path, 1)
            .unwrap();
    } else {
        std::fs::write(path, text).unwrap();
    }
}

fn configure_catalog(root: &Path, enable_domain: bool) {
    let mut catalog = LexiconCatalog::new(root).unwrap();
    catalog.enable(&LexiconId::parse("base").unwrap()).unwrap();
    if enable_domain {
        catalog
            .enable(&LexiconId::parse("domain").unwrap())
            .unwrap();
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

fn dictionary_path(host: *mut LxHost) -> String {
    let mut info = ffi::abi::LxDictionaryInfo {
        size: size_of::<ffi::abi::LxDictionaryInfo>() as u32,
        version: LX_DICTIONARY_INFO_VERSION,
        entry_count: 0,
        key_count: 0,
        has_language_model: 0,
        has_learner: 0,
        dict_path: empty_bytes(),
    };
    assert_eq!(
        unsafe { ffi::host::lx_host_dictionary_info(host, &mut info) },
        LxStatus::Ok
    );
    String::from_utf8(unsafe { read_bytes(info.dict_path) }).unwrap()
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
    let candidates = unsafe {
        core::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize)
    };
    candidates
        .iter()
        .map(|c| String::from_utf8(unsafe { read_bytes(c.text) }).unwrap())
        .collect()
}

#[test]
fn mutator_invalidates_before_user_id_rebuild() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let cfg = config(&dict, Some(learn.path()), 9, 0);
    let host = create_host(&cfg);

    let before = feed_chars(host, "hao");
    let before = unsafe { &*before };
    let generation = before.generation;
    let candidates = unsafe { candidate_texts(before) };
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);

    let after = process(host, &event(LX_EV_MOVE_SELECTION, 0, 0));
    let after = unsafe { &*after };
    assert_eq!(after.generation, generation + 1);
    assert_eq!(unsafe { candidate_texts(after) }, candidates);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn refresh_preserves_generation_and_cache() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let before = feed_chars(host, "hao");
    let before = unsafe { &*before };
    let generation = before.generation;
    let candidates = unsafe { candidate_texts(before) };
    let refresh = process(host, &event(LX_EV_MOVE_SELECTION, 0, 0));
    let refresh = unsafe { &*refresh };

    assert_eq!(refresh.generation, generation);
    assert_eq!(unsafe { candidate_texts(refresh) }, candidates);
    assert_eq!(refresh.commit.len, 0, "refresh 不得重放 commit");

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reload_catalog_adopts_domain_and_same_content_is_a_noop() {
    let (_legacy_dir, legacy_dict) = sample_dict();
    let cfg = config(&legacy_dict, None, 9, 0);
    let host = create_host(&cfg);
    let catalog_dir = tempfile::tempdir().unwrap();
    write_catalog_resource(
        catalog_dir.path(),
        "base",
        LexiconKind::Base,
        "base.tsv",
        SAMPLE_TSV,
    );
    write_catalog_resource(
        catalog_dir.path(),
        "domain",
        LexiconKind::Domain,
        "domain.lx",
        "域词\tyu ci\t9000\n",
    );
    configure_catalog(catalog_dir.path(), true);

    let before = current_frame(host);
    let before_generation = unsafe { (*before).generation };
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes(catalog_dir.path().to_str().unwrap())) },
        LxStatus::Ok
    );
    let after = current_frame(host);
    assert_eq!(unsafe { (*after).generation }, before_generation + 1);
    assert_eq!(dictionary_path(host), catalog_dir.path().to_str().unwrap());

    let domain_frame = feed_chars(host, "yuci");
    assert!(
        unsafe { candidate_texts(domain_frame) }
            .iter()
            .any(|text| text == "域词")
    );
    let published = current_frame(host);
    let published_generation = unsafe { (*published).generation };
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes(catalog_dir.path().to_str().unwrap())) },
        LxStatus::Ok
    );
    let unchanged = current_frame(host);
    assert_eq!(unchanged, published);
    assert_eq!(unsafe { (*unchanged).generation }, published_generation);
    assert_eq!(dictionary_path(host), catalog_dir.path().to_str().unwrap());

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reload_catalog_preserves_english_and_emoji_resources() {
    let (_legacy_dir, legacy_dict) = sample_dict();
    let resources = tempfile::tempdir().unwrap();
    let english_path = resources.path().join("english.tsv");
    std::fs::write(
        &english_path,
        format!(
            "{}\nhao\thao\t1\tmeasured\ttest\ttest\n",
            engine::english::ENGLISH_RESOURCE_HEADER
        ),
    )
    .unwrap();
    let emoji_path = resources.path().join("emoji.tsv");
    std::fs::write(
        &emoji_path,
        format!("{}\n好\t👌\n", engine::emoji::EMOJI_RESOURCE_HEADER),
    )
    .unwrap();
    let mut cfg = config(&legacy_dict, None, 9, 0);
    cfg.english_path = lx_bytes(english_path.to_str().unwrap());
    cfg.emoji_path = lx_bytes(emoji_path.to_str().unwrap());
    let host = create_host(&cfg);

    let catalog_dir = tempfile::tempdir().unwrap();
    write_catalog_resource(
        catalog_dir.path(),
        "base",
        LexiconKind::Base,
        "base.tsv",
        SAMPLE_TSV,
    );
    configure_catalog(catalog_dir.path(), false);
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes(catalog_dir.path().to_str().unwrap())) },
        LxStatus::Ok
    );
    let frame = feed_chars(host, "hao");
    let texts = unsafe { candidate_texts(frame) };
    assert!(texts.iter().any(|text| text == "hao"));
    assert!(texts.iter().any(|text| text == "👌"));

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reload_catalog_failure_preserves_frame_generation_and_source_path() {
    let (_legacy_dir, legacy_dict) = sample_dict();
    let cfg = config(&legacy_dict, None, 9, 0);
    let host = create_host(&cfg);
    let before = feed_chars(host, "hao");
    let before_generation = unsafe { (*before).generation };
    let before_texts = unsafe { candidate_texts(before) };
    let before_path = dictionary_path(host);

    let missing_dir = tempfile::tempdir().unwrap();
    let missing = missing_dir.path().to_path_buf();
    std::fs::remove_dir(missing_dir.path()).unwrap();
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes(missing.to_str().unwrap())) },
        LxStatus::Internal
    );
    let after_missing = current_frame(host);
    assert_eq!(after_missing, before);
    assert_eq!(unsafe { (*after_missing).generation }, before_generation);
    assert_eq!(unsafe { candidate_texts(after_missing) }, before_texts);
    assert_eq!(dictionary_path(host), before_path);

    let io_dir = tempfile::tempdir().unwrap();
    let io_path = io_dir.path().join("catalog-file");
    std::fs::write(&io_path, b"not a directory").unwrap();
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes(io_path.to_str().unwrap())) },
        LxStatus::NotFound
    );
    let after_broken = current_frame(host);
    assert_eq!(after_broken, before);
    assert_eq!(unsafe { (*after_broken).generation }, before_generation);
    assert_eq!(dictionary_path(host), before_path);
    let empty_dir = tempfile::tempdir().unwrap();
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes(empty_dir.path().to_str().unwrap())) },
        LxStatus::Internal
    );
    let after_empty = current_frame(host);
    assert_eq!(after_empty, before);
    assert_eq!(unsafe { (*after_empty).generation }, before_generation);
    assert_eq!(dictionary_path(host), before_path);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reload_catalog_rejects_invalid_roots_without_touching_frame() {
    let (_legacy_dir, legacy_dict) = sample_dict();
    let cfg = config(&legacy_dict, None, 9, 0);
    let host = create_host(&cfg);
    let before = feed_chars(host, "hao");
    let before_generation = unsafe { (*before).generation };
    let before_path = dictionary_path(host);

    assert_eq!(
        unsafe { lx_host_reload_catalog(host, empty_bytes()) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_reload_catalog(host, lx_bytes("relative/catalog")) },
        LxStatus::InvalidArgument
    );
    let invalid_utf8 = [b'/', 0xff];
    assert_eq!(
        unsafe {
            lx_host_reload_catalog(
                host,
                LxBytes {
                    ptr: invalid_utf8.as_ptr(),
                    len: invalid_utf8.len() as u32,
                    _pad: 0,
                },
            )
        },
        LxStatus::InvalidUtf8
    );
    let nul = b"/tmp/catalog\0root";
    assert_eq!(
        unsafe {
            lx_host_reload_catalog(
                host,
                LxBytes {
                    ptr: nul.as_ptr(),
                    len: nul.len() as u32,
                    _pad: 0,
                },
            )
        },
        LxStatus::InvalidArgument
    );
    let after = current_frame(host);
    assert_eq!(after, before);
    assert_eq!(unsafe { (*after).generation }, before_generation);
    assert_eq!(dictionary_path(host), before_path);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reload_catalog_toggles_enabled_domain_content() {
    let (_legacy_dir, legacy_dict) = sample_dict();
    let cfg = config(&legacy_dict, None, 9, 0);
    let host = create_host(&cfg);
    let catalog_dir = tempfile::tempdir().unwrap();
    write_catalog_resource(
        catalog_dir.path(),
        "base",
        LexiconKind::Base,
        "base.tsv",
        SAMPLE_TSV,
    );
    write_catalog_resource(
        catalog_dir.path(),
        "domain",
        LexiconKind::Domain,
        "domain.lx",
        "域词\tyu ci\t9000\n",
    );
    configure_catalog(catalog_dir.path(), true);
    let root = lx_bytes(catalog_dir.path().to_str().unwrap());

    assert_eq!(unsafe { lx_host_reload_catalog(host, root) }, LxStatus::Ok);
    let enabled = feed_chars(host, "yuci");
    assert!(
        unsafe { candidate_texts(enabled) }
            .iter()
            .any(|text| text == "域词")
    );
    process(host, &event(LX_EV_ESCAPE, 0, 0));

    let mut catalog = LexiconCatalog::new(catalog_dir.path()).unwrap();
    catalog
        .disable(&LexiconId::parse("domain").unwrap())
        .unwrap();
    let before_disabled = unsafe { (*current_frame(host)).generation };
    assert_eq!(unsafe { lx_host_reload_catalog(host, root) }, LxStatus::Ok);
    assert_eq!(
        unsafe { (*current_frame(host)).generation },
        before_disabled + 1
    );
    let disabled = feed_chars(host, "yuci");
    assert!(
        !unsafe { candidate_texts(disabled) }
            .iter()
            .any(|text| text == "域词")
    );
    process(host, &event(LX_EV_ESCAPE, 0, 0));

    let mut catalog = LexiconCatalog::new(catalog_dir.path()).unwrap();
    catalog
        .enable(&LexiconId::parse("domain").unwrap())
        .unwrap();
    let before_enabled = unsafe { (*current_frame(host)).generation };
    assert_eq!(unsafe { lx_host_reload_catalog(host, root) }, LxStatus::Ok);
    assert_eq!(
        unsafe { (*current_frame(host)).generation },
        before_enabled + 1
    );
    let reenabled = feed_chars(host, "yuci");
    assert!(
        unsafe { candidate_texts(reenabled) }
            .iter()
            .any(|text| text == "域词")
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn escape_resets_nav_but_keeps_last_commit() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let committed = process(host, &event(LX_EV_CHAR, b'h' as u64, 0));
    let _ = committed;
    feed_chars(host, "ao");
    let committed = process(host, &event(LX_EV_SPACE, 0, 0));
    assert!(!unsafe { read_bytes((*committed).commit) }.is_empty());
    feed_chars(host, "hao");
    let committed = process(host, &event(LX_EV_MOVE_SELECTION, 0, 1));
    assert_eq!(unsafe { (*committed).highlight }, 1);

    let escaped = process(host, &event(LX_EV_ESCAPE, 0, 0));
    let escaped = unsafe { &*escaped };
    assert_eq!((escaped.window_start, escaped.highlight), (0, 0));
    assert_eq!(escaped.commit.len, 0, "Escape 不得重放上次 commit");

    unsafe { lx_host_destroy(host) };
}

#[test]
fn move_page_shifts_window_and_clamps() {
    let (_dir, dict) = sample_dict();
    // page_size = 1：每个候选独占一页，便于观测窗口位移。
    let cfg = config(&dict, None, 1, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "hao");
    assert_eq!(unsafe { (*frame).window_start }, 0);
    assert_eq!(
        unsafe { (*frame).candidate_count },
        1,
        "page_size=1 窗口应只含 1 个候选"
    );
    let first = unsafe { candidate_texts(frame) };

    // delta == 0：不改变状态。
    let f0 = process(host, &event(LX_EV_MOVE_PAGE, 0, 0));
    assert_eq!(unsafe { (*f0).window_start }, 0);

    // +1 翻页：window_start 前进、候选窗口内容更换、highlight 落在新窗口内。
    let f1 = process(host, &event(LX_EV_MOVE_PAGE, 0, 1));
    let lx1 = unsafe { &*f1 };
    assert_eq!(lx1.window_start, 1, "『hao』候选应≥2，足以翻到第二页");
    assert_eq!(lx1.candidate_count, 1);
    assert!(
        lx1.highlight >= lx1.window_start && lx1.highlight < lx1.window_start + lx1.candidate_count,
        "highlight 必须落在窗口内"
    );
    let second = unsafe { candidate_texts(f1) };
    assert_ne!(first, second, "翻页后候选窗口内容应改变");

    // -1 翻回第 0 页（delta 为符号扩展的 i64 二补码）。
    let minus_one = i64::from(-1i16) as u64;
    let f2 = process(host, &event(LX_EV_MOVE_PAGE, 0, minus_one));
    assert_eq!(
        unsafe { (*f2).window_start },
        0,
        "MovePage(-1) 应回到第 0 页"
    );

    // 连续 +1 走到边界。
    let mut last = 0u32;
    for _ in 0..128 {
        let f = process(host, &event(LX_EV_MOVE_PAGE, 0, 1));
        let ws = unsafe { (*f).window_start };
        if ws == last {
            break;
        }
        last = ws;
    }
    assert!(last > 0, "应能翻过至少一页（max_start ≥ 1）");

    // 边界处继续 +1 不再改变 window_start，且 highlight 仍在窗口内。
    let boundary = process(host, &event(LX_EV_MOVE_PAGE, 0, 1));
    let lb = unsafe { &*boundary };
    assert_eq!(lb.window_start, last, "边界处 +1 不应改变 window_start");
    assert!(
        lb.highlight >= lb.window_start && lb.highlight < lb.window_start + lb.candidate_count,
        "边界处 highlight 仍在窗口内"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn move_selection_tracks_window_and_keeps_highlight_visible() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 1, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "hao");
    let lx = unsafe { &*frame };
    assert_eq!(lx.highlight, 0);
    assert_eq!(lx.window_start, 0);
    let start_generation = lx.generation;

    // delta == 0：状态与 generation 均不变。
    let same = process(host, &event(LX_EV_MOVE_SELECTION, 0, 0));
    assert_eq!(unsafe { (*same).generation }, start_generation);
    assert_eq!(unsafe { (*same).highlight }, 0);

    // 连续前进：highlight 单调 +1，window_start 跟随，highlight 始终可见。
    let mut prev_highlight = 0u32;
    let mut seen_window_change = false;
    let mut boundary_generation = None;
    for _ in 0..128 {
        let f = process(host, &event(LX_EV_MOVE_SELECTION, 0, 1));
        let f = unsafe { &*f };
        assert!(
            f.highlight >= f.window_start && f.highlight < f.window_start + f.candidate_count,
            "highlight={} window_start={} count={}",
            f.highlight,
            f.window_start,
            f.candidate_count
        );
        if f.highlight == prev_highlight {
            boundary_generation = Some(f.generation);
            break;
        }
        assert_eq!(f.highlight, prev_highlight + 1, "highlight 应逐次前进");
        prev_highlight = f.highlight;
        if f.window_start > 0 {
            seen_window_change = true;
        }
    }
    assert!(seen_window_change, "page_size=1 前进应推动窗口");

    // 边界 no-op 不自增 generation。
    let g = boundary_generation.expect("应到达高亮边界");
    let again = process(host, &event(LX_EV_MOVE_SELECTION, 0, 1));
    assert_eq!(
        unsafe { (*again).generation },
        g,
        "边界 no-op 不得自增 generation"
    );
    assert_eq!(unsafe { (*again).highlight }, prev_highlight);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn learn_dir_create_process_persist_maintain_roundtrip() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let cfg = config(&dict, Some(learn.path()), 9, 0);
    let host = create_host(&cfg);

    // process：输入 + 上屏，触发学习层回调。
    let frame = feed_chars(host, "hao");
    assert!(unsafe { (*frame).candidate_count } > 0, "『hao』应有候选");
    let committed = process(host, &event(LX_EV_SPACE, 0, 0));
    assert!(
        !unsafe { read_bytes((*committed).commit) }.is_empty(),
        "Space 应上屏非空 commit"
    );

    // persist：落盘学习层（应写出文件）。
    assert_eq!(unsafe { lx_host_persist(host) }, LxStatus::Ok);

    // maintain：空闲合并快照，返回有效帧。
    let mut out: *const LxFrame = ptr::null();
    assert_eq!(unsafe { lx_host_maintain(host, 0, &mut out) }, LxStatus::Ok);
    assert!(!out.is_null());
    assert_eq!(unsafe { (*out).version }, LX_ABI_VERSION);
    assert_eq!(unsafe { (*out).size }, size_of::<LxFrame>() as u32);

    unsafe { lx_host_destroy(host) };

    // learn_dir 落盘后应非空。
    let entries: Vec<_> = std::fs::read_dir(learn.path()).unwrap().collect();
    assert!(!entries.is_empty(), "learn_dir 落盘后应非空");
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
fn space_commits_current_absolute_highlight_after_move_selection() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 1, 0);
    let host = create_host(&cfg);
    let initial = feed_chars(host, "hao");
    let first = unsafe { candidate_texts(initial) };
    let moved = process(host, &event(LX_EV_MOVE_SELECTION, 0, 1));
    assert_eq!(unsafe { (*moved).highlight }, 1);
    assert_eq!(unsafe { (*moved).window_start }, 1);
    let selected = unsafe { candidate_texts(moved) };
    assert_ne!(selected, first, "目标候选必须与 Select(0) 可区分");
    let committed = process(host, &event(LX_EV_SPACE, 0, 0));
    let commit = String::from_utf8(unsafe { read_bytes((*committed).commit) }).unwrap();
    assert_eq!(commit, selected[0]);
    assert_eq!(unsafe { (*committed).candidate_count }, 0);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn reset_empty_state_still_advances_generation_once() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict, None, 9, 0));
    let before = process(host, &event(LX_EV_MOVE_SELECTION, 0, 0));
    assert_eq!(unsafe { (*before).candidate_count }, 0);
    let mut generation = unsafe { (*before).generation };
    for _ in 0..2 {
        let reset = process(host, &event(LX_EV_RESET, 0, 0));
        let reset = unsafe { &*reset };
        assert_eq!(reset.generation, generation + 1);
        assert_eq!(
            (reset.candidate_count, reset.window_start, reset.highlight),
            (0, 0, 0)
        );
        generation = reset.generation;
    }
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

    // version 不匹配（v4 size 配未知 version）。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.version = LX_HOST_CONFIG_VERSION + 1;
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // v4 size 配 v1 version：交叉不匹配同样拒绝。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.version = LX_ABI_VERSION;
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // v2 尾部 jianpin_enabled 只接受 0 / 1。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.jianpin_enabled = 2;
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // page_size 越界。
    let cfg = config(&dict, None, 0, 0);
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // 空 dict_path。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.dict_path = empty_bytes();
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // v4 english_path 与 dict_path 同语义：相对路径 / 非 UTF-8 / 非空指针为 null 均拒绝。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.english_path = lx_bytes("english-words.tsv");
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument, "相对路径必须拒绝");

    let bad_utf8 = [0xFF_u8, 0xFE];
    let mut cfg = config(&dict, None, 9, 0);
    cfg.english_path = LxBytes {
        ptr: bad_utf8.as_ptr(),
        len: bad_utf8.len() as u32,
        _pad: 0,
    };
    assert_eq!(attempt(&cfg), LxStatus::InvalidUtf8);

    let mut cfg = config(&dict, None, 9, 0);
    cfg.english_path = LxBytes {
        ptr: ptr::null(),
        len: 4,
        _pad: 0,
    };
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // 合法绝对路径当前只做 ABI 语法校验：英语层尚未接入引擎，不检查文件是否存在。
    let mut cfg = config(&dict, None, 9, 0);
    let english = std::env::temp_dir().join("nonexistent-lingxi-english-words.tsv");
    cfg.english_path = lx_bytes(english.to_str().unwrap());
    let mut out: *mut LxHost = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(&cfg, &mut out) }, LxStatus::Ok);
    unsafe { lx_host_destroy(out) };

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

    // Use a viewport covering the direct engine list for full candidate parity.
    let cfg = config(&dict, None, 45, 0);
    let host = create_host(&cfg);
    let frame = feed_chars(host, "hao");
    let via_ffi = unsafe { candidate_texts(frame) };
    unsafe { lx_host_destroy(host) };

    assert_eq!(via_ffi, direct, "FFI 与直接引擎的候选文本应逐字节一致");
}

#[test]
fn move_page_delta_zero_and_boundary_keep_generation() {
    let (_dir, dict) = sample_dict();
    // page_size = 1：每个候选独占一页，便于观测窗口位移。
    let cfg = config(&dict, None, 1, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "hao");
    let after_input = unsafe { (*frame).generation };

    // delta == 0：窗口与 generation 均不变。
    let same = process(host, &event(LX_EV_MOVE_PAGE, 0, 0));
    assert_eq!(
        unsafe { (*same).generation },
        after_input,
        "MovePage(0) 不得自增 generation"
    );
    assert_eq!(unsafe { (*same).window_start }, 0);

    // 连续 +1 走到右边界。
    let mut last = unsafe { (*frame).window_start };
    let mut boundary_generation = after_input;
    for _ in 0..128 {
        let f = process(host, &event(LX_EV_MOVE_PAGE, 0, 1));
        let ws = unsafe { (*f).window_start };
        if ws == last {
            boundary_generation = unsafe { (*f).generation };
            break;
        }
        last = ws;
    }
    assert!(last > 0, "应至少翻过一页（max_start ≥ 1）");

    // 边界处继续 +1：window_start 与 generation 均不变。
    let boundary = process(host, &event(LX_EV_MOVE_PAGE, 0, 1));
    assert_eq!(
        unsafe { (*boundary).window_start },
        last,
        "边界处 +1 不应改变 window_start"
    );
    assert_eq!(
        unsafe { (*boundary).generation },
        boundary_generation,
        "边界 no-op 不得自增 generation"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn reset_preserves_session_id_and_generation() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let frame = feed_chars(host, "hao");
    let before = unsafe { &*frame };
    let session_id = before.session_id;
    let generation = before.generation;
    assert!(
        generation > 0,
        "非空输入后 generation 应已自增，实际 {generation}"
    );

    // Reset：非空状态视为变化 ⇒ generation 自增；帧仍带当前 session_id / generation。
    let reset = process(host, &event(LX_EV_RESET, 0, 0));
    let reset = unsafe { &*reset };
    assert_eq!(reset.session_id, session_id, "Reset 帧应保留 session_id");
    assert_eq!(
        reset.generation,
        generation.wrapping_add(1),
        "非空状态 Reset 应自增 generation"
    );
    assert_eq!(reset.candidate_count, 0, "Reset 后无候选");
    assert_eq!(reset.window_start, 0, "Reset 后 nav 复位");
    assert_eq!(reset.highlight, 0, "Reset 后高亮复位");

    unsafe { lx_host_destroy(host) };
}

#[test]
fn empty_candidates_navigation_is_noop() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    // 未输入任何按键：候选为空，导航不得自增 generation（generation 初值 0）。
    let sel = process(host, &event(LX_EV_MOVE_SELECTION, 0, 1));
    let sel = unsafe { &*sel };
    assert_eq!(sel.candidate_count, 0, "空候选下应无候选");
    assert_eq!(
        sel.generation, 0,
        "空候选 MoveSelection 不得自增 generation"
    );
    assert_eq!(sel.highlight, 0, "空候选 MoveSelection 后 highlight 为 0");
    assert_eq!(
        sel.window_start, 0,
        "空候选 MoveSelection 后 window_start 为 0"
    );

    let page = process(host, &event(LX_EV_MOVE_PAGE, 0, 1));
    let page = unsafe { &*page };
    assert_eq!(page.candidate_count, 0, "空候选下应无候选");
    assert_eq!(page.generation, 0, "空候选 MovePage 不得自增 generation");
    assert_eq!(page.window_start, 0, "空候选 MovePage 后 window_start 为 0");
    assert_eq!(page.highlight, 0, "空候选 MovePage 后 highlight 为 0");

    unsafe { lx_host_destroy(host) };
}

// === settings UI Task 6：运行时设置 setter、只读快照、词库 / 方案信息（2026-10-21）===

use ffi::abi::{
    LX_DICTIONARY_INFO_VERSION, LX_FUZZY_IN_ING, LX_FUZZY_Z_ZH, LX_LEARNING_STATISTICS_VERSION,
    LX_PAGE_SIZE_LIMIT, LX_SCHEME_INFO_VERSION, LX_SETTINGS_VERSION, LxDictionaryInfo,
    LxHostSettings, LxLearningStatistics, LxSchemeInfo,
};
use ffi::host::{
    lx_host_dictionary_info, lx_host_learning_statistics, lx_host_scheme_info,
    lx_host_set_fuzzy_mask, lx_host_set_learning_enabled, lx_host_set_max_candidates,
    lx_host_set_page_size, lx_host_settings,
};

/// 读一次设置快照；断言成功。
fn read_settings(host: *mut LxHost) -> LxHostSettings {
    let mut out = LxHostSettings {
        size: size_of::<LxHostSettings>() as u32,
        version: LX_SETTINGS_VERSION,
        scheme: 0,
        jianpin_enabled: 0,
        page_size: 0,
        max_candidates: 0,
        fuzzy_mask: 0,
        learning_enabled: 0,
        runtime_mutable_mask: 0,
        restart_required_mask: 0,
        reserved0: 0,
        reserved1: 0,
    };
    assert_eq!(unsafe { lx_host_settings(host, &mut out) }, LxStatus::Ok);
    out
}

fn read_statistics(host: *mut LxHost) -> LxLearningStatistics {
    let mut out = LxLearningStatistics {
        size: size_of::<LxLearningStatistics>() as u32,
        version: LX_LEARNING_STATISTICS_VERSION,
        learning_enabled: 0,
        statistics_clear_pending: 0,
        user_words: 0,
        counts: 0,
        ngrams: 0,
        tick: 0,
        dropped_entries: 0,
        skipped_lines: 0,
        blocked_files: 0,
        corrupt_files: 0,
    };
    assert_eq!(
        unsafe { lx_host_learning_statistics(host, &mut out) },
        LxStatus::Ok
    );
    out
}

fn read_dictionary_info(host: *mut LxHost) -> (LxDictionaryInfo, String) {
    let mut out = LxDictionaryInfo {
        size: size_of::<LxDictionaryInfo>() as u32,
        version: LX_DICTIONARY_INFO_VERSION,
        entry_count: 0,
        key_count: 0,
        has_language_model: 0,
        has_learner: 0,
        dict_path: empty_bytes(),
    };
    assert_eq!(
        unsafe { lx_host_dictionary_info(host, &mut out) },
        LxStatus::Ok
    );
    // 借用只在本次调用返回后、下一次调用开始前有效，必须立刻复制。
    let path = String::from_utf8(unsafe { read_bytes(out.dict_path) }).unwrap();
    (out, path)
}

fn read_scheme_info(host: *mut LxHost, code: u32) -> (LxStatus, Option<LxSchemeInfo>) {
    let mut out = LxSchemeInfo {
        size: size_of::<LxSchemeInfo>() as u32,
        version: LX_SCHEME_INFO_VERSION,
        code: 0,
        reserved0: 0,
        protocol_key: empty_bytes(),
    };
    let status = unsafe { lx_host_scheme_info(host, code, &mut out) };
    (status, (status == LxStatus::Ok).then_some(out))
}

#[test]
fn settings_snapshot_reflects_create_config() {
    let (_dir, dict) = sample_dict();
    let mut cfg = config(&dict, None, 7, 3);
    cfg.fuzzy_mask = LX_FUZZY_Z_ZH;
    cfg.jianpin_enabled = 0;
    let host = create_host(&cfg);

    let settings = read_settings(host);
    assert_eq!(settings.size, size_of::<LxHostSettings>() as u32);
    assert_eq!(settings.version, LX_SETTINGS_VERSION);
    assert_eq!(settings.scheme, 3, "microsoft 方案的冻结编码");
    assert_eq!(settings.jianpin_enabled, 0);
    assert_eq!(settings.page_size, 7);
    assert_eq!(settings.max_candidates, 64, "v3 默认候选上限");
    assert_eq!(settings.fuzzy_mask, LX_FUZZY_Z_ZH);
    assert_eq!(settings.learning_enabled, 1, "引擎默认开启学习");
    assert_ne!(
        settings.runtime_mutable_mask & ffi::abi::LX_SETTING_PAGE_SIZE,
        0
    );
    assert_ne!(
        settings.restart_required_mask & ffi::abi::LX_SETTING_DICT_PATH,
        0
    );
    assert_eq!(
        settings.runtime_mutable_mask & settings.restart_required_mask,
        0,
        "两组掩码不得重叠"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn settings_snapshot_rejects_bad_out_header_without_writing() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let mut out = LxHostSettings {
        size: 8,
        version: LX_SETTINGS_VERSION,
        scheme: 9,
        jianpin_enabled: 9,
        page_size: 9,
        max_candidates: 9,
        fuzzy_mask: 9,
        learning_enabled: 9,
        runtime_mutable_mask: 9,
        restart_required_mask: 9,
        reserved0: 9,
        reserved1: 9,
    };
    assert_eq!(
        unsafe { lx_host_settings(host, &mut out) },
        LxStatus::InvalidArgument,
        "size 不符必须拒绝"
    );
    assert_eq!(out.page_size, 9, "失败时不得写入任何字段");

    out.size = size_of::<LxHostSettings>() as u32;
    out.version = 99;
    assert_eq!(
        unsafe { lx_host_settings(host, &mut out) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_settings(host, ptr::null_mut()) },
        LxStatus::InvalidArgument
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_page_size_rewindows_and_rejects_out_of_range() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    assert_eq!(unsafe { lx_host_set_page_size(host, 2) }, LxStatus::Ok);
    let frame = feed_chars(host, "hao");
    assert_eq!(unsafe { (*frame).candidate_count }, 2, "新窗口立即生效");
    assert_eq!(read_settings(host).page_size, 2);

    // 越界（0、65）与 null 句柄都不改状态。
    assert_eq!(
        unsafe { lx_host_set_page_size(host, 0) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_set_page_size(host, LX_PAGE_SIZE_LIMIT + 1) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_set_page_size(ptr::null_mut(), 9) },
        LxStatus::InvalidArgument
    );
    assert_eq!(read_settings(host).page_size, 2);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_fuzzy_mask_enables_fuzzy_candidates_and_rejects_unknown_bits() {
    let (_dir, dict) = sample_dict();
    // Two missing h keys exceed the one-edit correction budget, isolating fuzzy matching.
    std::fs::write(&dict, "宗族\tzong zu\t8000\n种竹\tzhong zhu\t4000\n").unwrap();
    let mut cfg = config(&dict, None, 9, 0);
    cfg.jianpin_enabled = 0;
    let host = create_host(&cfg);

    // Baseline: only the exact two-syllable word is available.
    let baseline = feed_chars(host, "zongzu");
    let baseline_texts = unsafe { candidate_texts(baseline) };
    assert!(
        baseline_texts.iter().any(|t| t == "宗族"),
        "zongzu 必须命中精确词条「宗族」：{baseline_texts:?}"
    );
    assert!(
        !baseline_texts.iter().any(|t| t == "种竹"),
        "未开模糊音时 zongzu 不得命中 zhong zhu 词条：{baseline_texts:?}"
    );
    process(host, &event(LX_EV_RESET, 0, 0));

    assert_eq!(
        unsafe { lx_host_set_fuzzy_mask(host, LX_FUZZY_Z_ZH) },
        LxStatus::Ok
    );
    assert_eq!(read_settings(host).fuzzy_mask, LX_FUZZY_Z_ZH);
    let fuzzy = feed_chars(host, "zongzu");
    let fuzzy_texts = unsafe { candidate_texts(fuzzy) };
    assert!(
        fuzzy_texts.iter().any(|t| t == "种竹"),
        "z_zh 模糊音必须让 zongzu 命中 zhong zhu 词条：{fuzzy_texts:?}"
    );
    process(host, &event(LX_EV_RESET, 0, 0));

    // An unrelated fuzzy rule must not admit either missing h.
    assert_eq!(
        unsafe { lx_host_set_fuzzy_mask(host, LX_FUZZY_IN_ING) },
        LxStatus::Ok
    );
    assert_eq!(read_settings(host).fuzzy_mask, LX_FUZZY_IN_ING);
    let unrelated = feed_chars(host, "zongzu");
    let unrelated_texts = unsafe { candidate_texts(unrelated) };
    assert!(
        !unrelated_texts.iter().any(|t| t == "种竹"),
        "in_ing 不得让 zongzu 命中 zhong zhu：{unrelated_texts:?}"
    );
    process(host, &event(LX_EV_RESET, 0, 0));

    // 复位为 z_zh，供后面的未定义位断言使用。
    assert_eq!(
        unsafe { lx_host_set_fuzzy_mask(host, LX_FUZZY_Z_ZH) },
        LxStatus::Ok
    );
    assert_eq!(read_settings(host).fuzzy_mask, LX_FUZZY_Z_ZH);

    // 未定义位必须拒绝，且不改状态。
    assert_eq!(
        unsafe { lx_host_set_fuzzy_mask(host, LX_FUZZY_Z_ZH | (1 << 20)) },
        LxStatus::InvalidArgument
    );
    assert_eq!(read_settings(host).fuzzy_mask, LX_FUZZY_Z_ZH);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_max_candidates_updates_settings_and_validates_range() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    assert_eq!(unsafe { lx_host_set_max_candidates(host, 5) }, LxStatus::Ok);
    assert_eq!(read_settings(host).max_candidates, 5);

    assert_eq!(
        unsafe { lx_host_set_max_candidates(host, 0) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_set_max_candidates(host, ffi::abi::LX_MAX_CANDIDATES_LIMIT + 1) },
        LxStatus::InvalidArgument
    );
    assert_eq!(read_settings(host).max_candidates, 5);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_learning_enabled_toggles_statistics_flag() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let cfg = config(&dict, Some(learn.path()), 9, 0);
    let host = create_host(&cfg);

    assert_eq!(read_statistics(host).learning_enabled, 1);
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host, 0) },
        LxStatus::Ok
    );
    assert_eq!(read_settings(host).learning_enabled, 0);
    assert_eq!(read_statistics(host).learning_enabled, 0);

    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host, 2) },
        LxStatus::InvalidArgument,
        "只接受 0 / 1"
    );
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(ptr::null_mut(), 1) },
        LxStatus::InvalidArgument
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn learning_statistics_are_read_only_and_count_commits() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let cfg = config(&dict, Some(learn.path()), 9, 0);
    let host = create_host(&cfg);

    let before = read_statistics(host);
    assert_eq!(before.size, size_of::<LxLearningStatistics>() as u32);
    assert_eq!(before.learning_enabled, 1);
    assert_eq!(before.user_words, 0, "新 learner 没有用户词");
    let _ = read_statistics(host);
    assert_eq!(read_statistics(host).tick, before.tick, "查询不得推进 tick");

    feed_chars(host, "hao");
    process(host, &event(LX_EV_SPACE, 0, 0));
    let after = read_statistics(host);
    assert_eq!(after.tick, before.tick + 1, "一次正向上屏推进一个 tick");
    assert!(after.counts >= 1, "上屏后热度表至少一条");

    unsafe { lx_host_destroy(host) };
}

#[test]
fn learning_statistics_without_learner_reports_zeros() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let stats = read_statistics(host);
    assert_eq!(stats.learning_enabled, 1, "引擎开关仍是开");
    assert_eq!(
        (stats.user_words, stats.counts, stats.ngrams, stats.tick),
        (0, 0, 0, 0),
        "没有 learner 时不得凭空造数"
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn dictionary_info_reports_created_bundle() {
    let (_dir, dict) = sample_dict();
    let learn = tempfile::tempdir().unwrap();
    let cfg = config(&dict, Some(learn.path()), 9, 0);
    let host = create_host(&cfg);

    let (info, path) = read_dictionary_info(host);
    assert_eq!(info.version, LX_DICTIONARY_INFO_VERSION);
    assert_eq!(path, dict.to_str().unwrap(), "必须回传创建时的绝对路径");
    assert!(info.entry_count > 0);
    assert!(info.key_count > 0 && info.key_count <= info.entry_count);
    assert_eq!(info.has_language_model, 0, "样例 TSV 词库无语言模型");
    assert_eq!(info.has_learner, 1);

    unsafe { lx_host_destroy(host) };
}

#[test]
fn scheme_info_covers_every_frozen_code() {
    let (_dir, dict) = sample_dict();
    let cfg = config(&dict, None, 9, 0);
    let host = create_host(&cfg);

    let expected = [
        "quanpin",
        "xiaohe",
        "ziranma",
        "microsoft",
        "sogou",
        "abc",
        "jiajia",
        "ziguang",
        "ninekey",
    ];
    for (code, name) in expected.iter().enumerate() {
        let (status, info) = read_scheme_info(host, code as u32);
        assert_eq!(status, LxStatus::Ok, "code {code} 必须可读");
        let info = info.unwrap();
        assert_eq!(info.code, code as u32);
        let key = String::from_utf8(unsafe { read_bytes(info.protocol_key) }).unwrap();
        assert_eq!(&key, name);
    }

    assert_eq!(
        read_scheme_info(host, 99u32).0,
        LxStatus::InvalidArgument,
        "越界 code 99 必须拒绝"
    );
    assert_eq!(
        read_scheme_info(ptr::null_mut(), 0).0,
        LxStatus::InvalidArgument
    );

    unsafe { lx_host_destroy(host) };
}

#[test]
fn create_accepts_legacy_v1_and_v2_configs() {
    let (_dir, dict) = sample_dict();
    let path = dict.to_str().unwrap();

    // v1：48 字节，无尾部字段，version == LX_ABI_VERSION。
    #[repr(C)]
    struct ConfigV1 {
        size: u32,
        version: u32,
        dict_path: LxBytes,
        learn_dir: LxBytes,
        page_size: u32,
        scheme: u32,
    }
    let v1 = ConfigV1 {
        size: size_of::<ConfigV1>() as u32,
        version: LX_ABI_VERSION,
        dict_path: lx_bytes(path),
        learn_dir: empty_bytes(),
        page_size: 9,
        scheme: 0,
    };
    assert_eq!(size_of::<ConfigV1>(), 48);
    let host = create_host(ptr::from_ref(&v1).cast::<LxHostConfig>());
    let settings = read_settings(host);
    assert_eq!(settings.jianpin_enabled, 1, "v1 旧语义：简拼开");
    assert_eq!(settings.max_candidates, 64, "v1 缺省候选上限");
    assert_eq!(settings.fuzzy_mask, 0, "v1 无模糊音");
    unsafe { lx_host_destroy(host) };

    // v2：56 字节，尾部只有 jianpin_enabled。
    #[repr(C)]
    struct ConfigV2 {
        size: u32,
        version: u32,
        dict_path: LxBytes,
        learn_dir: LxBytes,
        page_size: u32,
        scheme: u32,
        jianpin_enabled: u32,
    }
    let v2 = ConfigV2 {
        size: size_of::<ConfigV2>() as u32,
        version: ffi::abi::LX_HOST_CONFIG_VERSION_V2,
        dict_path: lx_bytes(path),
        learn_dir: empty_bytes(),
        page_size: 9,
        scheme: 0,
        jianpin_enabled: 0,
    };
    assert_eq!(size_of::<ConfigV2>(), 56);
    let host = create_host(ptr::from_ref(&v2).cast::<LxHostConfig>());
    let settings = read_settings(host);
    assert_eq!(settings.jianpin_enabled, 0);
    assert_eq!(settings.max_candidates, 64);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn legacy_track_a_layouts_are_frozen() {
    assert_eq!(size_of::<LxEvent>(), 40);
    assert_eq!(align_of::<LxEvent>(), 8);
    assert_eq!(size_of::<LxFrame>(), 136);
    assert_eq!(align_of::<LxFrame>(), 8);
    assert_eq!(size_of::<LxHostConfig>(), 112);
    assert_eq!(align_of::<LxHostConfig>(), 8);
}
