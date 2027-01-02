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
use ffi::{
    LxHost, lx_host_current_frame, lx_host_destroy, lx_host_finish_selection, lx_host_persist,
    lx_host_process, lx_host_process_deferred, lx_host_process_with_selection_intent,
    lx_host_set_selection_threshold,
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
        std::fs::write(&dict, "好\thao\t1000\n豪\thao\t1\n你\tni\t1000\n").unwrap();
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
        self.rows().preferences
    }
    fn rows(&self) -> learning::tsv::Rows {
        assert_eq!(unsafe { lx_host_persist(self.raw) }, LxStatus::Ok);
        learning::tsv::read::load(&self.dir.path().join("learn")).0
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

impl Host {
    fn deferred(&self, ev: LxEvent, intent: u32, expected: &str) -> u64 {
        let mut frame = ptr::null();
        let mut token = u64::MAX;
        assert_eq!(
            unsafe { lx_host_process_deferred(self.raw, &ev, intent, &mut frame, &mut token) },
            LxStatus::Ok
        );
        let commit = unsafe { (*frame).commit };
        assert_eq!(commit.len as usize, expected.len());
        if !expected.is_empty() {
            assert_eq!(
                unsafe { std::slice::from_raw_parts(commit.ptr, commit.len as usize) },
                expected.as_bytes()
            );
        }
        token
    }
    fn choose_hao(&self) -> u64 {
        self.feed("hao");
        self.deferred(event(LX_EV_SELECT, self.choice("豪")), 1, "豪")
    }
    fn finish(&self, token: u64, accepted: u32) -> LxStatus {
        unsafe { lx_host_finish_selection(self.raw, token, accepted) }
    }
    fn tick(&self) -> u32 {
        // SAFETY: All fields are u32. Supply the required header for the read-only query.
        let mut stats: LxLearningStatistics = unsafe { std::mem::zeroed() };
        stats.size = size_of::<LxLearningStatistics>() as u32;
        stats.version = LX_LEARNING_STATISTICS_VERSION;
        assert_eq!(
            unsafe { ffi::host::lx_host_learning_statistics(self.raw, &mut stats) },
            LxStatus::Ok
        );
        stats.tick
    }
    fn commits(&self) -> u64 {
        let mut summary = LxStatisticsSummary {
            size: size_of::<LxStatisticsSummary>() as u32,
            version: LX_STATISTICS_VERSION,
            ..Default::default()
        };
        assert_eq!(
            unsafe { ffi::lx_host_statistics(self.raw, &mut summary) },
            LxStatus::Ok
        );
        summary.usage.total.commits
    }
    fn votes(&self) -> u8 {
        self.preferences().iter().map(|row| row.count).sum()
    }
}

#[test]
fn successful_deferred_commit_refreshes_the_hint_without_republishing() {
    let host = Host::new();
    for count in 1..=11 {
        if count == 10 {
            let rejected = host.choose_hao();
            assert_eq!(host.finish(rejected, 0), LxStatus::Ok);
            assert_eq!(host.current().persist_hint, 0);
        }
        let token = host.choose_hao();
        let before = host.current();
        assert_eq!(before.persist_hint, 0);
        assert_eq!(host.finish(token, 1), LxStatus::Ok);
        let current = host.current();
        assert_eq!(current.generation, before.generation);
        assert_eq!(
            current.persist_hint,
            u32::from(count == 10),
            "commit {count}"
        );
        if count == 10 {
            assert_eq!(host.rows().tick, 10);
        }
    }
}

#[test]
fn only_verified_write_learns_once() {
    let host = Host::new();
    let token = host.choose_hao();
    // Persist advances generation. Observe the first unverified output in memory and
    // use a separate host to check that persisting it also leaves the vote file empty.
    assert_eq!(host.tick(), 0);
    let unverified = Host::new();
    let stale = unverified.choose_hao();
    let mut vote_counts = vec![unverified.votes()];
    assert_eq!(unverified.finish(stale, 1), LxStatus::StaleResult);
    assert_ne!(token, 0);
    assert_eq!(host.finish(token, 0), LxStatus::Ok);
    vote_counts.push(host.votes());
    assert_eq!(host.finish(token, 1), LxStatus::StaleResult);
    let retry = host.choose_hao();
    assert_ne!(token, retry);
    assert_eq!(host.finish(retry, 1), LxStatus::Ok);
    vote_counts.push(host.votes());
    assert_eq!(host.finish(retry, 1), LxStatus::StaleResult);
    vote_counts.push(host.votes());
    assert_eq!(vote_counts, [0, 0, 1, 1]);
    let refused = host.choose_hao();
    assert_eq!(host.finish(refused, 0), LxStatus::Ok);
    assert_eq!(host.rows().tick, 1);
    assert_eq!(host.votes(), 1);
    assert_eq!(host.preferences()[0].text, "豪");
}

#[test]
fn receipt_cannot_cross_hosts_or_replace_another_commit() {
    let a = Host::new();
    let b = Host::new();
    let old = a.choose_hao();
    let other = b.choose_hao();
    assert_eq!(a.finish(other, 1), LxStatus::StaleResult);
    assert_eq!(b.finish(old, 1), LxStatus::StaleResult);
    let new = a.choose_hao();
    assert_eq!(a.finish(old, 1), LxStatus::StaleResult);
    assert_eq!(a.finish(0, 1), LxStatus::InvalidArgument);
    assert_eq!(a.finish(new, 2), LxStatus::InvalidArgument);
    assert_eq!(a.tick(), 0);
    assert_eq!(a.finish(new, 1), LxStatus::Ok);
    assert_eq!(b.finish(other, 0), LxStatus::Ok);
    assert_eq!((a.rows().tick, b.rows().tick), (1, 0));
}

#[test]
fn reset_focus_privacy_clear_and_next_key_revoke_unverified_output() {
    use ffi::host::*;
    for reason in [
        "reset",
        "focus",
        "privacy",
        "expressions",
        "statistics",
        "key",
        "deferred key",
        "escape",
    ] {
        let host = Host::new();
        let token = host.choose_hao();
        let mut frame = ptr::null();
        match reason {
            "reset" => {
                host.process(event(LX_EV_RESET, 0));
            }
            "focus" => assert_eq!(
                unsafe { ffi::ai_abi::lx_host_clear_expression_memory(host.raw) },
                LxStatus::Ok
            ),
            "privacy" => {
                for enabled in [0, 1] {
                    assert_eq!(
                        unsafe { lx_host_set_learning_enabled(host.raw, enabled) },
                        LxStatus::Ok
                    );
                }
            }
            "expressions" => assert_eq!(
                unsafe { lx_host_clear_personal_expressions(host.raw, &mut frame) },
                LxStatus::Ok
            ),
            "statistics" => assert_eq!(
                unsafe { lx_host_clear_learning_statistics(host.raw, &mut frame) },
                LxStatus::Ok
            ),
            "key" => {
                host.feed("n");
            }
            "deferred key" => {
                assert_eq!(host.deferred(event(LX_EV_CHAR, b'n' as u64), 0, ""), 0);
            }
            _ => {
                host.process(event(LX_EV_ESCAPE, 0));
            }
        }
        assert_eq!(host.finish(token, 1), LxStatus::StaleResult, "{reason}");
        assert_eq!(host.rows().tick, 0);
    }
}

#[test]
fn deferred_navigation_space_and_locked_prefix_preserve_selection_facts() {
    let host = Host::new();
    host.feed("hao");
    let passive = host.deferred(event(LX_EV_SPACE, 0), 0, "好");
    assert_eq!(host.finish(passive, 1), LxStatus::Ok);
    assert_eq!(host.rows().tick, 1);
    assert_eq!(host.votes(), 0);
    host.feed("hao");
    assert_eq!(
        host.deferred(
            LxEvent {
                arg1: 1,
                ..event(LX_EV_MOVE_SELECTION, 0)
            },
            0,
            ""
        ),
        0
    );
    let moved = host.deferred(event(LX_EV_SPACE, 0), 1, "豪");
    assert_eq!(host.finish(moved, 1), LxStatus::Ok);
    assert_eq!(host.votes(), 1);
    for accepted in [0, 1] {
        host.feed("nihao");
        assert_eq!(
            host.deferred(event(LX_EV_SELECT, host.choice("你")), 1, ""),
            0
        );
        let token = host.deferred(event(LX_EV_SPACE, 0), 0, "你好");
        assert_eq!(host.tick(), 2);
        assert_eq!(host.finish(token, accepted), LxStatus::Ok);
        assert_eq!(host.rows().tick, 2 + accepted);
    }
    assert!(
        host.preferences().iter().any(|row| row.text == "你好"
            && row.role == learning::preferences::PreferenceRole::Established)
    );
}

#[test]
fn invalid_deferred_call_does_not_select_or_leave_a_token() {
    let host = Host::new();
    host.feed("hao");
    let ev = event(LX_EV_SELECT, host.choice("豪"));
    let before = host.current().generation;
    let mut frame = ptr::null();
    let mut token = 123;
    assert_eq!(
        unsafe { lx_host_process_deferred(host.raw, &ev, 1, &mut frame, ptr::null_mut()) },
        LxStatus::InvalidArgument
    );
    assert_eq!(
        unsafe { lx_host_process_deferred(host.raw, &ev, 1, ptr::null_mut(), &mut token) },
        LxStatus::InvalidArgument
    );
    assert_eq!(token, 0);
    token = 123;
    assert_eq!(
        unsafe { lx_host_process_deferred(host.raw, &ev, 5, &mut frame, &mut token) },
        LxStatus::InvalidArgument
    );
    assert!(frame.is_null());
    assert_eq!(token, 0);
    assert_eq!(host.current().generation, before);
    assert_eq!(
        unsafe { lx_host_process_with_selection_intent(host.raw, &ev, 1, &mut frame) },
        LxStatus::Ok
    );
    assert_eq!(host.votes(), 1);
}

#[test]
fn usage_waits_for_write_and_privacy_never_stages_a_receipt() {
    use ffi::host::{lx_host_set_learning_enabled, lx_host_set_statistics_day};
    let host = Host::new();
    assert_eq!(
        unsafe { lx_host_set_statistics_day(host.raw, 20270101) },
        LxStatus::Ok
    );
    for accepted in [0, 1] {
        let token = host.choose_hao();
        assert_eq!(host.commits(), 0);
        assert_eq!(host.finish(token, accepted), LxStatus::Ok);
        assert_eq!(host.commits(), u64::from(accepted));
    }
    host.feed("hao");
    let raw = host.deferred(event(LX_EV_ENTER, 0), 0, "hao");
    assert_eq!(host.finish(raw, 0), LxStatus::Ok);
    assert_eq!(host.commits(), 1);
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host.raw, 0) },
        LxStatus::Ok
    );
    assert_eq!(host.choose_hao(), 0);
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host.raw, 1) },
        LxStatus::Ok
    );
    assert_eq!(host.commits(), 1);
    assert_eq!(host.tick(), 1);
}

