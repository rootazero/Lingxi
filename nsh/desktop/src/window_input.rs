// Input capture for the explicitly identified NSH input-preview renderer.
use nsh_core::prelude::*;

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct WindowInputObject {
    pub phase: String,
    pub logical_key: String,
    pub decoded_text: String,
    pub shift: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub meta: bool,
    pub caps_lock: bool,
    pub alt_gr: bool,
    pub repeat: bool,
}

#[derive(Debug, Clone, Copy, Default)]
struct Modifiers {
    shift: bool,
    ctrl: bool,
    alt: bool,
    meta: bool,
    caps_lock: bool,
    right_alt: bool,
}

#[derive(Default)]
struct Normalizer {
    high_surrogate: Option<u16>,
    command_char: Option<u16>,
    lookup_held: bool,
    lookup_disabled: bool,
}

impl Normalizer {
    fn message(
        &mut self,
        message: u32,
        key: usize,
        bits: isize,
        modifiers: Modifiers,
    ) -> (bool, Vec<WindowInputObject>) {
        let repeat = message != 0x101 && message != 0x105 && bits & (1 << 30) != 0;
        let count = ((bits as usize) & 0xffff).max(1);
        let extended = bits & (1 << 24) != 0;
        // Set 1 scan code for the physical slash key, independent of the current layout.
        let slash = !extended && (bits >> 16) & 0xff == 0x35;
        if matches!(message, 0x100 | 0x101 | 0x104 | 0x105) {
            self.high_surrogate = None;
            self.command_char = None;
            let down = matches!(message, 0x100 | 0x104);
            if slash && repeat && self.lookup_held {
                return (true, Vec::new());
            }
            let lookup = !self.lookup_disabled && slash && !repeat && modifiers.ctrl
                && !modifiers.shift && !modifiers.alt && !modifiers.meta;
            if slash && !repeat {
                self.lookup_held = message == 0x100 && lookup;
            }
            // WM_CHAR owns text on press. On release there is no WM_CHAR, so
            // identify the corresponding choice without dispatching a second press.
            const DIGITS: [&str; 10] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"];
            let logical = match key {
                0x30..=0x39 if !down => DIGITS[key - 0x30],
                0x60..=0x69 if !down => DIGITS[key - 0x60],
                0x20 if !down => " ",
                _ if lookup => "Slash",
                0x10 => {
                    if (bits >> 16) & 0xff == 0x36 {
                        "ShiftRight"
                    } else {
                        "ShiftLeft"
                    }
                }
                0xa0 => "ShiftLeft",
                0xa1 => "ShiftRight",
                0x11 => {
                    if extended {
                        "ControlRight"
                    } else {
                        "ControlLeft"
                    }
                }
                0xa2 => "ControlLeft",
                0xa3 => "ControlRight",
                0x12 => {
                    if extended {
                        "AltRight"
                    } else {
                        "AltLeft"
                    }
                }
                0xa4 => "AltLeft",
                0xa5 => "AltRight",
                0x5b => "MetaLeft",
                0x5c => "MetaRight",
                0x14 => "CapsLock",
                0x08 => "Backspace",
                0x09 => "Tab",
                0x0d => "Enter",
                0x1b => "Escape",
                0x21 => "PageUp",
                0x22 => "PageDown",
                0x25 => "ArrowLeft",
                0x26 => "ArrowUp",
                0x27 => "ArrowRight",
                0x28 => "ArrowDown",
                _ => "Unidentified",
            };
            let command = matches!(key, 0x08 | 0x09 | 0x0d | 0x1b | 0x21 | 0x22 | 0x25..=0x28);
            let consume =
                message == 0x100 && (lookup || (command && !modifiers.ctrl && !modifiers.alt && !modifiers.meta));
            if consume && !lookup && matches!(key, 0x08 | 0x09 | 0x0d | 0x1b) {
                self.command_char = Some(key as u16);
            }
            return (
                consume,
                modifiers.events(
                    if down { "key_down" } else { "key_up" },
                    logical,
                    String::new(),
                    repeat,
                    false,
                    if down && !lookup { count } else { 1 },
                ),
            );
        }
        if message != 0x102 {
            if matches!(message, 0x103..=0x107 | 0x10d..=0x10f) {
                self.clear();
            }
            return (false, Vec::new());
        }
        if self.lookup_held && slash {
            return (true, Vec::new());
        }
        if self
            .command_char
            .take()
            .is_some_and(|character| usize::from(character) == key)
        {
            return (true, Vec::new());
        }
        // Only actual WM_CHAR text with right Alt + Ctrl is an AltGr text route.
        // Physical Ctrl+Alt shortcuts and all system messages still reach DefSubclassProc.
        let alt_gr = modifiers.ctrl && modifiers.alt && modifiers.right_alt && !modifiers.meta;
        if modifiers.meta || ((modifiers.ctrl || modifiers.alt) && !alt_gr) || key > 0xffff {
            self.high_surrogate = None;
            return (false, Vec::new());
        }
        let unit = key as u16;
        if (0xd800..=0xdbff).contains(&unit) {
            self.high_surrogate = Some(unit);
            return (true, Vec::new());
        }
        let character = if (0xdc00..=0xdfff).contains(&unit) {
            let Some(high) = self.high_surrogate.take() else {
                return (false, Vec::new());
            };
            char::from_u32(0x10000 + ((u32::from(high) - 0xd800) << 10) + u32::from(unit) - 0xdc00)
        } else {
            self.high_surrogate = None;
            char::from_u32(u32::from(unit))
        };
        let Some(character) = character.filter(|character| !character.is_control()) else {
            return (false, Vec::new());
        };
        let text = character.to_string();
        (
            true,
            modifiers.events("text", &text, text.clone(), repeat, alt_gr, count),
        )
    }

