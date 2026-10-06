// Track A 事件解码测试。
//
// 覆盖：NULL 指针；短/长 size；错误 version / flags；`NONE` / 未知 kind；
// `Char` 可打印 ASCII 边界与未使用 payload；九个事件 tag 的 now_ms；
// `Select` 的 u32 边界与 arg1；有符号 delta 的二补码收窄（-32768..=32767、0、越界）；
// 无参数事件的保留字段；错误映射断言；失败时输入不被修改。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::mem::size_of;

use ffi::abi::*;
use ffi::{DecodedEvent, FfiError, decode_event};

/// 构造一个字段齐全、默认合法的 `LxEvent`。
fn event(kind: u32, now_ms: u64, arg0: u64, arg1: u64) -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms,
        arg0,
        arg1,
    }
}

/// 解码辅助：`ev` 是有效、已初始化的 `LxEvent`。
fn decode(ev: &LxEvent) -> Result<DecodedEvent, FfiError> {
    // SAFETY: `ev` 指向完整初始化的 LxEvent，满足 decode_event 的调用前提。
    unsafe { decode_event(ev as *const LxEvent) }
}

/// 断言错误映射到给定 ABI status（而不是只断言 `Err`）。
fn assert_invalid(ev: &LxEvent, status: LxStatus) -> FfiError {
    let err = decode(ev).unwrap_err();
    assert_eq!(err.status(), status, "event kind {} -> {err:?}", ev.kind);
    assert_eq!(err.stage(), LX_STAGE_ABI);
    err
}

const INVALID_ARG: LxStatus = LxStatus::InvalidArgument;
const INVALID_EV: LxStatus = LxStatus::InvalidEvent;

#[test]
fn null_pointer_is_invalid_argument() {
    // SAFETY: 传入 NULL 是明确允许的输入；实现先判空再读取。
    let err = unsafe { decode_event(std::ptr::null()) }.unwrap_err();
    assert_eq!(err.status(), LxStatus::InvalidArgument);
    assert_eq!(err.stage(), LX_STAGE_ABI);
}

#[test]
fn size_must_equal_event_size_exactly() {
    let real = size_of::<LxEvent>() as u32;
    for bad in [0u32, 1, real - 1, real + 1, u32::MAX] {
        let mut e = event(LX_EV_CHAR, 0, b'a' as u64, 0);
        e.size = bad;
        assert_invalid(&e, INVALID_ARG);
    }
    // 严格等于才接受。
    assert!(matches!(
        decode(&event(LX_EV_CHAR, 0, b'a' as u64, 0)),
        Ok(DecodedEvent::Char { ch: b'a', .. })
    ));
}

#[test]
fn wrong_version_or_flags_is_invalid_argument() {
    let mut e = event(LX_EV_ENTER, 0, 0, 0);
    e.version = 0;
    assert_invalid(&e, INVALID_ARG);
    e.version = LX_ABI_VERSION + 1;
    assert_invalid(&e, INVALID_ARG);
    e.version = u32::MAX;
    assert_invalid(&e, INVALID_ARG);

    let mut f = event(LX_EV_ENTER, 0, 0, 0);
    f.flags = 1;
    assert_invalid(&f, INVALID_ARG);
    f.flags = u32::MAX;
    assert_invalid(&f, INVALID_ARG);
}

#[test]
fn none_and_unknown_kinds_are_invalid_event() {
    for kind in [LX_EV_NONE, 10, 42, 0x8000, u32::MAX] {
        assert_invalid(&event(kind, 7, 0, 0), INVALID_EV);
    }
}

#[test]
fn char_accepts_printable_ascii_only() {
    for ch in [0x20u8, b'0', b'A', b'z', 0x7e] {
        assert_eq!(
            decode(&event(LX_EV_CHAR, 11, ch as u64, 0)),
            Ok(DecodedEvent::Char { ch, now_ms: 11 })
        );
    }
    // 控制字符 / 高位 / 非 ASCII / 越界 / 高位非零。
    for bad in [
        0x00u64,
        0x01,
        0x1f,
        0x7f,
        0x80,
        0xff,
        0x100,
        0x4e2d,
        u64::MAX,
    ] {
        assert_invalid(&event(LX_EV_CHAR, 0, bad, 0), INVALID_EV);
    }
    // Char 的 arg1 必须为 0（严格拒绝未使用 payload）。
    assert_invalid(&event(LX_EV_CHAR, 0, b'a' as u64, 1), INVALID_EV);
}