#[track_caller]
fn check_pending_write_after_rejection(
    expected: LxStatus,
    reject: impl FnOnce(*mut LxHost, *mut *const LxFrame, *mut u64) -> LxStatus,
) {
    let host = Host::new();
    assert_eq!(
        unsafe { ffi::lx_host_set_statistics_day(host.raw, 20270101) },
        LxStatus::Ok
    );
    let pending = host.choose_hao();
    let before = host.current().generation;
    let mut frame = ptr::null();
    let mut token = 0;
    assert_eq!(reject(host.raw, &mut frame, &mut token), expected);
    assert!(frame.is_null());
    assert_eq!(token, 0);
    assert_eq!(host.current().generation, before);
    assert_eq!((host.tick(), host.commits()), (0, 0));
    assert_eq!(host.finish(pending, 1), LxStatus::Ok);
    assert_eq!(host.finish(pending, 1), LxStatus::StaleResult);
    assert_eq!((host.tick(), host.commits(), host.votes()), (1, 1, 1));
    assert_eq!(host.preferences()[0].text, "豪");
}

#[test]
fn invalid_deferred_call_preserves_write_after_invalid_intent_or_event() {
    for (ev, intent, status) in [
        (event(LX_EV_SELECT, 0), 99, LxStatus::InvalidArgument),
        (event(LX_EV_CHAR, b'n' as u64), 1, LxStatus::InvalidArgument),
        (event(LX_EV_SELECT, 99), 1, LxStatus::InvalidArgument),
        (event(LX_EV_SELECT_PINYIN, 99), 1, LxStatus::InvalidArgument),
        (event(LX_EV_MOVE_SELECTION, 99), 0, LxStatus::InvalidEvent),
    ] {
        check_pending_write_after_rejection(status, |host, frame, token| unsafe {
            lx_host_process_deferred(host, &ev, intent, frame, token)
        });
    }
}

