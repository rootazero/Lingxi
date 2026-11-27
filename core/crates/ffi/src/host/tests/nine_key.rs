//! Live nine-key event and frame publication through the C ABI.

use std::slice;

use super::{config, create_host, event, process};
use crate::abi::{LX_EV_DIGIT, LX_EV_RESET, LX_EV_SPACE};
use crate::host::lx_host_destroy;

unsafe fn bytes(value: crate::abi::LxBytes) -> String {
    if value.len == 0 {
        return String::new();
    }
    String::from_utf8(unsafe { slice::from_raw_parts(value.ptr, value.len as usize) }.to_vec())
        .unwrap()
}

#[test]
fn nine_key_digits_publish_choices_and_candidates() {
    let dir = tempfile::tempdir().unwrap();
    let dict = dir.path().join("nine.tsv");
    std::fs::write(&dict, "开发\tkai fa\t1000\n你\tni\t900\n").unwrap();
    let mut host_config = config(&dict, None);
    host_config.scheme = 8;
    let host = unsafe { create_host(&host_config) };

    let mut frame = std::ptr::null();
    for digit in [5_u8, 2, 4, 3, 2] {
        frame = unsafe { process(host, &event(LX_EV_DIGIT, u64::from(digit))) };
    }

    let frame = unsafe { &*frame };
    assert!(frame.pinyin_choices_count > 0);
    assert!(!frame.pinyin_choices_ptr.is_null());
    let choices = unsafe {
        slice::from_raw_parts(
            frame.pinyin_choices_ptr,
            frame.pinyin_choices_count as usize,
        )
    };
    assert_eq!(unsafe { bytes(choices[0].text) }, "kai");
    assert_eq!(choices[0].key_span, 3);
    assert!(frame.candidate_count > 0);
    assert!(!frame.candidates_ptr.is_null());
    let candidates =
        unsafe { slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) };
    assert_eq!(unsafe { bytes(candidates[0].text) }, "开发");

    unsafe { lx_host_destroy(host) };
}

#[test]
fn nine_key_space_confirms_only_a_covering_candidate() {
    let dir = tempfile::tempdir().unwrap();
    let dict = dir.path().join("nine.tsv");
    std::fs::write(&dict, "开发\tkai fa\t1000\n").unwrap();
    let mut settings = config(&dict, None);
    settings.scheme = 8;
    let host = unsafe { create_host(&settings) };

    for digit in [5_u64, 2, 4, 3, 2, 9] {
        unsafe { process(host, &event(LX_EV_DIGIT, digit)) };
    }
    let uncovered = unsafe { &*process(host, &event(LX_EV_SPACE, 0)) };
    assert_eq!(unsafe { bytes(uncovered.commit) }, "");
    assert!(uncovered.preedit_count > 0);

    unsafe { process(host, &event(LX_EV_RESET, 0)) };
    for digit in [5_u64, 2, 4, 3, 2] {
        unsafe { process(host, &event(LX_EV_DIGIT, digit)) };
    }
    let covering = unsafe { &*process(host, &event(LX_EV_SPACE, 0)) };
    assert_eq!(unsafe { bytes(covering.commit) }, "开发");
    unsafe { lx_host_destroy(host) };
}