#[test]
fn simple_events_decode_with_now_ms_and_reject_payload() {
    let cases: [(u32, DecodedEvent); 5] = [
        (LX_EV_BACKSPACE, DecodedEvent::Backspace { now_ms: 3 }),
        (LX_EV_SPACE, DecodedEvent::Space { now_ms: 3 }),
        (LX_EV_ENTER, DecodedEvent::Enter { now_ms: 3 }),
        (LX_EV_ESCAPE, DecodedEvent::Escape { now_ms: 3 }),
        (LX_EV_RESET, DecodedEvent::Reset { now_ms: 3 }),
    ];
    for (kind, expected) in cases {
        assert_eq!(decode(&event(kind, 3, 0, 0)), Ok(expected));
        // now_ms 任意 u64 合法，包括极值。
        let max = match expected {
            DecodedEvent::Backspace { .. } => DecodedEvent::Backspace { now_ms: u64::MAX },
            DecodedEvent::Space { .. } => DecodedEvent::Space { now_ms: u64::MAX },
            DecodedEvent::Enter { .. } => DecodedEvent::Enter { now_ms: u64::MAX },
            DecodedEvent::Escape { .. } => DecodedEvent::Escape { now_ms: u64::MAX },
            DecodedEvent::Reset { .. } => DecodedEvent::Reset { now_ms: u64::MAX },
            _ => unreachable!(),
        };
        assert_eq!(decode(&event(kind, u64::MAX, 0, 0)), Ok(max));
        // 保留字段必须为 0。
        assert_invalid(&event(kind, 0, 1, 0), INVALID_EV);
        assert_invalid(&event(kind, 0, 0, 1), INVALID_EV);
    }
}

#[test]
fn select_requires_u32_index_and_zero_arg1() {
    assert_eq!(
        decode(&event(LX_EV_SELECT, 5, 0, 0)),
        Ok(DecodedEvent::Select {
            index: 0,
            now_ms: 5
        })
    );
    assert_eq!(
        decode(&event(LX_EV_SELECT, 5, u64::from(u32::MAX), 0)),
        Ok(DecodedEvent::Select {
            index: u32::MAX,
            now_ms: 5
        })
    );
    // 高 32 位非零。
    for bad in [u64::from(u32::MAX) + 1, 1u64 << 32, u64::MAX] {
        assert_invalid(&event(LX_EV_SELECT, 0, bad, 0), INVALID_EV);
    }
    // arg1 必须为 0。
    assert_invalid(&event(LX_EV_SELECT, 0, 0, 1), INVALID_EV);
}

#[test]
fn move_delta_is_twos_complement_i16() {
    let wire = |v: i64| v as u64; // i16/i64 -> u64 二补码位型。
    let check = |kind: u32, v: i16| {
        let expected = match kind {
            LX_EV_MOVE_SELECTION => DecodedEvent::MoveSelection {
                delta: v,
                now_ms: 9,
            },
            _ => DecodedEvent::MovePage {
                delta: v,
                now_ms: 9,
            },
        };
        assert_eq!(decode(&event(kind, 9, 0, wire(i64::from(v)))), Ok(expected));
    };
    for kind in [LX_EV_MOVE_SELECTION, LX_EV_MOVE_PAGE] {
        for v in [0i16, 1, -1, i16::MIN, i16::MAX, -12345, 12345] {
            check(kind, v);
        }
        // 越界：32768 / -32769 及其它非 i16 位型。
        for bad in [32768i64, -32769, 65535, -65536, i64::MAX, i64::MIN] {
            assert_invalid(&event(kind, 0, 0, wire(bad)), INVALID_EV);
        }
        // arg0 必须为 0。
        assert_invalid(&event(kind, 0, 1, 0), INVALID_EV);
        // 注意：0xFFFF 不是 i16(-1) 的规范零扩展（规范位型是 0xFFFF_FFFF_FFFF_FFFF）。
        assert_invalid(&event(kind, 0, 0, 0xffff), INVALID_EV);
    }
}

#[test]
fn error_kinds_map_distinctly_and_input_is_not_mutated() {
    let bad = event(LX_EV_CHAR, 123, 0x00, 0);
    let snapshot = bad;
    let err = decode(&bad).unwrap_err();
    assert_eq!(err.status(), LxStatus::InvalidEvent);
    // 失败不修改输入（decode 只读指针）。
    assert_eq!(bad.size, snapshot.size);
    assert_eq!(bad.kind, snapshot.kind);
    assert_eq!(bad.now_ms, snapshot.now_ms);
    assert_eq!(bad.arg0, snapshot.arg0);

    let null_like = event(LX_EV_NONE, 0, 0, 0);
    assert_ne!(assert_invalid(&null_like, INVALID_EV).status(), INVALID_ARG);
}
