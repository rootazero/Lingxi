//! Task 2d 宿主 ABI 集成测试：create / process / persist / maintain / destroy，
//! 以及 FFI 与直接 `Engine` 的 L1 候选一致性。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::size_of;
use core::ptr;
use std::path::{Path, PathBuf};

use engine::testkit::SAMPLE_TSV;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_EV_ESCAPE, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_RESET,
    LX_EV_SPACE, LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame, LxHostConfig, LxStatus,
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
        version: LX_HOST_CONFIG_VERSION,
        dict_path: lx_bytes(dict),
        learn_dir: match learn {
            Some(dir) => lx_bytes(dir.to_str().unwrap()),
            None => empty_bytes(),
        },
        page_size,
        scheme,
        jianpin_enabled: 1,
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

    // version 不匹配（v2 size 配未知 version）。
    let mut cfg = config(&dict, None, 9, 0);
    cfg.version = LX_HOST_CONFIG_VERSION + 1;
    assert_eq!(attempt(&cfg), LxStatus::InvalidArgument);

    // v2 size 配 v1 version：交叉不匹配同样拒绝。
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
