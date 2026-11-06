//! Local fixture replays distinguish L1 order from viewport generation changes.
#![allow(clippy::unwrap_used, clippy::expect_used)]
#[allow(unused_imports)]
mod ai_host_support;
use ai_host_support::{config_with_learn, create_host};
use ffi::{abi::*, host::*};
use std::{mem::size_of, ptr};

fn event(kind: u32, arg0: u64) -> LxEvent {
    let navigation = matches!(kind, LX_EV_MOVE_SELECTION | LX_EV_MOVE_PAGE);
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 1,
        arg0: if navigation { 0 } else { arg0 },
        arg1: if navigation { arg0 } else { 0 },
    }
}
struct Replay {
    host: *mut LxHost,
    _dir: tempfile::TempDir,
}
impl Replay {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let dictionary = dir.path().join("fixture.tsv");
        let learn = dir.path().join("learn");
        std::fs::write(
            &dictionary,
            "好\thao\t1000\n豪\thao\t1\n你\tni\t1000\n泥\tni\t1\n",
        )
        .unwrap();
        std::fs::create_dir(&learn).unwrap();
        Self {
            host: create_host(&config_with_learn(&dictionary, &learn)),
            _dir: dir,
        }
    }
    fn process(&self, kind: u32, arg0: u64, explicit: bool) -> LxFrame {
        let mut out = ptr::null();
        // SAFETY: This replay exclusively owns the live handle and copies the header now.
        assert_eq!(
            unsafe {
                lx_host_process_with_selection_intent(
                    self.host,
                    &event(kind, arg0),
                    u32::from(explicit),
                    &mut out,
                )
            },
            LxStatus::Ok
        );
        unsafe { *out }
    }
    fn feed(&self, keys: &str) -> LxFrame {
        for byte in keys.bytes() {
            self.process(LX_EV_CHAR, u64::from(byte), false);
        }
        self.current()
    }
    fn current(&self) -> LxFrame {
        let mut out = ptr::null();
        // SAFETY: Live serial handle and writable local output; copy before another call.
        assert_eq!(
            unsafe { lx_host_current_frame(self.host, &mut out) },
            LxStatus::Ok
        );
        unsafe { *out }
    }
    fn order(frame: &LxFrame) -> Vec<(String, u32)> {
        if frame.candidate_count == 0 {
            return Vec::new();
        }
        // SAFETY: The frame is the latest borrowed frame and remains live throughout this copy.
        unsafe { std::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
            .iter()
            .map(|c| {
                let text = unsafe { std::slice::from_raw_parts(c.text.ptr, c.text.len as usize) };
                (String::from_utf8(text.to_vec()).unwrap(), c.key_span)
            })
            .collect()
    }
    fn choose(&self, text: &str, explicit: bool) {
        let order = Self::order(&self.current());
        let index = order.iter().position(|(value, _)| value == text).unwrap();
        self.process(LX_EV_SELECT, index as u64, explicit);
    }
}
impl Drop for Replay {
    fn drop(&mut self) {
        if !std::thread::panicking() {
            // SAFETY: This replay owns the handle and has no outstanding calls.
            unsafe { lx_host_destroy(self.host) };
        }
    }
}

#[test]
fn repeated_current_slice_maintenance_and_persist_do_not_reorder_l1() {
    let replay = Replay::new();
    let mut frame = replay.feed("hao");
    let expected = Replay::order(&frame);
    for _ in 0..32 {
        frame = replay.current();
        assert_eq!(Replay::order(&frame), expected);
        let request = LxSliceRequest {
            size: size_of::<LxSliceRequest>() as u32,
            version: LX_ABI_VERSION,
            expected_generation: frame.generation,
            start: 0,
            limit: 45,
            flags: 0,
            reserved0: 0,
        };
        let mut slice = ptr::null();
        // SAFETY: Live handle, fixed request and borrowed slice copied before the next call.
        assert_eq!(
            unsafe { lx_host_query_slice(replay.host, &request, &mut slice) },
            LxStatus::Ok
        );
        let slice = unsafe { &*slice };
        let candidates = unsafe { std::slice::from_raw_parts(slice.items, slice.count as usize) };
        let actual: Vec<_> = candidates
            .iter()
            .map(|c| {
                let bytes = unsafe { std::slice::from_raw_parts(c.text.ptr, c.text.len as usize) };
                (String::from_utf8(bytes.to_vec()).unwrap(), c.key_span)
            })
            .collect();
        assert_eq!(actual, expected);
        assert_eq!(unsafe { lx_host_persist(replay.host) }, LxStatus::Ok);
        let mut maintained = ptr::null();
        assert_eq!(
            unsafe { lx_host_maintain(replay.host, 1, &mut maintained) },
            LxStatus::Ok
        );
        assert_eq!(Replay::order(unsafe { &*maintained }), expected);
    }
}

#[test]
fn established_lead_survives_repeated_inputs_and_different_committed_contexts() {
    let replay = Replay::new();
    for _ in 0..2 {
        replay.feed("hao");
        replay.choose("豪", true);
    }
    for context in ["你", "泥", "你", "泥"] {
        replay.feed("ni");
        replay.choose(context, false);
        let frame = replay.feed("hao");
        assert_eq!(Replay::order(&frame)[0].0, "豪");
        replay.choose("好", false);
    }
}

#[test]
fn viewport_navigation_back_to_first_preserves_all_candidate_identities() {
    let replay = Replay::new();
    let before = replay.feed("hao");
    let order = Replay::order(&before);
    let moved = replay.process(LX_EV_MOVE_SELECTION, 1, false);
    assert_eq!(Replay::order(&moved), order);
    let returned = replay.process(LX_EV_MOVE_SELECTION, u64::MAX, false);
    assert_eq!(Replay::order(&returned), order);
    assert_eq!(returned.highlight, 0);
    assert!(returned.generation > before.generation);
}
