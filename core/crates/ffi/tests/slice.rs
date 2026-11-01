//! Task 4：`lx_host_query_slice` / `lx_host_set_view` 的精确切片、拒绝顺序与借用契约。
//!
//! 所有断言只比较**当次成功调用内**复制出的拥有型快照；任何后续同 handle 调用之后
//! 都不再解引用之前返回的指针（借用到下一次调用开始前即终止）。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use core::mem::size_of;
use core::ptr;
use std::path::{Path, PathBuf};

use engine::testkit::SAMPLE_TSV;
use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent};
use ffi::abi::{
    LX_ABI_VERSION, LX_EV_CHAR, LX_EV_ESCAPE, LX_EV_MOVE_SELECTION, LX_EV_SELECT,
    LX_HOST_CONFIG_VERSION, LxBytes, LxEvent, LxFrame, LxHostConfig, LxSliceRequest, LxSliceResult,
    LxStatus, LxViewRequest,
};
use ffi::host::{
    LxHost, lx_host_create, lx_host_destroy, lx_host_process, lx_host_query_slice, lx_host_set_view,
};

fn sample_dict() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("sample.tsv");
    std::fs::write(&path, SAMPLE_TSV).unwrap();
    (dir, path)
}

fn config(dict: &Path) -> LxHostConfig {
    let dict = dict.to_str().unwrap();
    LxHostConfig {
        size: size_of::<LxHostConfig>() as u32,
        version: LX_HOST_CONFIG_VERSION,
        dict_path: LxBytes {
            ptr: dict.as_ptr(),
            len: dict.len() as u32,
            _pad: 0,
        },
        learn_dir: LxBytes {
            ptr: ptr::null(),
            len: 0,
            _pad: 0,
        },
        page_size: 9,
        scheme: 0,
        jianpin_enabled: 1,
        max_candidates: ffi::abi::LX_MAX_CANDIDATES_LIMIT,
        fuzzy_mask: 0,
        reserved0: 0,
        reserved1: 0,
        english_path: LxBytes {
            ptr: ptr::null(),
            len: 0,
            _pad: 0,
        },
        emoji_path: LxBytes {
            ptr: ptr::null(),
            len: 0,
            _pad: 0,
        },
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

fn slice_req(generation: u64, start: u32, limit: u32) -> LxSliceRequest {
    LxSliceRequest {
        size: size_of::<LxSliceRequest>() as u32,
        version: LX_ABI_VERSION,
        expected_generation: generation,
        start,
        limit,
        flags: 0,
        reserved0: 0,
    }
}

fn view_req(generation: u64, start: u32, highlight: u32) -> LxViewRequest {
    LxViewRequest {
        size: size_of::<LxViewRequest>() as u32,
        version: LX_ABI_VERSION,
        expected_generation: generation,
        start,
        highlight,
        flags: 0,
        reserved0: 0,
    }
}

/// 成功调用内立即复制的切片快照。
#[derive(Clone, Debug, PartialEq, Eq)]
struct SliceSnap {
    size: u32,
    version: u32,
    generation: u64,
    session_id: u64,
    total: u32,
    actual_start: u32,
    count: u32,
    has_more: u32,
    items_null: bool,
    texts: Vec<String>,
}

/// 成功调用内立即复制的帧快照（只取本 task 关心的字段）。
#[derive(Clone, Debug, PartialEq, Eq)]
struct FrameSnap {
    generation: u64,
    window_start: u32,
    highlight: u32,
    candidate_count: u32,
    has_more: u32,
    commit: Vec<u8>,
    preedit: Vec<String>,
    texts: Vec<String>,
}

unsafe fn bytes(ptr: *const u8, len: u32) -> Vec<u8> {
    if len == 0 {
        return Vec::new();
    }
    assert!(!ptr.is_null());
    unsafe { core::slice::from_raw_parts(ptr, len as usize) }.to_vec()
}

unsafe fn copy_slice(result: *const LxSliceResult) -> SliceSnap {
    let r = unsafe { &*result };
    let texts = if r.count == 0 {
        Vec::new()
    } else {
        unsafe { core::slice::from_raw_parts(r.items, r.count as usize) }
            .iter()
            .map(|c| String::from_utf8(unsafe { bytes(c.text.ptr, c.text.len) }).unwrap())
            .collect()
    };
    SliceSnap {
        size: r.size,
        version: r.version,
        generation: r.generation,
        session_id: r.session_id,
        total: r.total,
        actual_start: r.actual_start,
        count: r.count,
        has_more: r.has_more,
        items_null: r.items.is_null(),
        texts,
    }
}

unsafe fn copy_frame(frame: *const LxFrame) -> FrameSnap {
    let f = unsafe { &*frame };
    let texts = if f.candidate_count == 0 {
        Vec::new()
    } else {
        unsafe { core::slice::from_raw_parts(f.candidates_ptr, f.candidate_count as usize) }
            .iter()
            .map(|c| String::from_utf8(unsafe { bytes(c.text.ptr, c.text.len) }).unwrap())
            .collect()
    };
    let preedit = if f.preedit_count == 0 {
        Vec::new()
    } else {
        unsafe { core::slice::from_raw_parts(f.preedit_ptr, f.preedit_count as usize) }
            .iter()
            .map(|p| String::from_utf8(unsafe { bytes(p.text.ptr, p.text.len) }).unwrap())
            .collect()
    };
    FrameSnap {
        generation: f.generation,
        window_start: f.window_start,
        highlight: f.highlight,
        candidate_count: f.candidate_count,
        has_more: f.has_more,
        commit: unsafe { bytes(f.commit.ptr, f.commit.len) },
        preedit,
        texts,
    }
}

fn create_host(cfg: &LxHostConfig) -> *mut LxHost {
    let mut out: *mut LxHost = ptr::null_mut();
    assert_eq!(unsafe { lx_host_create(cfg, &mut out) }, LxStatus::Ok);
    assert!(!out.is_null());
    out
}

fn process(host: *mut LxHost, ev: &LxEvent) -> FrameSnap {
    let mut out: *const LxFrame = ptr::null();
    assert_eq!(unsafe { lx_host_process(host, ev, &mut out) }, LxStatus::Ok);
    unsafe { copy_frame(out) }
}

fn feed(host: *mut LxHost, keys: &str) -> FrameSnap {
    let mut last = None;
    for b in keys.bytes() {
        last = Some(process(host, &event(LX_EV_CHAR, u64::from(b), 0)));
    }
    last.unwrap()
}

fn refresh(host: *mut LxHost) -> FrameSnap {
    process(host, &event(LX_EV_MOVE_SELECTION, 0, 0))
}

fn query(host: *mut LxHost, req: &LxSliceRequest) -> Result<SliceSnap, LxStatus> {
    let sentinel = ptr::NonNull::<LxSliceResult>::dangling()
        .as_ptr()
        .cast_const();
    let mut out = sentinel;
    match unsafe { lx_host_query_slice(host, req, &mut out) } {
        LxStatus::Ok => {
            assert_ne!(out, sentinel);
            Ok(unsafe { copy_slice(out) })
        }
        status => {
            assert_eq!(out, sentinel, "失败调用不得写 out_slice");
            Err(status)
        }
    }
}

fn set_view(host: *mut LxHost, req: &LxViewRequest) -> Result<FrameSnap, LxStatus> {
    let sentinel = ptr::NonNull::<LxFrame>::dangling().as_ptr().cast_const();
    let mut out = sentinel;
    match unsafe { lx_host_set_view(host, req, &mut out) } {
        LxStatus::Ok => {
            assert_ne!(out, sentinel);
            Ok(unsafe { copy_frame(out) })
        }
        status => {
            assert_eq!(out, sentinel, "失败调用不得写 out_frame");
            Err(status)
        }
    }
}

/// 直接 `Engine` 的同组成完整候选表，作为 FFI 结果的独立参照。
fn engine_texts(dict: &Path, keys: &str) -> Vec<String> {
    let base = Base::open(dict).unwrap();
    let mut engine = Engine::new(base, EngineConfig::new(InputScheme::QuanPin));
    for b in keys.bytes() {
        engine.handle(KeyEvent::Char(b));
    }
    engine
        .candidates(0, usize::MAX)
        .iter()
        .map(|c| engine.resolve(&c.text).to_owned())
        .collect()
}

#[test]
fn query_tail_is_exact() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let frame = feed(host, "hao");
    let all = engine_texts(&dict, "hao");
    let total = u32::try_from(all.len()).unwrap();
    assert!(total >= 3, "fixture 需要至少 3 个候选，实际 {total}");
    let generation = frame.generation;

    for (start, limit) in [
        (0, 1),
        (0, 45),
        (1, 1),
        (1, 2),
        (total - 1, 1),
        (total - 1, 45),
    ] {
        let snap = query(host, &slice_req(generation, start, limit)).unwrap();
        let count = limit.min(total - start);
        assert_eq!(
            (snap.size, snap.version, snap.generation, snap.session_id),
            (56, LX_ABI_VERSION, generation, 0)
        );
        assert_eq!(
            (snap.total, snap.actual_start, snap.count, snap.has_more),
            (total, start, count, u32::from(start + count < total)),
            "start={start} limit={limit}"
        );
        assert_eq!(
            snap.texts,
            all[start as usize..(start + count) as usize].to_vec()
        );
        assert!(!snap.items_null);
    }

    // start == total：空尾，不回拉。
    let tail = query(host, &slice_req(generation, total, 45)).unwrap();
    assert_eq!(
        (
            tail.actual_start,
            tail.count,
            tail.has_more,
            tail.items_null
        ),
        (total, 0, 0, true)
    );

    // query 不推进 generation、不改展示状态。
    let after = refresh(host);
    assert_eq!(after.generation, generation);
    assert_eq!((after.window_start, after.highlight), (0, 0));
    assert_eq!(after.texts, frame.texts);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn query_empty_composition_returns_empty_tail_only_at_zero() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let generation = refresh(host).generation;
    let empty = query(host, &slice_req(generation, 0, 1)).unwrap();
    assert_eq!(
        (
            empty.total,
            empty.actual_start,
            empty.count,
            empty.has_more,
            empty.items_null
        ),
        (0, 0, 0, 0, true)
    );
    assert_eq!(
        query(host, &slice_req(generation, 1, 1)),
        Err(LxStatus::InvalidArgument)
    );
    unsafe { lx_host_destroy(host) };
}

#[test]
fn frozen_navigation_does_not_move_selected_expression() {
    use ffi::abi::{LX_CAND_KIND_PERSONAL_EXPRESSION, LX_CAND_SOURCE_OWNED};
    for (raw, reading, text) in [
        ("haohao", "hao hao", "好好"),
        ("hh", "hao hao", "好好"),
        ("haoha", "hao hao", "好好"),
        (
            "haohaohaohaohaohaohaohaohao",
            "hao hao hao hao hao hao hao hao hao",
            "好好好好好好好好好",
        ),
    ] {
        let (dir, dict) = sample_dict();
        std::fs::write(&dict, "好\thao\t100\n").unwrap();
        let learn = dir.path().join("learn");
        std::fs::create_dir(&learn).unwrap();
        std::fs::write(
            learn.join("expressions-v1.tsv"),
            format!("# learning v1 tick=1\n{reading}\t{text}\t1\t1\n"),
        )
        .unwrap();
        let path = learn.to_str().unwrap();
        let mut cfg = config(&dict);
        cfg.learn_dir = LxBytes {
            ptr: path.as_ptr(),
            len: path.len() as u32,
            _pad: 0,
        };
        let host = create_host(&cfg);
        let frame = feed(host, raw);
        let generation = frame.generation;
        let request = slice_req(generation, 0, 45);
        let mut result = ptr::null();
        assert_eq!(
            unsafe { lx_host_query_slice(host, &request, &mut result) },
            LxStatus::Ok
        );
        let snap = unsafe { copy_slice(result) };
        let at = snap.texts.iter().position(|value| value == text).unwrap();
        let item = unsafe { &*(*result).items.add(at) };
        assert_eq!(item.kind, LX_CAND_KIND_PERSONAL_EXPRESSION, "{raw}");
        assert_eq!(item.source, LX_CAND_SOURCE_OWNED);
        assert_eq!(item.flags, 0);
        let mut view = ptr::null();
        assert_eq!(
            unsafe { lx_host_set_view(host, &view_req(generation, 0, at as u32), &mut view) },
            LxStatus::Ok
        );
        let view = unsafe { copy_frame(view) };
        assert!(view.generation >= generation);
        assert_eq!(view.highlight, at as u32);
        let request = slice_req(view.generation, 0, 45);
        assert_eq!(query(host, &request).unwrap().texts, snap.texts);
        let selected = process(host, &event(LX_EV_SELECT, at as u64, 0));
        assert_eq!(selected.commit, text.as_bytes());
        assert_eq!(query(host, &request), Err(LxStatus::StaleResult));
        assert_eq!(unsafe { ffi::host::lx_host_persist(host) }, LxStatus::Ok);
        let persisted = std::fs::read_to_string(learn.join("expressions-v1.tsv")).unwrap();
        assert!(
            persisted.contains(&format!("{reading}\t{text}\t2\t2\n")),
            "{persisted}"
        );
        unsafe { lx_host_destroy(host) };
    }
}

#[test]
fn query_rejections_follow_structure_generation_range_order() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let frame = feed(host, "hao");
    let generation = frame.generation;
    let total = query(host, &slice_req(generation, 0, 1)).unwrap().total;

    let invalid = LxStatus::InvalidArgument;
    let stale = LxStatus::StaleResult;
    let cases = [
        (slice_req(generation, 0, 0), invalid),
        (slice_req(generation, 0, 46), invalid),
        (slice_req(generation, total + 1, 1), invalid),
        (slice_req(generation, u32::MAX, 45), invalid),
        (slice_req(generation + 1, 0, 1), stale),
        (slice_req(generation.wrapping_sub(1), 0, 1), stale),
        // 结构先于 generation：limit 非法 + stale ⇒ InvalidArgument。
        (slice_req(generation + 1, 0, 46), invalid),
        // generation 先于范围：stale + 越界 ⇒ StaleResult。
        (slice_req(generation + 1, u32::MAX, 1), stale),
        (
            LxSliceRequest {
                flags: 1,
                ..slice_req(generation, 0, 1)
            },
            invalid,
        ),
        (
            LxSliceRequest {
                reserved0: 1,
                ..slice_req(generation, 0, 1)
            },
            invalid,
        ),
        (
            LxSliceRequest {
                version: 2,
                ..slice_req(generation, 0, 1)
            },
            invalid,
        ),
        (
            LxSliceRequest {
                size: 31,
                ..slice_req(generation, 0, 1)
            },
            invalid,
        ),
    ];
    for (req, status) in &cases {
        assert_eq!(query(host, req), Err(*status), "{req:?}");
    }

    // 所有拒绝都无逻辑副作用。
    let after = refresh(host);
    assert_eq!(after.generation, generation);
    assert_eq!(after.texts, frame.texts);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn null_and_short_arguments_are_rejected_before_dereference() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let generation = feed(host, "hao").generation;
    let req = slice_req(generation, 0, 1);
    let view = view_req(generation, 0, 0);
    let mut slice_out: *const LxSliceResult = ptr::null();
    let mut frame_out: *const LxFrame = ptr::null();
    unsafe {
        assert_eq!(
            lx_host_query_slice(ptr::null_mut(), &req, &mut slice_out),
            LxStatus::InvalidArgument
        );
        assert_eq!(
            lx_host_query_slice(host, ptr::null(), &mut slice_out),
            LxStatus::InvalidArgument
        );
        assert_eq!(
            lx_host_query_slice(host, &req, ptr::null_mut()),
            LxStatus::InvalidArgument
        );
        assert_eq!(
            lx_host_set_view(ptr::null_mut(), &view, &mut frame_out),
            LxStatus::InvalidArgument
        );
        assert_eq!(
            lx_host_set_view(host, ptr::null(), &mut frame_out),
            LxStatus::InvalidArgument
        );
        assert_eq!(
            lx_host_set_view(host, &view, ptr::null_mut()),
            LxStatus::InvalidArgument
        );
        // 只提供 4 字节、声明 size 偏小：不得越过首 u32 读取。
        let short: [u32; 1] = [8];
        assert_eq!(
            lx_host_query_slice(host, short.as_ptr().cast(), &mut slice_out),
            LxStatus::InvalidArgument
        );
        assert_eq!(
            lx_host_set_view(host, short.as_ptr().cast(), &mut frame_out),
            LxStatus::InvalidArgument
        );
    }
    assert!(slice_out.is_null() && frame_out.is_null());
    assert_eq!(refresh(host).generation, generation);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_view_rejects_not_clamps() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let frame = feed(host, "hao");
    let generation = frame.generation;
    let total = query(host, &slice_req(generation, 0, 1)).unwrap().total;
    assert!(total >= 2);

    let invalid = LxStatus::InvalidArgument;
    let cases = [
        (view_req(generation, total, total - 1), invalid),
        (view_req(generation, total - 1, total), invalid),
        (view_req(generation, 1, 0), invalid),
        (view_req(generation, 0, total), invalid),
        (view_req(generation, u32::MAX, u32::MAX), invalid),
        (view_req(generation, 0, u32::MAX), invalid),
        (view_req(generation + 1, 0, 0), LxStatus::StaleResult),
        (view_req(generation + 1, u32::MAX, 0), LxStatus::StaleResult),
        (
            LxViewRequest {
                flags: 1,
                ..view_req(generation + 1, 0, 0)
            },
            invalid,
        ),
        (
            LxViewRequest {
                reserved0: 1,
                ..view_req(generation, 0, 0)
            },
            invalid,
        ),
    ];
    for (req, status) in &cases {
        assert_eq!(set_view(host, req), Err(*status), "{req:?}");
    }
    let after = refresh(host);
    assert_eq!(after, frame, "拒绝不得 clamp 或改变展示状态");
    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_view_changes_once_and_same_tuple_is_stable() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let frame = feed(host, "hao");
    let before_generation = frame.generation;
    let all = query(host, &slice_req(before_generation, 0, 45)).unwrap();
    let total = all.total;

    // 同 tuple（当前 0/0）：成功但不推进。
    let same_view = set_view(host, &view_req(before_generation, 0, 0)).unwrap();
    assert_eq!(same_view.generation, before_generation);
    assert!(same_view.commit.is_empty());

    // exact start=1、highlight=total-1：推进一次，不对齐、不回拉。
    let changed_view = set_view(host, &view_req(before_generation, 1, total - 1)).unwrap();
    assert_eq!(changed_view.generation, before_generation + 1);
    assert_eq!(changed_view.commit.len(), 0);
    assert_eq!(
        (changed_view.window_start, changed_view.highlight),
        (1, total - 1)
    );
    assert_eq!(changed_view.texts, all.texts[1..].to_vec());
    assert_eq!(changed_view.has_more, 0);
    assert_eq!(changed_view.preedit, frame.preedit, "nav-only 保持组成");

    // 旧 generation 现已 stale。
    assert_eq!(
        set_view(host, &view_req(before_generation, 1, 1)),
        Err(LxStatus::StaleResult)
    );
    assert_eq!(
        query(host, &slice_req(before_generation, 0, 1)),
        Err(LxStatus::StaleResult)
    );
    let generation = changed_view.generation;
    let again = set_view(host, &view_req(generation, 1, total - 1)).unwrap();
    assert_eq!(again.generation, generation);
    assert_eq!(again, changed_view);

    // refresh 维持精确 view。
    let refreshed = refresh(host);
    assert_eq!(refreshed, changed_view);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn set_view_on_empty_composition_accepts_only_origin() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let generation = refresh(host).generation;
    let ok = set_view(host, &view_req(generation, 0, 0)).unwrap();
    assert_eq!((ok.generation, ok.candidate_count), (generation, 0));
    assert!(ok.commit.is_empty());
    for (start, highlight) in [(0, 1), (1, 0), (1, 1)] {
        assert_eq!(
            set_view(host, &view_req(generation, start, highlight)),
            Err(LxStatus::InvalidArgument)
        );
    }
    unsafe { lx_host_destroy(host) };
}