    fn clear(&mut self) {
        self.lookup_held = false;
        self.high_surrogate = None;
        self.command_char = None;
    }
}

impl Modifiers {
    fn events(
        self,
        phase: &str,
        key: &str,
        text: String,
        repeat: bool,
        alt_gr: bool,
        count: usize,
    ) -> Vec<WindowInputObject> {
        (0..count)
            .map(|index| self.event(phase, key, text.clone(), repeat || index > 0, alt_gr))
            .collect()
    }

    fn event(
        self,
        phase: &str,
        key: &str,
        text: String,
        repeat: bool,
        alt_gr: bool,
    ) -> WindowInputObject {
        WindowInputObject {
            phase: phase.into(),
            logical_key: key.into(),
            decoded_text: text,
            shift: self.shift,
            ctrl: self.ctrl,
            alt: self.alt,
            meta: self.meta,
            caps_lock: self.caps_lock,
            alt_gr,
            repeat,
        }
    }
}

use std::{
    cell::Cell,
    collections::VecDeque,
    future::Future,
    pin::Pin,
    rc::Rc,
    sync::{Arc, Mutex, MutexGuard},
    task::{Context, Poll, Waker},
};

#[derive(Default)]
struct InboxState {
    active: bool,
    closed: bool,
    focused: bool,
    queue: VecDeque<WindowInputObject>,
    emitted: VecDeque<WindowInputObject>,
    waker: Option<Waker>,
    normalizer: Normalizer,
}

#[derive(Default)]
struct Inbox(Mutex<InboxState>);

impl Inbox {
    fn with_active(active: bool) -> Self {
        Self(Mutex::new(InboxState {
            active,
            ..InboxState::default()
        }))
    }

    fn lock(&self) -> MutexGuard<'_, InboxState> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
    fn set_active(&self, active: bool) {
        let mut state = self.lock();
        if !state.closed && state.active != active {
            state.active = active;
            state.queue.clear();
            state.emitted.clear();
            state.normalizer.clear();
        }
    }
    fn close(&self) {
        let wake = {
            let mut state = self.lock();
            state.closed = true;
            state.active = false;
            state.queue.clear();
            state.emitted.clear();
            state.normalizer.clear();
            state.waker.take()
        };
        if let Some(wake) = wake {
            wake.wake();
        }
    }
    fn message(&self, message: u32, key: usize, bits: isize, modifiers: Modifiers) -> bool {
        let (consumed, wake) = {
            let mut state = self.lock();
            if state.closed || !state.active || !state.focused {
                return false;
            }
            let (consumed, events) = state.normalizer.message(message, key, bits, modifiers);
            let wake = if events.is_empty() {
                None
            } else {
                state.waker.take()
            };
            state.queue.extend(events);
            (consumed, wake)
        };
        if let Some(wake) = wake {
            wake.wake();
        }
        consumed
    }
    fn focus(&self, focused: bool) {
        let wake = {
            let mut state = self.lock();
            if state.closed || state.focused == focused {
                return;
            }
            state.focused = focused;
            state.emitted.clear();
            if focused {
                // A quick loss/return must still reset the host's modifier/quote state.
                state.queue.retain(|event| event.phase == "focus_lost");
            } else {
                state.queue.clear();
            }
            state.normalizer.clear();
            if state.active && !focused {
                state.queue.push_back(Modifiers::default().event(
                    "focus_lost",
                    "",
                    String::new(),
                    false,
                    false,
                ));
            }
            state.waker.take()
        };
        if let Some(wake) = wake {
            wake.wake();
        }
    }
    fn next(self: &Arc<Self>) -> NextInput {
        NextInput(self.clone())
    }
}