#[test]
fn invalid_deferred_call_also_preserves_write_after_legacy_bad_index() {
    let ev = event(LX_EV_SELECT, 99);
    check_pending_write_after_rejection(LxStatus::InvalidArgument, |host, frame, _| unsafe {
        lx_host_process(host, &ev, frame)
    });
    check_pending_write_after_rejection(LxStatus::InvalidArgument, |host, frame, _| unsafe {
        lx_host_process_with_selection_intent(host, &ev, 1, frame)
    });
}

#[test]
fn invalid_deferred_call_preserves_write_after_stale_or_malformed_target() {
    let ev = ai_host_support::make_event(ai_host_support::base_identity(), 24, 0, 0, 0, 0, &[]);
    check_pending_write_after_rejection(LxStatus::InvalidArgument, |host, frame, token| unsafe {
        ffi::lx_host_select_candidate_v2_deferred(host, &ev, 1, frame, token)
    });
    check_pending_write_after_rejection(LxStatus::StaleResult, |host, frame, token| unsafe {
        ffi::lx_host_select_l2_candidate_deferred(host, 77, 0, 1, frame, token)
    });
    check_pending_write_after_rejection(LxStatus::StaleResult, |host, frame, token| unsafe {
        ffi::lx_host_select_l2_promotion_target_deferred(host, 0, 1, 1, 1, frame, token)
    });
    check_pending_write_after_rejection(LxStatus::StaleResult, |host, frame, token| unsafe {
        ffi::lx_host_select_wubi_checked_deferred(host, 0, 0, 1, 1, frame, token)
    });
    check_pending_write_after_rejection(LxStatus::InvalidArgument, |host, frame, token| unsafe {
        ffi::lx_host_select_wubi_checked_deferred(host, 0, 0, 1, 2, frame, token)
    });
}

