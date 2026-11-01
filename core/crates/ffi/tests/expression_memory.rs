//! Real public ABI: canonical output acknowledgements never accept host-supplied text.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use core::{mem::size_of, ptr, slice};
use engine::{Base, Learner, syllable_id};
use ffi::abi::{
    LX_ABI_VERSION, LX_CAND_KIND_PERSONAL_EXPRESSION, LX_EV_CHAR, LX_EV_MOVE_SELECTION,
    LX_EV_SELECT, LX_EV_SPACE, LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxEvent,
    LxFrame, LxHostConfig, LxStatus,
};
use ffi::ai_abi::{lx_host_clear_expression_memory, lx_host_observe_expression_output};
use ffi::host::{
    LxHost, lx_host_create, lx_host_destroy, lx_host_maintain, lx_host_persist, lx_host_process,
};
use learning::{FileLearner, LearnerConfig};

fn bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}
struct Host {
    raw: *mut LxHost,
    _dir: tempfile::TempDir,
}
impl Host {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let dict = dir.path().join("sample.lx");
        Base::from_tsv("我\two\t100\n爱\tai\t100\n好\thao\t100\n")
            .unwrap()
            .dict
            .save(&dict, 1)
            .unwrap();
        let learn = dir.path().join("learn");
        let config = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(dict.to_str().unwrap()),
            learn_dir: bytes(learn.to_str().unwrap()),
            page_size: 9,
            scheme: 0,
            jianpin_enabled: 1,
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: bytes(""),
            emoji_path: bytes(""),
            english_candidates_enabled: 0,
            emoji_candidates_enabled: 0,
        };
        let mut raw = ptr::null_mut();
        assert_eq!(unsafe { lx_host_create(&config, &mut raw) }, LxStatus::Ok);
        Self { raw, _dir: dir }
    }
    fn event(&self, kind: u32, arg0: u64, now: u64) -> LxFrame {
        let e = LxEvent {
            size: size_of::<LxEvent>() as u32,
            version: LX_ABI_VERSION,
            kind,
            flags: 0,
            now_ms: now,
            arg0,
            arg1: 0,
        };
        let mut frame = ptr::null();
        assert_eq!(
            unsafe { lx_host_process(self.raw, &e, &mut frame) },
            LxStatus::Ok
        );
        unsafe { *frame }
    }
    fn type_keys(&self, keys: &str, now: u64) -> LxFrame {
        keys.bytes()
            .fold(None, |_, b| Some(self.event(LX_EV_CHAR, b.into(), now)))
            .unwrap()
    }
    fn ack(&self, frame: LxFrame, id: u64, field: u64, now: u64, verified: u32) {
        assert_eq!(
            unsafe {
                lx_host_observe_expression_output(
                    self.raw,
                    id,
                    frame.generation,
                    field,
                    now,
                    verified,
                )
            },
            LxStatus::Ok
        );
    }
    fn output(&self, keys: &str, id: u64) -> LxFrame {
        self.type_keys(keys, id * 10);
        let f = self.event(LX_EV_SPACE, 0, id * 10);
        self.ack(f, id, 9, id * 10, 1);
        f
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        unsafe { lx_host_destroy(self.raw) };
    }
}
fn has_join(f: LxFrame) -> bool {
    if f.candidate_count == 0 {
        return false;
    }
    unsafe { slice::from_raw_parts(f.candidates_ptr, f.candidate_count as usize) }
        .iter()
        .any(|c| {
            c.kind == LX_CAND_KIND_PERSONAL_EXPRESSION
                && unsafe { slice::from_raw_parts(c.text.ptr, c.text.len as usize) }
                    == "我爱".as_bytes()
        })
}
#[test]
fn repeated_consumed_ack_preserves_join_and_selection_promotes_once() {
    let h = Host::new();
    let first = h.output("wo", 1);
    h.ack(first, 1, 9, 11, 1);
    h.output("ai", 2);
    assert_eq!(unsafe { lx_host_persist(h.raw) }, LxStatus::Ok);
    let key = vec![syllable_id("wo").unwrap(), syllable_id("ai").unwrap()];
    let before = FileLearner::open(&h._dir.path().join("learn"), LearnerConfig::default());
    let before_tick = before.tick();
    let before_entries = before.personal_expressions(&key);
    let frame = h.type_keys("woai", 30);
    let at = unsafe { slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
        .iter()
        .position(|c| c.kind == LX_CAND_KIND_PERSONAL_EXPRESSION);
    let Some(at) = at else {
        drop(h);
        assert!(
            at.is_some(),
            "duplicate acknowledgement must retain 我 for adjacent 爱"
        );
        return;
    };
    let selected = h.event(LX_EV_SELECT, at as u64, 30);
    h.ack(selected, 3, 9, 30, 1);
    h.ack(selected, 3, 9, 31, 1);
    assert_eq!(unsafe { lx_host_persist(h.raw) }, LxStatus::Ok);
    let after = FileLearner::open(&h._dir.path().join("learn"), LearnerConfig::default());
    drop(h);
    assert_eq!(before_tick, 2, "acknowledgements create no learner event");
    assert!(
        before_entries.is_empty(),
        "unselected join remains ephemeral"
    );
    assert_eq!(
        after.tick(),
        3,
        "explicit selection creates exactly one event"
    );
    let expressions = after.personal_expressions(&key);
    assert_eq!(expressions.len(), 1);
    assert_eq!(expressions[0].text, "我爱");
    assert_eq!(expressions[0].uses, 1);
}

#[test]
fn verified_outputs_recall_without_ai_and_expire_on_injected_event_time() {
    let h = Host::new();
    h.output("wo", 1);
    h.output("ai", 2);
    assert!(has_join(h.type_keys("woai", 30)));
    assert!(!has_join(h.event(LX_EV_CHAR, b'h'.into(), 300_020)));
}
#[test]
fn idle_maintenance_expires_current_recall_using_only_injected_time() {
    let h = Host::new();
    h.output("wo", 1);
    h.output("ai", 2);
    assert!(has_join(h.type_keys("woai", 30)));
    let mut frame = ptr::null();
    assert_eq!(
        unsafe { lx_host_maintain(h.raw, 300_010, &mut frame) },
        LxStatus::Ok
    );
    let recalled = has_join(unsafe { *frame });
    drop(h);
    assert!(!recalled);
}

#[test]
fn failures_stale_fields_and_pending_clear_never_resurrect_join() {
    for boundary in 0..7 {
        let h = Host::new();
        let first = h.output("wo", 1);
        h.type_keys("ai", 20);
        let f = h.event(LX_EV_SPACE, 0, 20);
        match boundary {
            0 => h.ack(f, 2, 9, 20, 0),
            1 => {
                unsafe { lx_host_clear_expression_memory(h.raw) };
                h.ack(f, 2, 9, 20, 1);
            }
            2 => h.ack(f, 2, 10, 20, 1),
            3 => h.ack(f, 1, 9, 20, 1),
            4 => {
                h.event(LX_EV_MOVE_SELECTION, 0, 20);
                h.ack(f, 2, 9, 20, 1);
            }
            5 => h.ack(f, 2, 9, 300_020, 1),
            _ => {
                h.ack(first, 1, 9, 20, 1);
                h.ack(f, 2, 9, 20, 1);
            }
        }
        assert!(
            !has_join(h.type_keys("woai", if boundary == 5 { 300_021 } else { 30 })),
            "boundary {boundary}"
        );
    }
    assert_eq!(
        unsafe { lx_host_clear_expression_memory(ptr::null_mut()) },
        LxStatus::InvalidArgument
    );
}
