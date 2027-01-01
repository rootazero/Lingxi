use super::*;

const DOWN: u32 = 0x100;
const UP: u32 = 0x101;
const CHAR: u32 = 0x102;

#[test]
fn unavailable_manual_lookup_passes_down_and_repeat_to_host() {
    let mut input = Normalizer { lookup_disabled: true, ..Default::default() };
    let ctrl = Modifiers { ctrl: true, ..Default::default() };
    let scan = 0x35 << 16;
    assert!(!input.message(DOWN, 0xbf, scan, ctrl).0);
    input.lookup_disabled = false;
    assert!(!input.message(DOWN, 0xbf, scan | 1 << 30, ctrl).0);
    assert!(!input.message(UP, 0xbf, scan, ctrl).0);
    assert!(input.message(DOWN, 0xbf, scan, ctrl).0);
    input.lookup_disabled = true;
    assert!(input.message(DOWN, 0xbf, scan | 1 << 30, ctrl).0);
}

#[test]
fn manual_lookup_matches_the_physical_slash_and_control_only() {
    let mut input = Normalizer::default();
    let ctrl = Modifiers { ctrl: true, ..Default::default() };
    for key in [0xbf, 0xbd] {
        let (consumed, events) = input.message(DOWN, key, 0x35 << 16, ctrl);
        assert!(consumed);
        assert_eq!(events[0].logical_key, "Slash");
        assert!(!input.message(DOWN, key, 0x34 << 16, ctrl).0);
        assert!(!input.message(DOWN, key, 0x135 << 16, ctrl).0);
        assert!(!input.message(DOWN, key, 0x35 << 16, Modifiers { shift: true, ..ctrl }).0);
    }
}

#[test]
fn manual_lookup_repeat_keeps_the_original_consumption_until_release() {
    let mut input = Normalizer::default();
    let ctrl = Modifiers { ctrl: true, ..Default::default() };
    let slash = 0x35 << 16;
    let repeat = slash | (1 << 30);
    assert!(!input.message(DOWN, 0xbf, slash, Modifiers::default()).0);
    assert!(!input.message(DOWN, 0xbf, repeat, ctrl).0);
    input.message(UP, 0xbf, slash, ctrl);
    let (consumed, events) = input.message(DOWN, 0xbf, slash | 3, ctrl);
    assert!(consumed);
    assert_eq!(events.len(), 1);
    assert!(input.message(DOWN, 0xbf, repeat, Modifiers::default()).0);
    assert!(input.message(DOWN, 0xbf, repeat, ctrl).1.is_empty());
    input.message(UP, 0xbf, slash, Modifiers::default());
    assert!(input.message(DOWN, 0xbf, slash, ctrl).0);
    input.clear();
    assert!(!input.message(DOWN, 0xbf, repeat, ctrl).0);
}

#[test]
fn manual_lookup_consumes_slash_char_after_control_release_until_slash_up() {
    let mut input = Normalizer::default();
    let ctrl = Modifiers { ctrl: true, ..Default::default() };
    let plain = Modifiers::default();
    let slash = 0x35 << 16;
    let repeated = slash | (1 << 30);
    input.message(DOWN, 0x11, 0x1d << 16, ctrl);
    assert!(input.message(DOWN, 0xbf, slash, ctrl).0);
    input.message(UP, 0x11, 0x1d << 16, plain);
    assert_eq!(input.message(DOWN, 0xbf, repeated, plain), (true, vec![]));
    assert_eq!(input.message(CHAR, b'/' as usize, repeated, plain), (true, vec![]));
    input.message(UP, 0xbf, slash, plain);
    assert!(!input.message(DOWN, 0xbf, slash, plain).0);
    let (consumed, events) = input.message(CHAR, b'/' as usize, slash, plain);
    assert!(consumed);
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].decoded_text, "/");
}