#[test]
fn select_rejects_out_of_range_before_mutation() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let frame = feed(host, "hao");
    let generation = frame.generation;
    let total = query(host, &slice_req(generation, 0, 1)).unwrap().total;

    for index in [u64::from(total), u64::from(total) + 1, u64::from(u32::MAX)] {
        let mut out: *const LxFrame = ptr::null();
        assert_eq!(
            unsafe { lx_host_process(host, &event(LX_EV_SELECT, index, 0), &mut out) },
            LxStatus::InvalidArgument,
            "index={index}"
        );
        assert!(out.is_null());
    }
    let after = refresh(host);
    assert_eq!(after, frame, "越界 SELECT 不推进、不改组成");

    // 合法绝对索引 0 = 『好的』：`key_span == keys.len()` 是 full-cover，必然 commit；
    // 最后一项（`total - 1`）可能是 partial candidate（spec §7.4），Engine::select
    // 按设计返回 `None` 且保留组成，断言不到非空 commit。
    let all = engine_texts(&dict, "hao");
    assert!(!all.is_empty());
    let committed = process(host, &event(LX_EV_SELECT, 0, 0));
    assert_eq!(committed.generation, generation + 1);
    assert_eq!(String::from_utf8(committed.commit).unwrap(), all[0]);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn borrow_ends_at_next_call_even_on_failure() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let generation = feed(host, "hao").generation;
    let first = query(host, &slice_req(generation, 0, 2)).unwrap();
    // 失败调用之后旧借用已结束：只比较已复制快照，不碰旧指针。
    assert_eq!(
        query(host, &slice_req(generation, 0, 0)),
        Err(LxStatus::InvalidArgument)
    );
    let mut out: *const LxFrame = ptr::null();
    assert_eq!(
        unsafe { lx_host_process(host, ptr::null(), &mut out) },
        LxStatus::InvalidArgument
    );
    let second = query(host, &slice_req(generation, 0, 2)).unwrap();
    assert_eq!(second, first);
    let viewed = set_view(host, &view_req(generation, 0, 1)).unwrap();
    let third = query(host, &slice_req(viewed.generation, 0, 2)).unwrap();
    assert_eq!(third.texts, first.texts);
    assert_eq!(third.generation, generation + 1);
    unsafe { lx_host_destroy(host) };
}

#[test]
fn mutator_invalidates_slice_generation_and_texts() {
    let (_dir, dict) = sample_dict();
    let host = create_host(&config(&dict));
    let generation = feed(host, "ha").generation;
    let before = query(host, &slice_req(generation, 0, 45)).unwrap();
    let frame = feed(host, "o");
    assert_eq!(frame.generation, generation + 1);
    assert_eq!(
        query(host, &slice_req(generation, 0, 45)),
        Err(LxStatus::StaleResult)
    );
    let after = query(host, &slice_req(frame.generation, 0, 45)).unwrap();
    assert_eq!(
        after.texts,
        engine_texts(&dict, "hao")[..after.count as usize].to_vec()
    );
    assert_ne!(after.texts, before.texts);

    // Escape 清组成后 view 回到 0/0、组成为空。
    let escaped = process(host, &event(LX_EV_ESCAPE, 0, 0));
    assert_eq!((escaped.window_start, escaped.highlight), (0, 0));
    let empty = query(host, &slice_req(escaped.generation, 0, 1)).unwrap();
    assert_eq!(empty.total, 0);
    unsafe { lx_host_destroy(host) };
}
