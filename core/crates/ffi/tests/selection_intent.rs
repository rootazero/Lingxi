//! Additive C selection intent entry points; all persistence is test-owned.
#![allow(clippy::unwrap_used, clippy::expect_used)]
#[allow(unused_imports)]
mod ai_host_support;
use ai_host_support::{config_with_learn, create_host};
use ffi::abi::*;
use ffi::ai_abi::{
    lx_host_select_candidate_v2_with_intent, lx_host_select_l2_candidate_with_intent,
    lx_host_select_l2_promotion_target_with_intent,
};
use ffi::host::{
    LxHost, lx_host_current_frame, lx_host_destroy, lx_host_persist, lx_host_process,
    lx_host_process_with_selection_intent, lx_host_set_selection_threshold,
};
use std::{mem::size_of, ptr};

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
struct Host {
    raw: *mut LxHost,
    dir: tempfile::TempDir,
}
impl Host {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let dict = dir.path().join("fixture.tsv");
        std::fs::write(&dict, "好\thao\t1000\n豪\thao\t1\n").unwrap();
        let learn = dir.path().join("learn");
        std::fs::create_dir(&learn).unwrap();
        Self {
            raw: create_host(&config_with_learn(&dict, &learn)),
            dir,
        }
    }
    fn process(&self, ev: LxEvent) -> *const LxFrame {
        let mut out = ptr::null();
        assert_eq!(
            unsafe { lx_host_process(self.raw, &ev, &mut out) },
            LxStatus::Ok
        );
        out
    }
    fn feed(&self, keys: &str) -> *const LxFrame {
        let mut last = ptr::null();
        for b in keys.bytes() {
            last = self.process(event(LX_EV_CHAR, b as u64));
        }
        last
    }
    fn current(&self) -> LxFrame {
        let mut out = ptr::null();
        assert_eq!(
            unsafe { lx_host_current_frame(self.raw, &mut out) },
            LxStatus::Ok
        );
        unsafe { *out }
    }
    fn choice(&self, text: &str) -> u64 {
        let frame = self.current();
        let candidates = unsafe {
            std::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize)
        };
        candidates
            .iter()
            .position(|c| {
                let bytes = unsafe { std::slice::from_raw_parts(c.text.ptr, c.text.len as usize) };
                bytes == text.as_bytes()
            })
            .unwrap() as u64
    }
    fn preferences(&self) -> Vec<learning::preferences::PreferenceRow> {
        assert_eq!(unsafe { lx_host_persist(self.raw) }, LxStatus::Ok);
        learning::tsv::read::load(&self.dir.path().join("learn"))
            .0
            .preferences
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        // The existing ABI guard swaps the panic hook, which Rust forbids during unwinding.
        // A failed assertion must report its original cause, not abort in test cleanup.
        if !std::thread::panicking() {
            unsafe { lx_host_destroy(self.raw) };
        }
    }
}

#[test]
fn explicit_and_passive_track_a_share_selection_but_not_votes() {
    for mode in [0, 1, 2] {
        let host = Host::new();
        assert_eq!(
            unsafe { lx_host_set_selection_threshold(host.raw, 1) },
            LxStatus::Ok
        );
        host.feed("hao");
        let ev = event(LX_EV_SELECT, host.choice("豪"));
        let mut out = ptr::null();
        let status = if mode == 2 {
            unsafe { lx_host_process(host.raw, &ev, &mut out) }
        } else {
            unsafe { lx_host_process_with_selection_intent(host.raw, &ev, mode, &mut out) }
        };
        assert_eq!(status, LxStatus::Ok);
        assert!(!out.is_null());
        let rows = host.preferences();
        assert_eq!(rows.len(), usize::from(mode == 1));
        if mode == 1 {
            assert_eq!(rows[0].text, "豪");
            assert_eq!(
                rows[0].role,
                learning::preferences::PreferenceRole::Established
            );
        }
    }
}