#[test]
fn manual_lookup_consumes_other_layout_characters_by_physical_key() {
    let mut input = Normalizer::default();
    let ctrl = Modifiers { ctrl: true, ..Default::default() };
    let plain = Modifiers::default();
    let slash = 0x35 << 16;
    assert!(input.message(DOWN, 0xbd, slash, ctrl).0);
    assert_eq!(input.message(CHAR, b'-' as usize, slash, ctrl), (true, vec![]));
    input.message(UP, 0x11, 0x1d << 16, plain);
    for scan in [0x34, 0x135] {
        let (_, events) = input.message(CHAR, b'/' as usize, scan << 16, plain);
        assert_eq!(events[0].decoded_text, "/");
    }
    input.message(UP, 0xbd, slash, plain);
    assert!(!input.message(DOWN, 0xbd, slash, plain).0);
    assert_eq!(input.message(CHAR, b'-' as usize, slash, plain).1[0].decoded_text, "-");
}

#[test]
fn manual_lookup_consumes_shifted_repeat_after_control_release() {
    let mut input = Normalizer::default();
    let slash = 0x35 << 16;
    let repeat = slash | (1 << 30);
    let shift = Modifiers { shift: true, ..Default::default() };
    assert!(input.message(DOWN, 0xbf, slash, Modifiers { ctrl: true, ..Default::default() }).0);
    input.message(UP, 0x11, 0x1d << 16, Modifiers::default());
    input.message(DOWN, 0x10, 0x2a << 16, shift);
    assert_eq!(input.message(DOWN, 0xbf, repeat, shift), (true, vec![]));
    assert_eq!(input.message(CHAR, b'?' as usize, repeat, shift), (true, vec![]));
    input.message(UP, 0xbf, slash, shift);
    assert_eq!(input.message(CHAR, b'?' as usize, slash, shift).1[0].decoded_text, "?");
}

#[test]
fn window_input_decodes_utf16_pair_and_actual_char_repeat_count() {
    let mut input = Normalizer::default();
    assert!(
        input
            .message(CHAR, 0xd83d, 1, Modifiers::default())
            .1
            .is_empty()
    );
    let (consumed, events) = input.message(CHAR, 0xde42, 1, Modifiers::default());
    assert!(consumed);
    assert_eq!(events.len(), 1);
    assert_eq!(events[0].decoded_text, "🙂");
    let events = input
        .message(CHAR, 'é' as usize, (1 << 30) | 3, Modifiers::default())
        .1;
    assert_eq!(events.len(), 3);
    assert!(events.iter().all(|event| event.repeat));
    let events = input.message(CHAR, 'x' as usize, 3, Modifiers::default()).1;
    assert_eq!(events.len(), 3);
    assert_eq!(
        events.iter().map(|event| event.repeat).collect::<Vec<_>>(),
        [false, true, true]
    );
    assert!(
        events
            .iter()
            .all(|event| event.phase == "text" && event.decoded_text == "x")
    );
}

#[test]
fn window_input_command_char_is_suppressed_once_without_losing_next_text() {
    let mut input = Normalizer::default();
    let (consumed, events) = input.message(DOWN, 0x0d, 1, Modifiers::default());
    assert!(consumed);
    assert_eq!(events[0].logical_key, "Enter");
    assert_eq!(events[0].phase, "key_down");
    assert!(
        input
            .message(CHAR, 0x0d, 1, Modifiers::default())
            .1
            .is_empty()
    );
    let events = input.message(CHAR, 'x' as usize, 1, Modifiers::default()).1;
    assert_eq!(events[0].decoded_text, "x");
}