struct NextInput(Arc<Inbox>);
impl Future for NextInput {
    type Output = Option<WindowInputObject>;
    fn poll(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        let mut state = self.0.lock();
        if state.closed {
            return Poll::Ready(None);
        }
        if let Some(event) = state.queue.pop_front() {
            return Poll::Ready(Some(event));
        }
        state.waker = Some(cx.waker().clone());
        Poll::Pending
    }
}

#[cfg(test)]
#[path = "window_input_tests.rs"]
mod tests;

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct OwnedWindowInputPayload {
    pub session: u64,
    pub input: WindowInputObject,
}

#[derive(Debug, Clone, PartialEq, JsObject)]
pub struct WindowInputStatusObject {
    pub session: u64,
    pub available: bool,
    pub error: String,
}

#[derive(Debug, Clone, PartialEq, Props)]
pub struct OwnedWindowInputProps {
    /// Stable app window id; the native adapter also verifies exact preview/Settings titles.
    pub window_id: Prop<String>,
    /// Enable only after Workbench has released its old keymap. False in Preferences.
    #[prop(default)]
    pub active: Prop<bool>,
    /// Identity of the current capture mount. Changes restart the owned capture task.
    #[prop(default)]
    pub session: Prop<u64>,
}

#[derive(Debug, Clone, PartialEq, Event)]
pub enum OwnedWindowInputEvent {
    /// An owned normalized value, delivered on the engine thread with its mount identity.
    #[args(input)]
    Input(OwnedWindowInputPayload),
    /// Whether the renderer could be proved and its capture installed.
    #[args(status)]
    Status(WindowInputStatusObject),
}

/// Captures input only from the verified foreground input preview owned by Settings.
#[component]
pub fn OwnedWindowInput(
    props: OwnedWindowInputProps,
    cx: Scope<OwnedWindowInputEvent>,
) -> impl IntoElement {
    let current = Arc::new(Mutex::new(None::<Arc<Inbox>>));
    let current_active = Rc::new(Cell::new(props.active.get()));
    let session_current = current.clone();
    let session_active = current_active.clone();
    effect(move || {
        let session = props.session.get();
        let window_id = props.window_id.get();
        let inbox = Arc::new(Inbox::with_active(session_active.get()));
        let previous = session_current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .replace(inbox.clone());
        if let Some(previous) = previous {
            drop(CaptureLifetime(previous));
        }
        let cx = cx.clone();
        spawn(async move {
            let capture = inbox.clone();
            let status =
                match run_on_main_thread(move || native::install(capture, &window_id)).await {
                    Ok(result) => result,
                    Err(error) => Err(format!("main_thread_dispatch: {error:?}")),
                };
            let available = status.is_ok();
            cx.emit(OwnedWindowInputEvent::Status(WindowInputStatusObject {
                session,
                available,
                error: status.err().unwrap_or_default(),
            }));
            if !available {
                inbox.close();
                return;
            }
            while let Some(event) = inbox.next().await {
                if event.phase != "focus_lost" {
                    let mut state = inbox.lock();
                    if state.focused && state.active && !state.closed {
                        if state.emitted.len() == 128 { state.emitted.pop_front(); }
                        state.emitted.push_back(event.clone());
                    }
                }
                cx.emit(OwnedWindowInputEvent::Input(OwnedWindowInputPayload {
                    session,
                    input: event,
                }));
            }
            cx.emit(OwnedWindowInputEvent::Status(WindowInputStatusObject {
                session,
                available: false,
                error: "owned_window_closed".into(),
            }));
        });
    });
    let active_current = current.clone();
    let active_state = current_active.clone();
    effect(move || {
        let active = props.active.get();
        active_state.set(active);
        if let Some(inbox) = active_current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
        {
            inbox.set_active(active);
        }
    });
    let cleanup_current = current.clone();
    cleanup(move || {
        if let Some(inbox) = cleanup_current
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
        {
            drop(CaptureLifetime(inbox));
        }
    });
    view()
}