#[test]
fn explicit_first_choice_votes_but_default_space_does_not() {
    for (kind, intent, count) in [
        (LX_EV_SELECT, 1, 1),
        (LX_EV_SPACE, 0, 0),
        (LX_EV_SPACE, 1, 1),
    ] {
        let host = Host::new();
        host.feed("hao");
        let mut out = ptr::null();
        assert_eq!(
            unsafe {
                lx_host_process_with_selection_intent(host.raw, &event(kind, 0), intent, &mut out)
            },
            LxStatus::Ok
        );
        assert_eq!(host.preferences().len(), count);
    }
}

#[test]
fn invalid_intent_threshold_and_explicit_char_leave_input_unchanged() {
    let host = Host::new();
    host.feed("h");
    let before = host.current();
    assert_eq!(
        unsafe { lx_host_set_selection_threshold(host.raw, 0) },
        LxStatus::Ok
    );
    for threshold in [5, u32::MAX] {
        assert_eq!(
            unsafe { lx_host_set_selection_threshold(host.raw, threshold) },
            LxStatus::InvalidArgument
        );
    }
    for (kind, arg, intent) in [
        (LX_EV_SELECT, 0, 2),
        (LX_EV_CHAR, b'a' as u64, 1),
        (LX_EV_SELECT, u64::from(u32::MAX), 1),
    ] {
        let mut out = ptr::null();
        assert_eq!(
            unsafe {
                lx_host_process_with_selection_intent(host.raw, &event(kind, arg), intent, &mut out)
            },
            LxStatus::InvalidArgument
        );
        assert_eq!(host.current().generation, before.generation);
    }
    assert_eq!(
        unsafe {
            lx_host_process_with_selection_intent(
                host.raw,
                &event(LX_EV_SELECT, 0),
                1,
                ptr::null_mut(),
            )
        },
        LxStatus::InvalidArgument
    );
    assert_eq!(host.current().generation, before.generation);
    assert!(host.preferences().is_empty());
}

#[test]
fn threshold_update_does_not_change_active_frame() {
    let host = Host::new();
    assert_eq!(
        unsafe { lx_host_set_selection_threshold(host.raw, 2) },
        LxStatus::Ok
    );
    host.feed("h");
    let before = host.current();
    assert_eq!(
        unsafe { lx_host_set_selection_threshold(host.raw, 1) },
        LxStatus::Ok
    );
    let after = host.current();
    assert_eq!(
        (before.generation, before.candidate_count, before.highlight),
        (after.generation, after.candidate_count, after.highlight)
    );
    host.feed("ao");
    let mut out = ptr::null();
    assert_eq!(
        unsafe {
            lx_host_process_with_selection_intent(
                host.raw,
                &event(LX_EV_SELECT, host.choice("豪")),
                1,
                &mut out,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(
        host.preferences()[0].role,
        learning::preferences::PreferenceRole::Pending
    );
    host.feed("hao");
    assert_eq!(
        unsafe {
            lx_host_process_with_selection_intent(
                host.raw,
                &event(LX_EV_SELECT, host.choice("豪")),
                1,
                &mut out,
            )
        },
        LxStatus::Ok
    );
    assert_eq!(
        host.preferences()[0].role,
        learning::preferences::PreferenceRole::Established
    );
}

#[test]
fn rejected_ai_entries_cannot_commit_or_leak_intent_to_later_legacy_space() {
    let host = Host::new();
    host.feed("hao");
    let generation = host.current().generation;
    let ev = ai_host_support::make_event(ai_host_support::base_identity(), 24, 0, 0, 0, 0, &[]);
    let mut out = ptr::null();
    assert_eq!(
        unsafe { lx_host_select_candidate_v2_with_intent(host.raw, &ev, 99, &mut out) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe {
            lx_host_select_l2_candidate_with_intent(host.raw, 99, generation + 1, 1, &mut out)
        },
        LxStatus::StaleResult
    );
    assert_eq!(
        unsafe {
            lx_host_select_l2_promotion_target_with_intent(
                host.raw, generation, 99, 99, 1, &mut out,
            )
        },
        LxStatus::StaleResult
    );
    assert_eq!(
        unsafe {
            lx_host_select_l2_candidate_with_intent(host.raw, 99, generation, 1, ptr::null_mut())
        },
        LxStatus::InvalidArgument
    );
    assert_eq!(host.current().generation, generation);
    host.process(event(LX_EV_SPACE, 0));
    assert!(host.preferences().is_empty());
}