#[test]
fn window_input_modifiers_keep_side_keyup_caps_and_repeat_facts() {
    let mut input = Normalizer::default();
    let (_, events) = input.message(
        DOWN,
        0x10,
        1 | (0x36 << 16),
        Modifiers {
            shift: true,
            caps_lock: true,
            ..Modifiers::default()
        },
    );
    assert_eq!(events[0].logical_key, "ShiftRight");
    assert!(events[0].shift && events[0].caps_lock);
    let (_, events) = input.message(
        UP,
        0x10,
        (1 << 30) | (1 << 31) | (0x36 << 16) | 1,
        Modifiers::default(),
    );
    assert_eq!(events[0].phase, "key_up");
    assert_eq!(events[0].logical_key, "ShiftRight");
    assert!(
        !events[0].repeat,
        "key-up bit 30 is always set; it is not repeat evidence"
    );
    let (_, events) = input.message(DOWN, 0x14, 3, Modifiers::default());
    assert_eq!(events.len(), 3);
    assert_eq!(
        events.iter().map(|event| event.repeat).collect::<Vec<_>>(),
        [false, true, true]
    );

    let (_, events) = input.message(
        DOWN,
        0x14,
        (1 << 30) | 3,
        Modifiers {
            caps_lock: true,
            ..Modifiers::default()
        },
    );
    assert!(events.iter().all(|event| event.repeat && event.caps_lock));
}

#[test]
fn window_input_ctrl_alt_shortcut_forwards_but_right_alt_decoded_text_delivers() {
    let mut input = Normalizer::default();
    let ctrl_alt = Modifiers {
        ctrl: true,
        alt: true,
        ..Modifiers::default()
    };
    let (consumed, events) = input.message(DOWN, 0x51, 1, ctrl_alt);
    assert!(!consumed);
    assert_eq!(events[0].logical_key, "Unidentified");
    assert!(events[0].decoded_text.is_empty());
    assert!(!input.message(CHAR, '@' as usize, 1, ctrl_alt).0);
    let alt_gr = Modifiers {
        right_alt: true,
        ..ctrl_alt
    };
    let (consumed, events) = input.message(CHAR, '@' as usize, 1, alt_gr);
    assert!(consumed);
    assert!(events[0].alt_gr && events[0].ctrl && events[0].alt);
    assert_eq!(events[0].decoded_text, "@");
}

#[test]
fn window_input_unknown_dead_ime_system_and_control_text_forward() {
    let mut input = Normalizer::default();
    for message in [0x103, 0x104, 0x105, 0x106, 0x107, 0x10d, 0x10e, 0x10f] {
        assert!(!input.message(message, 0, 1, Modifiers::default()).0);
    }
    assert!(!input.message(DOWN, 0x70, 1, Modifiers::default()).0);
    assert!(
        !input
            .message(
                CHAR,
                1,
                1,
                Modifiers {
                    ctrl: true,
                    ..Modifiers::default()
                }
            )
            .0
    );
    assert!(!input.message(CHAR, 0xdc00, 1, Modifiers::default()).0);
}

#[test]
fn window_input_clear_discards_pending_surrogate_and_command() {
    let mut input = Normalizer::default();
    input.message(CHAR, 0xd83d, 1, Modifiers::default());
    input.clear();
    assert!(!input.message(CHAR, 0xde42, 1, Modifiers::default()).0);
    assert_eq!(
        input.message(CHAR, 'x' as usize, 1, Modifiers::default()).1[0].decoded_text,
        "x"
    );
}

use std::sync::atomic::{AtomicUsize, Ordering};
use std::task::Wake;

#[derive(Default)]
struct WakeCount(AtomicUsize);
impl Wake for WakeCount {
    fn wake(self: Arc<Self>) {
        self.0.fetch_add(1, Ordering::SeqCst);
    }
}

