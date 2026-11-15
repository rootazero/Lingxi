use super::*;

const DOWN: u32 = 0x100;
const UP: u32 = 0x101;
const CHAR: u32 = 0x102;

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
        native::install(inbox),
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