#[test]
fn utilities_selection_waits_for_write_through_formatting_and_invalid_commands() {
    let host = Host::new();
    for accepted in [0, 1] {
        host.feed("hao");
        let select = serde_json::json!({"version":1,"command":"input","payload":{
            "event":"select","index":host.choice("豪"),"selection_intent":"explicit"}})
        .to_string();
        let mut frame = ptr::null();
        let mut token = 0;
        assert_eq!(
            unsafe {
                ffi::lx_host_utilities_v1_deferred(
                    host.raw,
                    select.as_ptr(),
                    select.len() as u32,
                    &mut frame,
                    &mut token,
                )
            },
            LxStatus::Ok
        );
        assert_eq!(host.tick(), 0);
        assert_ne!(token, 0);
        let mut invalid_token = 42;
        assert_eq!(
            unsafe {
                ffi::lx_host_utilities_v1_deferred(
                    host.raw,
                    b"{".as_ptr(),
                    1,
                    &mut frame,
                    &mut invalid_token,
                )
            },
            LxStatus::InvalidArgument
        );
        assert_eq!(invalid_token, 0);
        assert!(frame.is_null());
        let format = r#"{"version":1,"command":"format_commit","payload":{"text":"豪","han_latin":true,"han_digit":true,"left":null,"right":null,"policy":"eligible"}}"#;
        assert_eq!(
            unsafe {
                ffi::lx_host_utilities_v1(
                    host.raw,
                    format.as_ptr(),
                    format.len() as u32,
                    &mut frame,
                )
            },
            LxStatus::Ok
        );
        assert_eq!(host.finish(token, accepted), LxStatus::Ok);
        assert_eq!(host.finish(token, 1), LxStatus::StaleResult);
        assert_eq!(host.votes(), accepted as u8);
    }
}