struct CaptureLifetime(Arc<Inbox>);
impl Drop for CaptureLifetime {
    fn drop(&mut self) {
        self.0.close();
        let inbox = self.0.clone();
        // Drop does not cancel the queued public UI task.
        drop(run_on_main_thread(move || native::remove(&inbox)));
    }
}

#[cfg(target_os = "windows")]
impl From<lingxi_windows::WindowInput> for WindowInputObject {
    fn from(input: lingxi_windows::WindowInput) -> Self {
        use lingxi_windows::InputPhase;
        Self {
            phase: match input.phase {
                InputPhase::KeyDown => "key_down",
                InputPhase::KeyUp => "key_up",
                InputPhase::Text => "text",
                InputPhase::FocusLost => "focus_lost",
            }
            .into(),
            logical_key: input.logical_key,
            decoded_text: input.decoded_text,
            shift: input.shift,
            ctrl: input.ctrl,
            alt: input.alt,
            meta: input.meta,
            caps_lock: input.caps_lock,
            alt_gr: input.alt_gr,
            repeat: input.repeat,
        }
    }
}

#[cfg(target_os = "windows")]
impl TryFrom<WindowInputObject> for lingxi_windows::WindowInput {
    type Error = &'static str;
    fn try_from(input: WindowInputObject) -> Result<Self, Self::Error> {
        use lingxi_windows::InputPhase;
        let phase = match input.phase.as_str() {
            "key_down" => InputPhase::KeyDown,
            "key_up" => InputPhase::KeyUp,
            "text" => InputPhase::Text,
            "focus_lost" => InputPhase::FocusLost,
            _ => return Err("unknown_window_input_phase"),
        };
        Ok(Self {
            phase,
            logical_key: input.logical_key,
            decoded_text: input.decoded_text,
            shift: input.shift,
            ctrl: input.ctrl,
            alt: input.alt,
            meta: input.meta,
            caps_lock: input.caps_lock,
            alt_gr: input.alt_gr,
            repeat: input.repeat,
        })
    }
}

#[cfg(not(target_os = "windows"))]
mod native {
    use super::*;
    pub(super) fn install(_: Arc<Inbox>, _: &str) -> Result<(), String> {
        Err("owned_window_input_unavailable_on_this_platform".into())
    }
    pub(super) fn remove(_: &Arc<Inbox>) -> Result<(), String> {
        Ok(())
    }
}

pub(crate) fn set_lookup_available(available: bool) {
    #[cfg(target_os = "windows")]
    native::set_lookup_available(available);
    #[cfg(not(target_os = "windows"))]
    let _ = available;
}

pub(crate) fn verified_workbench_target(event: Option<&WindowInputObject>) -> bool {
    #[cfg(target_os = "windows")]
    { native::verified_capture(event) }
    #[cfg(not(target_os = "windows"))]
    { let _ = event; false }
}

