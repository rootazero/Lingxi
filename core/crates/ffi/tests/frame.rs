// Track A 帧快照存储（Task 2c）集成测试。
//
// 覆盖：字段/类型映射、文本字节、空帧空指针、clear 复位、跨 clear 复制字节可读、
// 二次 publish 后不再访问旧快照（Miri 下无 UB）。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::{Candidate, CandidateKind, Engine, Frame, PreeditKind, PreeditSegment, TextRef};
use ffi::abi::*;
use ffi::frame::FrameStore;

/// 静态词库的合成文本表（模拟 `Engine::resolve` 对 `TextRef::Static` 的解析）。
const STATIC_TEXTS: [&str; 3] = ["静态甲", "static_b", "第三"];

/// 测试用 resolver：Static 查表，Owned 直接返回自身文本。
///
/// 返回**拥有型** `Vec<u8>`（C1 修复）：`Engine::resolve` 把 self 与 text 生命期绑定，
/// 捕获 engine 的闭包无法满足 `Fn(&TextRef) -> &str` 的 HRTB；返回拥有型 bytes 后
/// 生命期无歧义。
fn resolve(text: &TextRef) -> Vec<u8> {
    let text = match text {
        TextRef::Static { word_id } => STATIC_TEXTS
            .get(*word_id as usize)
            .copied()
            .unwrap_or_default(),
        TextRef::Owned(owned) => owned.as_str(),
    };
    text.as_bytes().to_vec()
}

/// 编译期断言（C1 / Task 2d 接缝）：`publish` 的泛型签名必须接受 Task 2d 的真实闭包
/// `|t| engine.resolve(t).as_bytes().to_vec()`。函数从不调用（`Engine` 构造需词典 fixture），
/// 只参与类型检查；不改 `Engine`。
#[allow(dead_code)]
fn task_2d_resolver_closure_typechecks(engine: &Engine, store: &mut FrameStore, frame: &Frame) {
    let _ptr = store.publish(frame, 0, 0, 0, 0, |t| engine.resolve(t).as_bytes().to_vec());
}

/// 读取 `LxBytes` 为拥有型字节；空表示返回空 `Vec`。
unsafe fn read_bytes(bytes: LxBytes) -> Vec<u8> {
    if bytes.ptr.is_null() {
        assert_eq!(bytes.len, 0, "空表示必须 len==0");
        return Vec::new();
    }
    // SAFETY: 生产方保证 len>0 时 ptr 指向 len 字节的只读借用，且在本断言期间有效。
    unsafe { std::slice::from_raw_parts(bytes.ptr, bytes.len as usize) }.to_vec()
}

/// 读取 `LxBytes` 为 UTF-8 字符串。
unsafe fn read_str(bytes: LxBytes) -> String {
    String::from_utf8(unsafe { read_bytes(bytes) }).unwrap()
}

/// 合成一个混合 preedit kind、Static/Owned 候选的引擎帧。
fn sample_frame() -> Frame {
    Frame {
        preedit: vec![
            PreeditSegment {
                text: "ni".into(),
                kind: PreeditKind::Pending,
            },
            PreeditSegment {
                text: "你".into(),
                kind: PreeditKind::Committed,
            },
            PreeditSegment {
                text: "x".into(),
                kind: PreeditKind::Raw,
            },
        ],
        candidates: vec![
            Candidate {
                text: TextRef::Static { word_id: 0 },
                key_span: 2,
                kind: CandidateKind::Word,
            },
            Candidate {
                text: TextRef::Owned("你好".into()),
                key_span: 2,
                kind: CandidateKind::Sentence,
            },
            Candidate {
                text: TextRef::Static { word_id: 1 },
                key_span: 1,
                kind: CandidateKind::Completion,
            },
            Candidate {
                text: TextRef::Owned("n".into()),
                key_span: 1,
                kind: CandidateKind::Raw,
            },
            Candidate {
                text: TextRef::Static { word_id: 2 },
                key_span: 1,
                kind: CandidateKind::Char,
            },
        ],
        pinyin_choices: vec![],
        commit: Some("上屏".into()),
        confirmed_expression: None,
        usage: None,
        has_more: true,
        truncated: false,
        persist_hint: true,
    }
}