#[test]
fn window_input_inbox_wakes_for_delivery_and_close_without_polling() {
    let inbox = Arc::new(Inbox::default());
    let wakes = Arc::new(WakeCount::default());
    let waker = Waker::from(wakes.clone());
    let mut cx = Context::from_waker(&waker);
    inbox.set_active(true);
    inbox.focus(true);
    assert!(Pin::new(&mut inbox.next()).poll(&mut cx).is_pending());
    assert!(inbox.message(CHAR, 'a' as usize, 1, Modifiers::default()));
    assert_eq!(wakes.0.load(Ordering::SeqCst), 1);
    let Poll::Ready(Some(event)) = Pin::new(&mut inbox.next()).poll(&mut cx) else {
        panic!("input not delivered")
    };
    assert_eq!(event.decoded_text, "a");
    assert!(Pin::new(&mut inbox.next()).poll(&mut cx).is_pending());
    inbox.close();
    assert_eq!(wakes.0.load(Ordering::SeqCst), 2);
    assert!(matches!(
        Pin::new(&mut inbox.next()).poll(&mut cx),
        Poll::Ready(None)
    ));
    assert!(!inbox.message(CHAR, 'b' as usize, 1, Modifiers::default()));
}

#[test]
fn window_input_preferences_gate_clears_queue_and_partial_utf16_without_replay() {
    let inbox = Arc::new(Inbox::default());
    inbox.set_active(true);
    inbox.focus(true);
    inbox.message(CHAR, 'a' as usize, 1, Modifiers::default());
    inbox.message(CHAR, 0xd83d, 1, Modifiers::default());
    inbox.set_active(false);
    assert!(!inbox.message(CHAR, 'b' as usize, 1, Modifiers::default()));
    inbox.set_active(true);
    assert!(!inbox.message(CHAR, 0xde42, 1, Modifiers::default()));
    let waker = Waker::from(Arc::new(WakeCount::default()));
    assert!(
        Pin::new(&mut inbox.next())
            .poll(&mut Context::from_waker(&waker))
            .is_pending()
    );
}

#[test]
fn window_input_focus_loss_delivers_boundary_instead_of_stale_text_or_modifiers() {
    let inbox = Arc::new(Inbox::default());
    inbox.set_active(true);
    inbox.focus(true);
    inbox.message(
        DOWN,
        0x10,
        1,
        Modifiers {
            shift: true,
            ..Modifiers::default()
        },
    );
    inbox.message(CHAR, 'x' as usize, 1, Modifiers::default());
    inbox.focus(false);
    let waker = Waker::from(Arc::new(WakeCount::default()));
    let mut cx = Context::from_waker(&waker);
    let Poll::Ready(Some(event)) = Pin::new(&mut inbox.next()).poll(&mut cx) else {
        panic!("focus boundary missing")
    };
    assert_eq!(event.phase, "focus_lost");
    assert!(event.decoded_text.is_empty() && !event.shift && !event.ctrl);
    assert!(!inbox.message(CHAR, 'a' as usize, 1, Modifiers::default()));
    inbox.focus(true);
    assert!(Pin::new(&mut inbox.next()).poll(&mut cx).is_pending());
}

#[test]
fn window_input_close_drops_pending_events_and_cannot_be_reopened() {
    let inbox = Arc::new(Inbox::default());
    inbox.set_active(true);
    inbox.focus(true);
    inbox.message(CHAR, 'a' as usize, 1, Modifiers::default());
    inbox.close();
    inbox.set_active(true);
    inbox.focus(true);
    let waker = Waker::from(Arc::new(WakeCount::default()));
    assert!(matches!(
        Pin::new(&mut inbox.next()).poll(&mut Context::from_waker(&waker)),
        Poll::Ready(None)
    ));
    assert!(!inbox.message(DOWN, 0x0d, 1, Modifiers::default()));
}

#[test]
fn window_input_fast_focus_return_keeps_loss_boundary_before_new_text() {
    let inbox = Arc::new(Inbox::default());
    inbox.set_active(true);
    inbox.focus(true);
    inbox.message(CHAR, 's' as usize, 1, Modifiers::default());
    inbox.focus(false);
    inbox.focus(true);
    inbox.message(CHAR, 'n' as usize, 1, Modifiers::default());
    let waker = Waker::from(Arc::new(WakeCount::default()));
    let mut cx = Context::from_waker(&waker);
    let Poll::Ready(Some(boundary)) = Pin::new(&mut inbox.next()).poll(&mut cx) else {
        panic!("boundary missing")
    };
    assert_eq!(boundary.phase, "focus_lost");
    let Poll::Ready(Some(text)) = Pin::new(&mut inbox.next()).poll(&mut cx) else {
        panic!("new text missing")
    };
    assert_eq!(text.decoded_text, "n");
}