#[cfg(target_os = "windows")]
mod native {
    use super::*;
    use std::{
        cell::RefCell,
        collections::HashMap,
        panic::{AssertUnwindSafe, catch_unwind},
    };
    use windows::{
        Win32::{
            Foundation::{HWND, LPARAM, LRESULT, WPARAM},
            System::Threading::{GetCurrentProcessId, GetCurrentThreadId},
            UI::{
                Input::KeyboardAndMouse::{GetFocus, GetKeyState},
                Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass},
                WindowsAndMessaging::{
                    EnumThreadWindows, GW_OWNER, GetClassNameW, GetForegroundWindow, GetWindow,
                    GetWindowTextW, GetWindowThreadProcessId, IsWindowVisible, WM_ACTIVATEAPP,
                    WM_KILLFOCUS, WM_NCDESTROY, WM_SETFOCUS,
                },
            },
        },
        core::BOOL,
    };

    pub(super) struct Capture {
        hwnd: HWND,
        inbox: Arc<Inbox>,
    }
    thread_local! {
        // HWNDs and subclass ownership never leave the renderer UI thread.
        pub(super) static CAPTURES: RefCell<HashMap<usize, Capture>> = RefCell::new(HashMap::new());
    }

    #[derive(Clone)]
    pub(super) struct WindowIdentity {
        pub(super) hwnd: usize,
        pub(super) title: String,
        pub(super) class: String,
        pub(super) process: u32,
        pub(super) thread: u32,
        pub(super) visible: bool,
        pub(super) owner: Option<usize>,
    }

    // Bounded adapter until NSH exposes a public WindowRef -> HWND mapping. The preview's
    // exact title must be unique even among hidden/non-NSH windows on this UI thread. The
    // settings window is the preview's owner: NSH's hidden app host has the same title.
    pub(super) fn select_target(
        window_id: &str,
        windows: &[WindowIdentity],
        process: u32,
        thread: u32,
        foreground: usize,
    ) -> Result<usize, String> {
        if window_id != "input-preview" {
            return Err("owned_window_target_id_mismatch".into());
        }
        let previews: Vec<_> = windows
            .iter()
            .filter(|window| window.title == "灵犀输入预览")
            .collect();
        let [preview] = previews[..] else {
            return Err(format!(
                "owned_window_preview_title_count_{}",
                previews.len()
            ));
        };
        let settings = windows
            .iter()
            .find(|window| preview.owner == Some(window.hwnd) && window.title == "灵犀偏好设置")
            .ok_or("owned_window_wrong_settings_owner")?;
        for (window, role) in [(preview, "preview"), (settings, "settings")] {
            if window.process != process
                || window.thread != thread
                || window.class != "NshWindow"
                || !window.visible
            {
                return Err(format!("owned_window_{role}_unverified"));
            }
        }
        if settings.owner.is_some() {
            return Err("owned_window_wrong_settings_owner".into());
        }
        if foreground != preview.hwnd {
            return Err("owned_window_not_foreground".into());
        }
        Ok(preview.hwnd)
    }

    unsafe extern "system" fn enumerate(hwnd: HWND, data: LPARAM) -> BOOL {
        let result = catch_unwind(AssertUnwindSafe(|| {
            let candidates = unsafe { &mut *(data.0 as *mut Vec<WindowIdentity>) };
            let mut class = [0u16; 64];
            let class_length = unsafe { GetClassNameW(hwnd, &mut class) } as usize;
            let mut title = [0u16; 256];
            let title_length = unsafe { GetWindowTextW(hwnd, &mut title) } as usize;
            let mut process = 0;
            let thread = unsafe { GetWindowThreadProcessId(hwnd, Some(&mut process)) };
            // A null HWND means no owner; the Windows binding exposes it as Err.
            let owner = unsafe { GetWindow(hwnd, GW_OWNER) }
                .ok()
                .map(|owner| owner.0 as usize);
            candidates.push(WindowIdentity {
                hwnd: hwnd.0 as usize,
                title: String::from_utf16_lossy(&title[..title_length]),
                class: String::from_utf16_lossy(&class[..class_length]),
                process,
                thread,
                visible: unsafe { IsWindowVisible(hwnd) }.as_bool(),
                owner,
            });
        }));
        BOOL(i32::from(result.is_ok()))
    }

    // The NSH bridge executes on the engine thread, not the UI thread which owns
    // CAPTURES. Publish only the HWND verified at install and a weak lifetime.
    static PROVEN_CAPTURE: Mutex<Option<(usize, std::sync::Weak<Inbox>)>> = Mutex::new(None);

    pub(super) fn set_lookup_available(available: bool) {
        let proof = PROVEN_CAPTURE.lock().unwrap_or_else(std::sync::PoisonError::into_inner).clone();
        if let Some(inbox) = proof.and_then(|(_, inbox)| inbox.upgrade()) {
            inbox.lock().normalizer.lookup_disabled = !available;
        }
    }

    pub(super) fn verified_capture(event: Option<&WindowInputObject>) -> bool {
        let proof = PROVEN_CAPTURE.lock().unwrap_or_else(std::sync::PoisonError::into_inner).clone();
        let Some((hwnd, inbox)) = proof else { return false };
        if unsafe { GetForegroundWindow() }.0 as usize != hwnd { return false; }
        let Some(inbox) = inbox.upgrade() else { return false };
        let mut state = inbox.lock();
        if state.closed || !state.active || !state.focused { return false; }
        match event {
            None => true,
            Some(event) if state.emitted.front() == Some(event) => {
                state.emitted.pop_front();
                true
            }
            Some(_) => false,
        }
    }

    fn resolve_target(window_id: &str) -> Result<HWND, String> {
        let thread = unsafe { GetCurrentThreadId() };
        let process = unsafe { GetCurrentProcessId() };
        let mut candidates = Vec::<WindowIdentity>::new();
        if !unsafe {
            EnumThreadWindows(
                thread,
                Some(enumerate),
                LPARAM((&mut candidates as *mut Vec<WindowIdentity>) as isize),
            )
        }
        .as_bool()
        {
            return Err("enumerate_owned_window_failed".into());
        }
        Ok(HWND(select_target(
            window_id,
            &candidates,
            process,
            thread,
            unsafe { GetForegroundWindow() }.0 as usize,
        )? as *mut _))
    }

    pub(super) fn install(inbox: Arc<Inbox>, window_id: &str) -> Result<(), String> {
        let mut state = inbox.lock();
        if state.closed {
            return Err("capture_disposed_before_install".into());
        }
        let hwnd = resolve_target(window_id)?;
        let id = Arc::as_ptr(&inbox) as usize;
        let installed = CAPTURES.with(|captures| {
            if captures
                .borrow()
                .values()
                .any(|capture| capture.hwnd == hwnd)
            {
                return false;
            }
            if !unsafe { SetWindowSubclass(hwnd, Some(subclass), id, id) }.as_bool() {
                return false;
            }
            captures.borrow_mut().insert(
                id,
                Capture {
                    hwnd,
                    inbox: inbox.clone(),
                },
            );
            true
        });
        if !installed {
            return Err("owned_window_subclass_install_failed_or_already_owned".into());
        }
        state.focused = unsafe { GetFocus() } == hwnd;
        *PROVEN_CAPTURE.lock().unwrap_or_else(std::sync::PoisonError::into_inner) =
            Some((hwnd.0 as usize, Arc::downgrade(&inbox)));
        Ok(())
    }

    pub(super) fn remove(inbox: &Arc<Inbox>) -> Result<(), String> {
        let id = Arc::as_ptr(inbox) as usize;
        CAPTURES.with(|captures| {
            let hwnd = captures.borrow().get(&id).map(|capture| capture.hwnd);
            if let Some(hwnd) = hwnd {
                if !unsafe { RemoveWindowSubclass(hwnd, Some(subclass), id) }.as_bool() {
                    // Keep the callback's owning Arc until WM_NCDESTROY rather than freeing refdata.
                    return Err("owned_window_subclass_remove_failed".into());
                }
                captures.borrow_mut().remove(&id);
            }
            Ok(())
        })
    }

    fn modifiers() -> Modifiers {
        let pressed = |key| unsafe { GetKeyState(key) } < 0;
        Modifiers {
            shift: pressed(0x10),
            ctrl: pressed(0x11),
            alt: pressed(0x12),
            meta: pressed(0x5b) || pressed(0x5c),
            caps_lock: unsafe { GetKeyState(0x14) } & 1 != 0,
            right_alt: pressed(0xa5),
        }
    }

    pub(super) unsafe extern "system" fn subclass(
        hwnd: HWND,
        message: u32,
        key: WPARAM,
        bits: LPARAM,
        id: usize,
        _data: usize,
    ) -> LRESULT {
        // Even an unexpected Rust panic must not unwind through Win32.
        let captured = catch_unwind(AssertUnwindSafe(|| {
            let inbox = CAPTURES.with(|captures| {
                captures
                    .borrow()
                    .get(&id)
                    .map(|capture| capture.inbox.clone())
            });
            let Some(inbox) = inbox else {
                return false;
            };
            match message {
                WM_NCDESTROY => {
                    inbox.close();
                    let _ = remove(&inbox);
                    false
                }
                WM_KILLFOCUS => {
                    inbox.focus(false);
                    false
                }
                WM_SETFOCUS => {
                    inbox.focus(true);
                    false
                }
                WM_ACTIVATEAPP if key.0 == 0 => {
                    inbox.focus(false);
                    false
                }
                _ => {
                    if unsafe { GetForegroundWindow() } != hwnd || unsafe { GetFocus() } != hwnd {
                        inbox.focus(false);
                        return false;
                    }
                    inbox.message(message, key.0, bits.0, modifiers())
                }
            }
        }));
        match captured {
            Ok(true) => LRESULT(0),
            Ok(false) => unsafe { DefSubclassProc(hwnd, message, key, bits) },
            Err(_) => {
                let _ = catch_unwind(AssertUnwindSafe(|| {
                    CAPTURES.with(|captures| {
                        if let Ok(captures) = captures.try_borrow() {
                            if let Some(capture) = captures.get(&id) {
                                capture.inbox.close();
                            }
                        }
                    });
                }));
                unsafe { DefSubclassProc(hwnd, message, key, bits) }
            }
        }
    }
}