#[test]
fn publish_maps_fields_text_and_kinds() {
    let mut store = FrameStore::new();
    let frame = sample_frame();
    let ptr = store.publish(&frame, 42, 7, 3, 1, resolve);
    assert!(!ptr.is_null());
    let lx = unsafe { &*ptr };

    assert_eq!(lx.size, std::mem::size_of::<LxFrame>() as u32);
    assert_eq!(lx.version, LX_ABI_VERSION);
    assert_eq!(lx.session_id, 42);
    // I2：generation / window_start / highlight 由参数写入，不再 hardcode 0。
    assert_eq!(lx.generation, 7);
    assert_eq!(lx.window_start, 3);
    assert_eq!(lx.highlight, 1);
    assert_eq!(lx.preedit_count, 3);
    assert_eq!(lx.candidate_count, 5);
    assert_eq!(lx.has_more, 1);
    assert_eq!(lx.truncated, 0);
    assert_eq!(lx.persist_hint, 1);
    assert_eq!(lx.error_stage, 0);
    assert_eq!(lx.error_code, LxStatus::Ok as u32);
    assert_eq!(lx.error_flags, 0);
    assert!(lx.error_detail.ptr.is_null());
    assert_eq!(lx.error_detail.len, 0);

    let preedit = unsafe { std::slice::from_raw_parts(lx.preedit_ptr, lx.preedit_count as usize) };
    assert_eq!(unsafe { read_str(preedit[0].text) }, "ni");
    assert_eq!(preedit[0].kind, LX_PREEDIT_KIND_PENDING);
    assert_eq!(unsafe { read_str(preedit[1].text) }, "你");
    assert_eq!(preedit[1].kind, LX_PREEDIT_KIND_COMMITTED);
    assert_eq!(unsafe { read_str(preedit[2].text) }, "x");
    assert_eq!(preedit[2].kind, LX_PREEDIT_KIND_RAW);

    let candidates =
        unsafe { std::slice::from_raw_parts(lx.candidates_ptr, lx.candidate_count as usize) };
    assert_eq!(unsafe { read_str(candidates[0].text) }, "静态甲");
    assert_eq!(candidates[0].source, LX_CAND_SOURCE_STATIC);
    assert_eq!(candidates[0].kind, LX_CAND_KIND_WORD);
    assert_eq!(candidates[0].key_span, 2);
    assert_eq!(unsafe { read_str(candidates[1].text) }, "你好");
    assert_eq!(candidates[1].source, LX_CAND_SOURCE_OWNED);
    assert_eq!(candidates[1].kind, LX_CAND_KIND_SENTENCE);
    assert_eq!(unsafe { read_str(candidates[2].text) }, "static_b");
    assert_eq!(candidates[2].source, LX_CAND_SOURCE_STATIC);
    assert_eq!(candidates[2].kind, LX_CAND_KIND_COMPLETION);
    assert_eq!(unsafe { read_str(candidates[3].text) }, "n");
    assert_eq!(candidates[3].source, LX_CAND_SOURCE_OWNED);
    assert_eq!(candidates[3].kind, LX_CAND_KIND_RAW);
    assert_eq!(unsafe { read_str(candidates[4].text) }, "第三");
    assert_eq!(candidates[4].kind, LX_CAND_KIND_CHAR);

    assert_eq!(unsafe { read_str(lx.commit) }, "上屏");
}

#[test]
fn personal_expression_is_owned_kind_six_without_exporting_token() {
    let mut store = FrameStore::new();
    let frame = Frame {
        candidates: vec![Candidate {
            text: TextRef::Owned("好好".into()),
            key_span: 6,
            kind: CandidateKind::PersonalExpression { token_id: u64::MAX },
        }],
        ..Frame::default()
    };
    let ptr = store.publish(&frame, 1, 2, 0, 0, resolve);
    let candidate = unsafe { &*(*ptr).candidates_ptr };
    assert_eq!(candidate.kind, LX_CAND_KIND_PERSONAL_EXPRESSION);
    assert_eq!(candidate.source, LX_CAND_SOURCE_OWNED);
    assert_eq!(candidate.flags, 0);
    assert_eq!(unsafe { read_str(candidate.text) }, "好好");
}

#[test]
fn empty_frame_has_null_pointers() {
    let mut store = FrameStore::new();
    let frame = Frame::default();
    let ptr = store.publish(&frame, 7, 0, 0, 0, resolve);
    let lx = unsafe { &*ptr };

    assert_eq!(lx.session_id, 7);
    assert_eq!(lx.preedit_count, 0);
    assert_eq!(lx.candidate_count, 0);
    assert!(lx.preedit_ptr.is_null());
    assert!(lx.candidates_ptr.is_null());
    assert!(lx.commit.ptr.is_null());
    assert_eq!(lx.commit.len, 0);
    assert_eq!(lx.has_more, 0);
    assert_eq!(lx.truncated, 0);
    assert_eq!(lx.persist_hint, 0);
}

#[test]
fn clear_resets_counts_and_pointers() {
    let mut store = FrameStore::new();
    let frame = sample_frame();
    let _published = store.publish(&frame, 1, 0, 0, 0, resolve);
    // clear 返回复位后的新指针；旧 publish 指针已失效，不得再解引用。
    let ptr = store.clear();

    let lx = unsafe { &*ptr };
    assert_eq!(lx.preedit_count, 0);
    assert_eq!(lx.candidate_count, 0);
    assert!(lx.preedit_ptr.is_null());
    assert!(lx.candidates_ptr.is_null());
    assert!(lx.commit.ptr.is_null());
    assert_eq!(lx.commit.len, 0);
    assert_eq!(lx.error_code, LxStatus::Ok as u32);
}

#[test]
fn copied_bytes_survive_clear() {
    let mut store = FrameStore::new();
    let frame = sample_frame();
    let ptr = store.publish(&frame, 1, 0, 0, 0, resolve);
    let lx = unsafe { &*ptr };

    let candidates =
        unsafe { std::slice::from_raw_parts(lx.candidates_ptr, lx.candidate_count as usize) };
    let owned_text = unsafe { read_str(candidates[1].text) };
    let preedit = unsafe { std::slice::from_raw_parts(lx.preedit_ptr, lx.preedit_count as usize) };
    let preedit_text = unsafe { read_str(preedit[0].text) };

    store.clear();

    // 宿主复制到独立 Vec<String> 的字节跨 clear 仍可读。
    assert_eq!(owned_text, "你好");
    assert_eq!(preedit_text, "ni");
}

#[test]
fn second_publish_does_not_touch_old_snapshot() {
    let mut store = FrameStore::new();
    let first = sample_frame();
    let old = store.publish(&first, 1, 0, 0, 0, resolve);
    assert!(!old.is_null());

    let second = Frame::default();
    let fresh = store.publish(&second, 2, 0, 0, 0, resolve);

    // 不通过 old 访问任何内容（其字节已被第二次 publish 复用/清空）。
    // 只校验新快照正确。
    let lx = unsafe { &*fresh };
    assert_eq!(lx.session_id, 2);
    assert_eq!(lx.candidate_count, 0);
    assert_eq!(lx.preedit_count, 0);
    assert!(lx.preedit_ptr.is_null());
    assert!(lx.candidates_ptr.is_null());
}