#[cfg(target_os = "windows")]
#[test]
fn window_input_late_ui_install_refuses_disposed_capture_before_discovery() {
    let inbox = Arc::new(Inbox::default());
    inbox.close();
    assert_eq!(
        native::install(inbox, "input-preview"),
        Err("capture_disposed_before_install".into())
    );
}

#[cfg(target_os = "windows")]
#[test]
fn window_input_conversion_preserves_typed_facts_and_rejects_unknown_phase() {
    use lingxi_windows::{InputPhase, WindowInput};
    let input = WindowInput {
        phase: InputPhase::Text,
        logical_key: "@".into(),
        decoded_text: "@".into(),
        shift: false,
        ctrl: true,
        alt: true,
        meta: false,
        caps_lock: true,
        alt_gr: true,
        repeat: true,
    };
    let object = WindowInputObject::from(input.clone());
    assert_eq!(object.phase, "text");
    assert_eq!(WindowInput::try_from(object.clone()), Ok(input));
    assert_eq!(
        WindowInput::try_from(WindowInputObject {
            phase: "keydown".into(),
            ..object
        }),
        Err("unknown_window_input_phase")
    );
}

#[cfg(target_os = "windows")]
mod capture_target {
    use super::*;
    use native::{WindowIdentity, select_target};

    fn settings_and_preview() -> Vec<WindowIdentity> {
        vec![
            WindowIdentity {
                hwnd: 10,
                title: "灵犀偏好设置".into(),
                class: "NshWindow".into(),
                process: 42,
                thread: 7,
                visible: true,
                owner: None,
            },
            WindowIdentity {
                hwnd: 20,
                title: "灵犀输入预览".into(),
                class: "NshWindow".into(),
                process: 42,
                thread: 7,
                visible: true,
                owner: Some(10),
            },
            // NSH's app host: never shown, and titled like the settings window.
            WindowIdentity {
                hwnd: 5,
                title: "灵犀偏好设置".into(),
                class: "NshWindow".into(),
                process: 42,
                thread: 7,
                visible: false,
                owner: None,
            },
        ]
    }

    #[test]
    fn window_input_target_selects_preview_with_verified_settings_owner() {
        let mut windows = settings_and_preview();
        windows.push(WindowIdentity {
            hwnd: 30,
            title: "Other renderer".into(),
            class: "NshWindow".into(),
            process: 42,
            thread: 7,
            visible: true,
            owner: None,
        });
        assert_eq!(select_target("input-preview", &windows, 42, 7, 20), Ok(20));
        windows.reverse();
        assert_eq!(select_target("input-preview", &windows, 42, 7, 20), Ok(20));
    }

    #[test]
    fn window_input_target_rejects_wrong_app_role_missing_and_ambiguous_windows() {
        let windows = settings_and_preview();
        assert!(select_target("main", &windows, 42, 7, 20).is_err());
        assert!(select_target("", &windows, 42, 7, 20).is_err());
        for role in 0..2 {
            let mut missing = windows.clone();
            missing.remove(role);
            assert!(select_target("input-preview", &missing, 42, 7, 20).is_err());
            let mut wrong_title = windows.clone();
            wrong_title[role].title.push('x');
            assert!(select_target("input-preview", &wrong_title, 42, 7, 20).is_err());
        }
        let mut duplicate = windows.clone();
        let mut extra = windows[1].clone();
        extra.hwnd = 30;
        extra.visible = false; // A hidden duplicate must not escape the ambiguity check.
        duplicate.push(extra);
        assert!(select_target("input-preview", &duplicate, 42, 7, 20).is_err());
        let mut owned_by_host = windows;
        owned_by_host[1].owner = Some(5);
        assert!(select_target("input-preview", &owned_by_host, 42, 7, 20).is_err());
    }

    #[test]
    fn window_input_target_rejects_unverified_preview_or_settings_facts() {
        for role in 0..2 {
            for invalid_fact in 0..4 {
                let mut windows = settings_and_preview();
                match invalid_fact {
                    0 => windows[role].process = 99,
                    1 => windows[role].thread = 99,
                    2 => windows[role].class = "OtherClass".into(),
                    _ => windows[role].visible = false,
                }
                assert!(
                    select_target("input-preview", &windows, 42, 7, 20).is_err(),
                    "accepted role {role}, invalid fact {invalid_fact}"
                );
            }
        }
    }

    #[test]
    fn window_input_target_rejects_wrong_owner_and_arbitrary_foreground() {
        let windows = settings_and_preview();
        assert!(select_target("input-preview", &windows, 42, 7, 10).is_err());
        assert!(select_target("input-preview", &windows, 42, 7, 30).is_err());
        for owner in [None, Some(20), Some(30)] {
            let mut wrong_owner = windows.clone();
            wrong_owner[1].owner = owner;
            assert!(select_target("input-preview", &wrong_owner, 42, 7, 20).is_err());
        }
        let mut nested_settings = windows;
        nested_settings[0].owner = Some(30);
        assert!(select_target("input-preview", &nested_settings, 42, 7, 20).is_err());
    }
}

#[test]
fn candidate_key_release_identifies_only_its_digit_or_space() {
    let mut input = Normalizer::default();
    for (vk, text) in [(0x31, "1"), (0x69, "9"), (0x30, "0"), (0x20, " ")] {
        let (_, down) = input.message(DOWN, vk, 1, Modifiers::default());
        assert_eq!(down[0].logical_key, "Unidentified");
        let (consumed, chars) = input.message(CHAR, text.as_bytes()[0] as usize, 3, Modifiers::default());
        assert!(consumed);
        assert_eq!(chars.iter().map(|event| event.repeat).collect::<Vec<_>>(), [false, true, true]);
        let (_, up) = input.message(UP, vk, 1 << 30, Modifiers::default());
        assert_eq!(up[0].logical_key, text);
        assert!(!up[0].repeat);
    }
}

#[test]
fn candidate_navigation_uses_arrow_down_events_and_only_punctuation_text() {
    let mut input = Normalizer::default();
    for (vk, key) in [(0x28, "ArrowDown"), (0x26, "ArrowUp")] {
        let (consumed, down) = input.message(DOWN, vk, 1, Modifiers::default());
        assert!(consumed);
        assert_eq!(down.len(), 1);
        assert_eq!(down[0].logical_key, key);
        assert_eq!(down[0].phase, "key_down");
        assert!(down[0].decoded_text.is_empty());
    }
    for (vk, text) in [(0xdb, "["), (0xdd, "]"), (0xbb, "="), (0xbd, "-")] {
        let (consumed, down) = input.message(DOWN, vk, 1, Modifiers::default());
        assert!(!consumed);
        assert_eq!(down[0].logical_key, "Unidentified");
        assert!(down[0].decoded_text.is_empty());
        let (consumed, chars) = input.message(CHAR, text.as_bytes()[0] as usize, 1, Modifiers::default());
        assert!(consumed);
        assert_eq!(chars.len(), 1);
        assert_eq!(chars[0].phase, "text");
        assert_eq!(chars[0].decoded_text, text);
        let (_, up) = input.message(UP, vk, 1 << 30, Modifiers::default());
        assert_eq!(up[0].logical_key, "Unidentified");
        assert!(up[0].decoded_text.is_empty());
    }
}
