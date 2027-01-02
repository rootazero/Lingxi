use crate::candidate_layout::{
    chevron_divider, pack_l1_rows, CellMeasure, L1PageLayout, L1Rows, PopupLayout, Presentation,
};
use crate::candidate_view::{CandidateHit, CandidateView, Selection, SupplementCandidate};
use crate::com::Object;
use crate::dpi::ThreadDpi;
use crate::keys::Draft;
use std::cell::{Cell, RefCell};
use std::{ops::Range, rc::Rc};
use windows::Win32::Foundation::{
    COLORREF, E_FAIL, E_INVALIDARG, HWND, LPARAM, LRESULT, RECT, SIZE, WPARAM,
};
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD};
use windows::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows_core::{w, Result, PCWSTR};

#[path = "candidate_render.rs"]
mod candidate_render;
use candidate_render::{RenderedText, Renderer};

const SUBCLASS_ID: usize = 1;
thread_local! {
    static NEXT_TIMER: Cell<usize> = const { Cell::new(0) };
}
// DT_END_ELLIPSIS inserts three periods, not U+2026.
const END_ELLIPSIS: [u16; 3] = [b'.' as u16; 3];
fn supplement_label(number: usize) -> Vec<u16> {
    format!("{} ✦", number % 10).encode_utf16().collect()
}

struct PopupItem {
    ordinal: Vec<u16>,
    word: Vec<u16>,
    selected: bool,
}

fn popup_word(draft: &Draft, index: usize, word: &str) -> Vec<u16> {
    match draft.annotations.get(index).and_then(Option::as_ref) {
        Some(annotation) => format!("{word}  {annotation}").encode_utf16().collect(),
        None => word.encode_utf16().collect(),
    }
}

pub(crate) struct CandidatePopup {
    state: Rc<WindowState>,
}

// Data-free wakeup. The apartment rechecks the live permit in a TSF edit session.
pub(crate) const WM_L2_REVOKED: u32 = WM_APP + 1;

pub(crate) enum PopupCommand {
    Hit(CandidateHit),
    Reflow,
}

struct Measured {
    draft: Rc<Draft>,
    prepared: PreparedL1Popup,
    packed: Option<(i32, Option<Rc<L1Rows>>)>,
}

struct WindowState {
    hwnd: Cell<HWND>,
    owner: HWND,
    revision: Cell<u64>,
    clearing: Cell<bool>,
    setting_title: Cell<bool>,
    moving: Cell<bool>,
    measured: RefCell<Option<Measured>>,
    renderer: RefCell<Option<Rc<Renderer>>>,
    native_failures: Cell<u8>,
    retry_gdi: Cell<bool>,
    publishing: Cell<bool>,
    painting: Cell<bool>,
    painted: Cell<bool>,
    palette: Cell<Palette>,
    frame: RefCell<Option<Rc<RefCell<Frame>>>>,
    view: RefCell<Option<Rc<CandidateView>>>,
    pressed: Cell<Option<CandidateHit>>,
    pending_hit: Cell<Option<(usize, CandidateHit)>>,
    reflow_timer: Cell<usize>,
    dispatch: Box<dyn Fn(PopupCommand)>,
    _object: Object,
}

#[cfg(test)]
thread_local! {
    static CREATE_ATTEMPTS: Cell<usize> = const { Cell::new(0) };
}

impl CandidatePopup {
    pub(crate) fn new(owner: HWND, dispatch: impl Fn(PopupCommand) + 'static) -> Result<Self> {
        let awareness = ThreadDpi::per_monitor()?;
        #[cfg(test)]
        CREATE_ATTEMPTS.with(|count| count.set(count.get() + 1));
        let hwnd = unsafe {
            CreateWindowExW(
                WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                w!("STATIC"),
                w!(""),
                WS_POPUP,
                0,
                0,
                1,
                1,
                Some(owner),
                None,
                None,
                None,
            )?
        };
        drop(awareness);
        let state = Rc::new(WindowState {
            hwnd: Cell::new(hwnd),
            owner,
            revision: Cell::new(0),
            clearing: Cell::new(false),
            setting_title: Cell::new(false),
            moving: Cell::new(false),
            measured: RefCell::new(None),
            renderer: RefCell::new(None),
            native_failures: Cell::new(0),
            retry_gdi: Cell::new(false),
            publishing: Cell::new(false),
            painting: Cell::new(false),
            painted: Cell::new(false),
            palette: Cell::new(Palette::system()),
            frame: RefCell::new(None),
            view: RefCell::new(None),
            pressed: Cell::new(None),
            pending_hit: Cell::new(None),
            reflow_timer: Cell::new(0),
            dispatch: Box::new(dispatch),
            _object: Object::new(),
        });
        // The subclass owns one strong reference until it is removed. Both
        // the HWND and the Rc are confined to the creating TSF thread.
        let data = Rc::into_raw(Rc::clone(&state));
        if !unsafe { SetWindowSubclass(hwnd, Some(window_proc), SUBCLASS_ID, data as usize) }
            .as_bool()
        {
            unsafe {
                drop(Rc::from_raw(data));
                let _ = DestroyWindow(hwnd);
            }
            return Err(E_FAIL.into());
        }
        // Clear any inherited clipping once. DWM owns corners and shadows.
        unsafe {
            SetWindowRgn(hwnd, None, false);
        }
        state.palette.get().apply(hwnd);
        Ok(Self { state })
    }

    pub(crate) fn hide(&self) {
        self.state.hide();
    }

    pub(crate) fn revoke_layout(&self) {
        self.state.revoke_layout();
    }

    pub(crate) fn queue_reflow(&self) {
        self.state.queue_reflow();
    }

    pub(crate) fn view(&self) -> Option<Rc<CandidateView>> {
        self.state.view.borrow().clone()
    }

    pub(crate) fn window(&self) -> HWND {
        self.state.hwnd.get()
    }

    #[cfg(test)]
    pub(crate) fn set_test_view(&self, view: Rc<CandidateView>) {
        self.state.view.replace(Some(view));
    }

    pub(crate) fn present(
        &self,
        draft: &Rc<Draft>,
        supplements: &[SupplementCandidate],
        selection: Selection,
        anchor: RECT,
        work: RECT,
        initial_dpi: u32,
        next_id: impl Fn() -> u64,
        layout_current: impl Fn() -> bool,
    ) -> Result<()> {
        // An older WM_SETTEXT could otherwise resume and replace a newer title.
        let state = &self.state;
        if state.setting_title.get()
            || state.painting.get()
            || state.clearing.get()
            || state.publishing.replace(true)
        {
            return Err(E_FAIL.into());
        }
        let revision = state.revision.get();
        let present = |native| {
            self.present_frame(
                draft,
                supplements,
                selection,
                anchor,
                work,
                initial_dpi,
                &next_id,
                &layout_current,
                native,
            )
        };
        let native = !state.retry_gdi.take() && state.native_failures.get() < 2;
        let mut result = present(native);
        if native && state.retry_gdi.take() && layout_current() && state.revision.get() == revision
        {
            // Never pair a GDI frame with the previous backend's hit rectangles.
            state.clear_frame();
            if layout_current() && state.revision.get() == revision {
                result = present(false);
            }
        }
        state.publishing.set(false);
        if result.is_err() && layout_current() && state.revision.get() == revision {
            self.hide();
        }
        result
    }

    fn present_frame(
        &self,
        draft: &Rc<Draft>,
        supplements: &[SupplementCandidate],
        selection: Selection,
        anchor: RECT,
        work: RECT,
        initial_dpi: u32,
        next_id: impl Fn() -> u64,
        layout_current: impl Fn() -> bool,
        native: bool,
    ) -> Result<()> {
        let state = &self.state;
        let hwnd = state.hwnd.get();
        let revision = state.revision.get();
        let current = || {
            layout_current()
                && state.hwnd.get() == hwnd
                && !hwnd.is_invalid()
                && !state.clearing.get()
                && state.revision.get() == revision
                && unsafe { GetForegroundWindow() } == state.owner
        };
        if !current() {
            return Err(E_INVALIDARG.into());
        }
        // The notice is painted and named like a candidate, but no view is published for it, so
        // it cannot be selected or clicked.
        let notice = draft.matches_nothing();
        if draft.candidates.is_empty() && !notice {
            self.hide();
            return Ok(());
        }
        let width = (i64::from(work.right) - i64::from(work.left)).min(i64::from(i32::MAX));
        let Ok(width) = i32::try_from(width) else {
            self.hide();
            return Ok(());
        };
        let mut cached = state.measured.take();
        let monitor = unsafe { MonitorFromRect(&work, MONITOR_DEFAULTTONULL) };
        if monitor != unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONULL) } {
            // Probe the destination while hidden, even if nothing would fit at
            // the source DPI. Never let the source screen veto the destination.
            state.clear_frame();
            if !current() {
                return Err(E_INVALIDARG.into());
            }
            state.moving.set(true);
            let result =
                unsafe { SetWindowPos(hwnd, None, work.left, work.top, 1, 1, SWP_NOACTIVATE) };
            state.moving.set(false);
            result?;
            if !current() {
                return Err(E_INVALIDARG.into());
            }
        }
        let mut dpi = unsafe { GetDpiForWindow(hwnd) };
        if dpi == 0 {
            dpi = initial_dpi;
        }
        // Do not publish trial geometry; verify the per-monitor DPI at the destination.
        for _ in 0..2 {
            let mut measure = match cached.take() {
                Some(cache)
                    if supplements.is_empty()
                        && Rc::ptr_eq(&cache.draft, draft)
                        && cache.prepared.dpi == dpi
                        && cache.prepared.native.is_some() == native =>
                {
                    cache
                }
                _ => Measured {
                    draft: draft.clone(),
                    prepared: if native {
                        state
                            .measure_native(hwnd, draft, dpi, supplements)
                            .inspect_err(|_| state.native_failed())?
                    } else {
                        PreparedL1Popup::measure(hwnd, draft, dpi)?
                    },
                    packed: None,
                },
            };
            if !current() {
                return Err(E_INVALIDARG.into());
            }
            let packed = measure
                .packed
                .get_or_insert_with(|| (width, measure.prepared.pack(width).map(Rc::new)));
            if packed.0 != width {
                *packed = (width, measure.prepared.pack(width).map(Rc::new));
            }
            let Some(rows) = packed.1.clone() else {
                self.hide();
                return Ok(());
            };
            if supplements.is_empty()
                && self.view().is_some_and(|view| {
                    view.supplements.is_none()
                        && view.matches(draft, &rows, selection, anchor, work)
                })
            {
                state.measured.replace(Some(measure));
                return Ok(());
            }
            let Some(mut view) =
                CandidateView::new(next_id(), draft.clone(), rows, selection, anchor, work)
            else {
                self.hide();
                return Ok(());
            };
            let Some(mut frame) = measure.prepared.frame(
                view.layout.clone(),
                view.active_numbers.clone(),
                selection.index,
            )?
            else {
                self.hide();
                return Ok(());
            };
            // A failed optional measurement falls back to the already built L1 frame.
            if !supplements.is_empty() {
                if let Ok(measured) = measure.prepared.measure_supplements(
                    hwnd,
                    supplements,
                    view.active_numbers.len(),
                ) {
                    view.attach_supplements(measured);
                }
            }
            if view.selected_index() == view.selection.index {
                view.selection.supplement = None;
            }
            if let Some(overlay) = &view.supplements {
                if view.selection.supplement.is_some() {
                    for item in &mut frame.items {
                        item.selected = false;
                    }
                }
                frame.layout.bounds = overlay.layout.bounds;
                frame
                    .layout
                    .cells
                    .extend(overlay.layout.cells.iter().cloned());
                frame
                    .items
                    .extend(overlay.candidates.iter().enumerate().map(|(i, candidate)| {
                        PopupItem {
                            ordinal: supplement_label(view.active_numbers.len() + 1 + i),
                            word: candidate.text.encode_utf16().collect(),
                            selected: Some(candidate.token) == view.selection.supplement,
                        }
                    }));
            }
            if notice {
                for item in &mut frame.items {
                    item.ordinal.clear();
                    item.selected = false;
                }
            }
            frame.chevron = view.chevron().map(|bounds| (bounds, selection.expanded));
            let bounds = frame.layout.bounds;
            let height = bounds.bottom - bounds.top;
            let panel_width = bounds.right - bounds.left;
            let mut previous = RECT::default();
            state.retire();
            unsafe { GetWindowRect(hwnd, &mut previous)? };
            if previous != bounds {
                state.moving.set(true);
                let result = unsafe {
                    SetWindowPos(
                        hwnd,
                        None,
                        bounds.left,
                        bounds.top,
                        panel_width,
                        height,
                        SWP_NOACTIVATE,
                    )
                };
                state.moving.set(false);
                result?;
            }
            if !current() {
                return Err(E_INVALIDARG.into());
            }
            let actual = unsafe { GetDpiForWindow(hwnd) };
            if actual == 0 {
                return Err(E_FAIL.into());
            }
            if actual != dpi {
                dpi = actual;
                cached = Some(measure);
                continue;
            }
            let name = frame.accessible_name();
            state.frame.replace(Some(Rc::new(RefCell::new(frame))));
            unsafe {
                if !InvalidateRect(Some(hwnd), None, false).as_bool() {
                    return Err(E_FAIL.into());
                }
                if !IsWindowVisible(hwnd).as_bool() {
                    let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
                }
                if !UpdateWindow(hwnd).as_bool() {
                    return Err(E_FAIL.into());
                }
            }
            if current()
                && state.painted.get()
                && !state.retry_gdi.get()
                && state.frame.borrow().is_some()
                && unsafe { IsWindowVisible(hwnd) }.as_bool()
            {
                if !notice {
                    state.view.replace(Some(Rc::new(view)));
                }
                // Native STATIC accessibility uses this label; TSF strings stay unadorned.
                state.setting_title.set(true);
                let title_result = unsafe { SetWindowTextW(hwnd, PCWSTR(name.as_ptr())) };
                state.setting_title.set(false);
                // Revocation clears the frame together with the view.
                if current() && state.frame.borrow().is_some() {
                    title_result?;
                    if supplements.is_empty() {
                        state.measured.replace(Some(measure));
                    }
                    return Ok(());
                }
                // Revocation can clear the surface before STATIC consumes the
                // original title. Remove any late write, without queuing a reflow.
                if state.hwnd.get() == hwnd
                    && state.view.borrow().is_none()
                    && state.frame.borrow().is_none()
                {
                    state.clear_frame();
                }
            }
            return Err(E_FAIL.into());
        }
        Err(E_FAIL.into())
    }
}

impl CandidatePopup {
    pub(crate) fn close(&self) {
        self.hide();
        let hwnd = self.state.hwnd.get();
        if !hwnd.is_invalid() {
            unsafe {
                // Keep the subclass's counted reference until WM_NCDESTROY.
                let _ = DestroyWindow(hwnd);
            }
        }
    }
}

impl Drop for CandidatePopup {
    fn drop(&mut self) {
        self.close();
    }
}

impl WindowState {
    fn revoke_layout(&self) {
        self.hide();
        self.queue_reflow();
    }

    fn hide(&self) {
        self.revision.set(self.revision.get().wrapping_add(1));
        self.clear_frame();
    }

    fn retire(&self) {
        self.painted.set(false);
        self.measured.take();
        self.view.replace(None);
        self.frame.replace(None);
        self.pressed.set(None);
        if let Some((id, _)) = self.pending_hit.take() {
            self.kill_timer(id);
        }
    }

    fn clear_frame(&self) {
        self.retire();
        let hwnd = self.hwnd.get();
        if hwnd.is_invalid() || self.clearing.replace(true) {
            return;
        }
        // These native calls can reenter the window. Keep publication and
        // timer dispatch out until the old surface has finished clearing.
        unsafe {
            let _ = SetWindowTextW(hwnd, w!(""));
            if self.hwnd.get() == hwnd {
                let _ = InvalidateRect(Some(hwnd), None, true);
                let _ = ShowWindow(hwnd, SW_HIDE);
            }
        }
        self.clearing.set(false);
    }

    fn hit(&self, x: i32, y: i32) -> Option<CandidateHit> {
        if unsafe { GetForegroundWindow() } != self.owner {
            return None;
        }
        self.view.borrow().as_ref()?.hit_test(x, y)
    }

    fn arm_timer(&self) -> Option<usize> {
        let hwnd = self.hwnd.get();
        if hwnd.is_invalid() {
            return None;
        }
        let id = NEXT_TIMER.with(|next| {
            let id = next.get().checked_add(1)?;
            next.set(id);
            Some(id)
        })?;
        // A queued WM_TIMER has no function pointer. Only the live HWND's
        // counted subclass can enter module code and accept this token.
        (unsafe { SetTimer(Some(hwnd), id, 1, None) } != 0).then_some(id)
    }

    fn kill_timer(&self, id: usize) {
        let hwnd = self.hwnd.get();
        if !hwnd.is_invalid() {
            let _ = unsafe { KillTimer(Some(hwnd), id) };
        }
    }

    fn queue_hit(&self, hit: CandidateHit) {
        if let Some((id, _)) = self.pending_hit.take() {
            self.kill_timer(id);
        }
        if let Some(id) = self.arm_timer() {
            self.pending_hit.set(Some((id, hit)));
        }
    }

    fn queue_reflow(&self) {
        if self.reflow_timer.get() == 0 {
            if let Some(id) = self.arm_timer() {
                self.reflow_timer.set(id);
            }
        }
    }

    fn take_timer_command(&self, id: usize) -> Option<PopupCommand> {
        if id == 0 {
            return None;
        }
        if self.reflow_timer.get() == id {
            self.reflow_timer.set(0);
            self.kill_timer(id);
            return Some(PopupCommand::Reflow);
        }
        let (_, hit) = self.pending_hit.get().filter(|&(token, _)| token == id)?;
        self.pending_hit.set(None);
        self.kill_timer(id);
        self.view.borrow().as_ref()?.validate_hit(hit)?;
        Some(PopupCommand::Hit(hit))
    }

    fn measure_native(
        &self,
        hwnd: HWND,
        draft: &Draft,
        dpi: u32,
        supplements: &[SupplementCandidate],
    ) -> Result<PreparedL1Popup> {
        let cached = self.renderer.borrow().clone();
        let renderer = match cached {
            Some(renderer) => renderer,
            None => {
                let renderer = Rc::new(Renderer::new()?);
                self.renderer.replace(Some(renderer.clone()));
                renderer
            }
        };
        PreparedL1Popup::prepare(hwnd, draft, dpi, Some(renderer), supplements)
    }

    fn native_failed(&self) {
        self.native_failures
            .set(self.native_failures.get().saturating_add(1));
        if self.native_failures.get() >= 2 {
            self.renderer.take();
        }
        self.retry_gdi.set(true);
    }

    fn paint(&self, dc: HDC) -> Result<()> {
        let frame = self.frame.borrow().clone().ok_or(E_FAIL)?;
        let mut frame = frame.try_borrow_mut().map_err(|_| E_FAIL)?;
        let colors = self.palette.get();
        if let Some(native) = &frame.native {
            if native.paint(dc, &frame, colors).is_ok() {
                self.native_failures.set(0);
                return Ok(());
            }
            self.native_failed();
            self.retire();
            // Cover even a partially drawn target in this BeginPaint transaction.
            // Publication must still remeasure and validate the original draft.
        }
        frame.paint(dc, colors)
    }
}

unsafe fn detach(hwnd: HWND, data: *const WindowState) {
    if unsafe { RemoveWindowSubclass(hwnd, Some(window_proc), SUBCLASS_ID) }.as_bool() {
        unsafe {
            drop(Rc::from_raw(data));
        }
    }
}

fn mouse_point(value: LPARAM) -> (i32, i32) {
    (i32::from(value.0 as i16), i32::from((value.0 >> 16) as i16))
}

unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _: usize,
    data: usize,
) -> LRESULT {
    let data = data as *const WindowState;
    // Keep this callback's own reference across calls that could destroy the HWND.
    let state = unsafe {
        Rc::increment_strong_count(data);
        Rc::from_raw(data)
    };
    match message {
        WM_NCDESTROY => {
            state.retire();
            state.renderer.take();
            let timer = state.reflow_timer.replace(0);
            if timer != 0 {
                state.kill_timer(timer);
            }
            state.hwnd.set(HWND::default());
            unsafe {
                detach(hwnd, data);
            }
        }
        WM_PAINT => {
            if state.painting.replace(true) {
                let reflow = !state.publishing.get() && state.frame.borrow().is_some();
                state.clear_frame();
                if reflow {
                    state.queue_reflow();
                }
                return LRESULT(0);
            }
            let mut paint = PAINTSTRUCT::default();
            let dc = unsafe { BeginPaint(hwnd, &mut paint) };
            let painted = !dc.is_invalid()
                && unsafe { GetForegroundWindow() } == state.owner
                && state.paint(dc).is_ok()
                && unsafe { GetForegroundWindow() } == state.owner;
            let ended = unsafe { EndPaint(hwnd, &paint) }.as_bool();
            state.painting.set(false);
            if !painted || !ended || state.retry_gdi.get() || state.frame.borrow().is_none() {
                let reflow = !state.publishing.get()
                    && (state.retry_gdi.get() || state.frame.borrow().is_some());
                state.clear_frame();
                if reflow {
                    state.queue_reflow();
                }
            } else {
                state.painted.set(true);
            }
            return LRESULT(0);
        }
        WM_L2_REVOKED if state.hwnd.get() == hwnd => {
            state.queue_reflow();
            return LRESULT(0);
        }
        WM_TIMER
            if lparam.0 == 0
                && state.hwnd.get() == hwnd
                && !state.clearing.get()
                && !state.painting.get()
                && !state.publishing.get()
                && !state.setting_title.get() =>
        {
            if let Some(command) = state.take_timer_command(wparam.0) {
                if let Ok(_awareness) = ThreadDpi::of_window(state.owner) {
                    (state.dispatch)(command);
                }
                return LRESULT(0);
            }
        }
        // STATIC paints a new title straight onto the window, over the candidates.
        // Only store it, for accessibility.
        WM_SETTEXT => return unsafe { DefWindowProcW(hwnd, message, wparam, lparam) },
        WM_ERASEBKGND => return LRESULT(1),
        WM_SHOWWINDOW if wparam.0 == 0 => state.retire(),
        WM_MOUSEACTIVATE => return LRESULT(MA_NOACTIVATE as isize),
        WM_NCHITTEST => {
            let (x, y) = mouse_point(lparam);
            let mut point = windows::Win32::Foundation::POINT { x, y };
            let hit = unsafe { ScreenToClient(hwnd, &mut point) }.as_bool()
                && state.hit(point.x, point.y).is_some();
            return LRESULT(if hit {
                HTCLIENT as isize
            } else {
                HTTRANSPARENT as isize
            });
        }
        WM_LBUTTONDOWN => {
            let (x, y) = mouse_point(lparam);
            state.pressed.set(state.hit(x, y));
            return LRESULT(0);
        }
        WM_LBUTTONUP => {
            let (x, y) = mouse_point(lparam);
            if let Some(hit) = state
                .pressed
                .take()
                .filter(|&hit| state.hit(x, y) == Some(hit))
            {
                state.queue_hit(hit);
            }
            return LRESULT(0);
        }
        WM_DPICHANGED if !state.moving.get() => {
            state.hide();
            state.queue_reflow();
        }
        WM_DISPLAYCHANGE | WM_SETTINGCHANGE | WM_FONTCHANGE => {
            if message == WM_FONTCHANGE {
                state.renderer.take();
            }
            if message == WM_SETTINGCHANGE {
                state.palette.set(Palette::system());
                state.palette.get().apply(hwnd);
            }
            state.hide();
            state.queue_reflow();
        }
        WM_THEMECHANGED | WM_SYSCOLORCHANGE | WM_DWMCOLORIZATIONCOLORCHANGED => {
            state.palette.set(Palette::system());
            state.palette.get().apply(hwnd);
            unsafe {
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
        }
        _ => {}
    }
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

pub(crate) struct GdiObject(HGDIOBJ);

impl GdiObject {
    pub(crate) fn new(handle: HGDIOBJ) -> Result<Self> {
        if handle.is_invalid() {
            Err(E_FAIL.into())
        } else {
            Ok(Self(handle))
        }
    }

    pub(crate) fn font(height: i32) -> Result<Self> {
        let mut font = LOGFONTW {
            lfHeight: -height,
            lfCharSet: DEFAULT_CHARSET,
            ..Default::default()
        };
        for (dest, src) in font.lfFaceName.iter_mut().zip("Segoe UI".encode_utf16()) {
            *dest = src;
        }
        Self::new(unsafe { CreateFontIndirectW(&font) }.into())
    }
}

impl Drop for GdiObject {
    fn drop(&mut self) {
        unsafe {
            let _ = DeleteObject(self.0);
        }
    }
}

pub(crate) struct SelectedObject(HDC, HGDIOBJ);

impl SelectedObject {
    pub(crate) fn new(dc: HDC, object: &GdiObject) -> Result<Self> {
        let prior = unsafe { SelectObject(dc, object.0) };
        if prior.is_invalid() {
            Err(E_FAIL.into())
        } else {
            Ok(Self(dc, prior))
        }
    }
}

impl Drop for SelectedObject {
    fn drop(&mut self) {
        unsafe {
            let _ = SelectObject(self.0, self.1);
        }
    }
}

struct MeasureDc(HWND, HDC);

impl MeasureDc {
    fn new(hwnd: HWND) -> Result<Self> {
        let dc = unsafe { GetDC(Some(hwnd)) };
        if dc.is_invalid() {
            Err(E_FAIL.into())
        } else {
            Ok(Self(hwnd, dc))
        }
    }
}

impl Drop for MeasureDc {
    fn drop(&mut self) {
        unsafe {
            let _ = ReleaseDC(Some(self.0), self.1);
        }
    }
}

fn scale(points: i32, dpi: u32) -> Result<i32> {
    i32::try_from((i64::from(points) * i64::from(dpi) + 48) / 96)
        .ok()
        .filter(|&n| n > 0)
        .ok_or_else(|| E_INVALIDARG.into())
}

#[cfg(test)]
fn measurement_test_draft() -> Draft {
    Draft {
        raw: b"nihao".to_vec(),
        candidates: vec!["你好".into()],
        page_size: 5,
        annotations: Vec::new(),
        auxiliary_trigger: None,
        segment: None,
        accepts_semicolon: false,
        pinyin: String::new(),
        vertical: false,
        width_dip: 520,
    }
}

#[cfg(test)]
#[test]
fn candidate_popup_is_never_bitmap_scaled_by_a_dpi_unaware_host() {
    use windows::Win32::UI::HiDpi::{
        AreDpiAwarenessContextsEqual, GetThreadDpiAwarenessContext, GetWindowDpiAwarenessContext,
        SetThreadDpiAwarenessContext, DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
        DPI_AWARENESS_CONTEXT_UNAWARE,
    };

    let host = unsafe { SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_UNAWARE) };
    let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let sharp = unsafe {
        AreDpiAwarenessContextsEqual(
            GetWindowDpiAwarenessContext(hwnd),
            DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
        )
    };
    let restored = unsafe {
        AreDpiAwarenessContextsEqual(
            GetThreadDpiAwarenessContext(),
            DPI_AWARENESS_CONTEXT_UNAWARE,
        )
    };
    unsafe { SetThreadDpiAwarenessContext(host) };
    assert!(
        sharp.as_bool(),
        "the popup inherited the host's DPI awareness"
    );
    assert!(restored.as_bool(), "the host thread's DPI awareness leaked");
}

#[cfg(test)]
#[test]
fn candidate_measurement_does_not_fail_when_no_popup_can_fit() {
    let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
    let draft = measurement_test_draft();
    let work = RECT {
        right: 1,
        bottom: 1,
        ..Default::default()
    };
    let prepared = PreparedL1Popup::measure(popup.state.hwnd.get(), &draft, 96).unwrap();
    assert!(prepared.pack(work.right).is_none());
}

#[cfg(test)]
#[test]
fn candidate_popup_prepares_all_measures_and_reserves_hidden_ordinals() {
    use crate::candidate_layout::layout_measured_candidate_popup;

    let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
    let mut draft = measurement_test_draft();
    draft.candidates = vec!["同".into(), "同".into(), "同".into()];
    draft.annotations = vec![Some("M".repeat(100))];
    draft.page_size = 2;
    let work = RECT {
        right: 800,
        bottom: 600,
        ..Default::default()
    };
    let anchor = RECT {
        bottom: 20,
        ..Default::default()
    };
    let prepared = PreparedL1Popup::measure(popup.state.hwnd.get(), &draft, 96).unwrap();
    assert_eq!(prepared.measures.len(), 3);
    assert!(prepared.measures[0].word_width > prepared.measures[1].word_width);
    let rows = prepared.pack(800).unwrap();
    assert_eq!(rows.rows(), &[0..1, 1..2, 2..3]);
    let layout = || layout_measured_candidate_popup(&rows, 0..3, anchor, work).unwrap();
    let first_row = prepared.frame(layout(), 0..1, 0).unwrap().unwrap();
    let second_row = prepared.frame(layout(), 2..3, 2).unwrap().unwrap();
    assert_eq!(second_row.items[0].word, popup_word(&draft, 0, "同"));
    assert!(second_row.items[0].ordinal.is_empty());
    assert!(second_row.items[1].ordinal.is_empty());
    assert_eq!(second_row.items[2].ordinal, vec![b'1' as u16]);
    assert!(second_row.items[2].selected);
    assert!(!second_row.items[1].selected);
    for (first, second) in first_row.layout.cells.iter().zip(&second_row.layout.cells) {
        assert_eq!(first.bounds, second.bounds);
        assert_eq!(first.ordinal, second.ordinal);
        assert_eq!(first.word, second.word);
    }
    assert!(Rc::ptr_eq(&first_row.fonts, &second_row.fonts));
}

#[cfg(test)]
#[test]
fn candidate_popup_paints_the_entire_marker_at_the_exact_ellipsis_threshold() {
    use crate::candidate_layout::layout_measured_candidate_popup;

    struct OffscreenDc(HDC);
    impl Drop for OffscreenDc {
        fn drop(&mut self) {
            unsafe {
                let _ = DeleteDC(self.0);
            }
        }
    }

    let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let window_dc = MeasureDc::new(hwnd).unwrap();
    let offscreen = OffscreenDc(unsafe { CreateCompatibleDC(Some(window_dc.1)) });
    let dc = offscreen.0;
    assert!(!dc.is_invalid());
    let mut draft = measurement_test_draft();
    draft.candidates = vec!["W".repeat(32)];
    let white = COLORREF(0x00ff_ffff);
    let black = COLORREF(0);
    let colors = Palette {
        background: white,
        outline: white,
        divider: white,
        foreground: black,
        ordinal: black,
        accent: black,
        selection: white,
        selected: white,
        selected_text: black,
        high_contrast: false,
    };
    let background = GdiObject::new(unsafe { CreateSolidBrush(white) }.into()).unwrap();
    for dpi in [96, 144, 192] {
        let prepared = PreparedL1Popup::measure(hwnd, &draft, dpi).unwrap();
        let marker_width = prepared.ellipsis_width_px;
        let chrome = 2 * scale(4, dpi).unwrap()
            + scale(28, dpi).unwrap()
            + 2 * scale(6, dpi).unwrap()
            + scale(4, dpi).unwrap()
            + prepared.measures[0].ordinal_width;
        assert!(prepared.pack(chrome + marker_width - 1).is_none());
        let rows = prepared.pack(chrome + marker_width).unwrap();
        let work = RECT {
            right: chrome + marker_width,
            bottom: 300,
            ..Default::default()
        };
        let page = layout_measured_candidate_popup(&rows, 0..1, RECT::default(), work).unwrap();
        let mut frame = prepared.frame(page, 0..1, 0).unwrap().unwrap();
        let bounds = frame.layout.bounds;
        let bitmap = GdiObject::new(
            unsafe {
                CreateCompatibleBitmap(
                    window_dc.1,
                    bounds.right - bounds.left,
                    bounds.bottom - bounds.top,
                )
            }
            .into(),
        )
        .unwrap();
        let _bitmap = SelectedObject::new(dc, &bitmap).unwrap();
        let word = frame.layout.cells[0].word;
        assert_eq!(word.right - word.left, marker_width);
        let pixels = || {
            (word.top..word.bottom)
                .flat_map(|y| (word.left..word.right).map(move |x| unsafe { GetPixel(dc, x, y).0 }))
                .collect::<Vec<_>>()
        };

        frame.paint(dc, colors).unwrap();
        assert_eq!(frame.items[0].word, prepared.words[0]);
        let actual = pixels();
        // Compare to a marker alone drawn with the same font and rectangle.
        assert_ne!(unsafe { FillRect(dc, &word, HBRUSH(background.0 .0)) }, 0);
        let mut marker = END_ELLIPSIS;
        draw_text(dc, &prepared.fonts.word, &mut marker, word, black, false).unwrap();
        let expected = pixels();
        assert!(expected.iter().all(|&pixel| pixel != CLR_INVALID));
        assert!(expected.iter().any(|&pixel| pixel != white.0));
        assert!(
            actual == expected,
            "DPI {dpi}: painted word is not the standalone ellipsis at {marker_width} px"
        );
        eprintln!("DPI {dpi}: rendered standalone marker at {marker_width} px");
    }
}

#[cfg(test)]
#[test]
fn candidate_popup_marks_the_selected_candidate_with_the_accent_bar() {
    use crate::candidate_layout::layout_measured_candidate_popup;

    struct OffscreenDc(HDC);
    impl Drop for OffscreenDc {
        fn drop(&mut self) {
            unsafe {
                let _ = DeleteDC(self.0);
            }
        }
    }

    let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let window_dc = MeasureDc::new(hwnd).unwrap();
    let offscreen = OffscreenDc(unsafe { CreateCompatibleDC(Some(window_dc.1)) });
    let dc = offscreen.0;
    let draft = measurement_test_draft();
    let white = COLORREF(0x00ff_ffff);
    let black = COLORREF(0);
    let accent = COLORREF(0x00d8_640a);
    let wash = COLORREF(0x00f0_00f0);
    let colors = Palette {
        background: white,
        outline: white,
        divider: white,
        foreground: black,
        ordinal: black,
        accent,
        selection: wash,
        selected: accent,
        selected_text: black,
        high_contrast: false,
    };
    let prepared = PreparedL1Popup::measure(hwnd, &draft, 96).unwrap();
    let rows = prepared.pack(600).unwrap();
    let work = RECT {
        right: 600,
        bottom: 300,
        ..Default::default()
    };
    let page = layout_measured_candidate_popup(&rows, 0..1, RECT::default(), work).unwrap();
    let mut frame = prepared.frame(page, 0..1, 0).unwrap().unwrap();
    let bounds = frame.layout.bounds;
    let bitmap = GdiObject::new(
        unsafe {
            CreateCompatibleBitmap(
                window_dc.1,
                bounds.right - bounds.left,
                bounds.bottom - bounds.top,
            )
        }
        .into(),
    )
    .unwrap();
    let _bitmap = SelectedObject::new(dc, &bitmap).unwrap();

    frame.paint(dc, colors).unwrap();
    let cell = &frame.layout.cells[0];
    let height = cell.bounds.bottom - cell.bounds.top;
    let middle = cell.bounds.top + height / 2;
    let bar = cell.bounds.left + 1 + frame.accent_width / 2;
    let pixel = unsafe { GetPixel(dc, bar, middle) }.0;
    assert_eq!(
        pixel, accent.0,
        "the accent bar is missing at {bar},{middle}"
    );
    let behind = cell.bounds.left + 1 + frame.accent_width;
    let pixel = unsafe { GetPixel(dc, behind, middle) }.0;
    assert_eq!(
        pixel, wash.0,
        "the selected candidate has no wash at {behind}"
    );
}

struct PopupFonts {
    ordinal: GdiObject,
    word: GdiObject,
}

impl PopupFonts {
    fn new(dpi: u32) -> Result<Self> {
        Ok(Self {
            ordinal: GdiObject::font(scale(11, dpi)?)?,
            word: GdiObject::font(scale(16, dpi)?)?,
        })
    }
}

fn measure_text<'a>(
    dc: HDC,
    font: &GdiObject,
    texts: impl Iterator<Item = &'a [u16]>,
) -> Result<Vec<SIZE>> {
    let _selection = SelectedObject::new(dc, font)?;
    let mut metrics = TEXTMETRICW::default();
    if !unsafe { GetTextMetricsW(dc, &mut metrics) }.as_bool() {
        return Err(E_FAIL.into());
    }
    texts
        .map(|text| {
            let mut size = SIZE::default();
            if !text.is_empty() && !unsafe { GetTextExtentPoint32W(dc, text, &mut size) }.as_bool()
            {
                return Err(E_FAIL.into());
            }
            size.cy = size.cy.max(metrics.tmHeight);
            Ok(size)
        })
        .collect()
}

fn cell_measure(ordinal: SIZE, word: SIZE) -> CellMeasure {
    CellMeasure {
        ordinal_width: ordinal.cx,
        word_width: word.cx,
        height: ordinal.cy.max(word.cy),
    }
}

fn presentation(draft: &Draft, dpi: u32) -> Result<Presentation> {
    Ok(Presentation {
        vertical: draft.vertical,
        max_width_dip: (!draft.vertical).then_some(draft.width_dip),
        header_height: if draft.pinyin.is_empty() {
            0
        } else {
            scale(18, dpi)?
        },
    })
}

const NO_MATCH: &str = "无匹配候选";

// Reuse only for the same draft, DPI, backend and font settings.
pub(crate) struct PreparedL1Popup {
    native: Option<Rc<RenderedText>>,
    dpi: u32,
    item_limit: usize,
    presentation: Presentation,
    fonts: Rc<PopupFonts>,
    measures: Vec<CellMeasure>,
    ellipsis_width_px: i32,
    ordinals: Vec<Vec<u16>>,
    words: Vec<Vec<u16>>,
    pinyin: Vec<u16>,
}

impl PreparedL1Popup {
    pub(crate) fn measure(hwnd: HWND, draft: &Draft, dpi: u32) -> Result<Self> {
        Self::prepare(hwnd, draft, dpi, None, &[])
    }

    fn prepare(
        hwnd: HWND,
        draft: &Draft,
        dpi: u32,
        renderer: Option<Rc<Renderer>>,
        supplements: &[SupplementCandidate],
    ) -> Result<Self> {
        let fonts = Rc::new(PopupFonts::new(dpi)?);
        let words: Vec<Vec<u16>> = if draft.matches_nothing() {
            vec![NO_MATCH.encode_utf16().collect()]
        } else {
            draft
                .candidates
                .iter()
                .enumerate()
                .map(|(index, word)| popup_word(draft, index, word))
                .collect()
        };
        let ordinals: Vec<_> = (1..=draft.page_size.min(words.len()))
            .map(|ordinal| ordinal.to_string().encode_utf16().collect())
            .collect();
        let pinyin: Vec<_> = draft.pinyin.encode_utf16().collect();
        let native = renderer
            .map(|renderer| {
                RenderedText::measure(renderer, dpi, &ordinals, &words, &pinyin, supplements)
                    .map(Rc::new)
            })
            .transpose()?;
        let mut presentation = presentation(draft, dpi)?;
        let (ordinal_sizes, mut word_sizes) = if let Some(native) = &native {
            if !pinyin.is_empty() {
                presentation.header_height = presentation
                    .header_height
                    .max(native.size(&pinyin, true)?.cy);
            }
            (
                ordinals
                    .iter()
                    .map(|text| native.size(text, true))
                    .collect::<Result<Vec<_>>>()?,
                words
                    .iter()
                    .map(Vec::as_slice)
                    .chain([END_ELLIPSIS.as_slice()])
                    .map(|text| native.size(text, false))
                    .collect::<Result<Vec<_>>>()?,
            )
        } else {
            let dc = MeasureDc::new(hwnd)?;
            (
                measure_text(dc.1, &fonts.ordinal, ordinals.iter().map(Vec::as_slice))?,
                measure_text(
                    dc.1,
                    &fonts.word,
                    words
                        .iter()
                        .map(Vec::as_slice)
                        .chain([END_ELLIPSIS.as_slice()]),
                )?,
            )
        };
        // Every row uses the same measured ordinal slot, whether numbered or not.
        let ordinal = SIZE {
            cx: ordinal_sizes
                .iter()
                .map(|size| size.cx)
                .max()
                .unwrap_or_default(),
            cy: ordinal_sizes
                .iter()
                .map(|size| size.cy)
                .max()
                .unwrap_or_default(),
        };
        let ellipsis_width_px = word_sizes.pop().ok_or(E_FAIL)?.cx;
        let measures = word_sizes
            .into_iter()
            .map(|word| cell_measure(ordinal, word))
            .collect();
        Ok(Self {
            dpi,
            item_limit: draft.page_size,
            presentation,
            native,
            fonts,
            measures,
            ellipsis_width_px,
            ordinals,
            words,
            pinyin,
        })
    }

    fn measure_supplements(
        &self,
        hwnd: HWND,
        supplements: &[SupplementCandidate],
        count: usize,
    ) -> Result<Vec<(SupplementCandidate, CellMeasure)>> {
        let dc = MeasureDc::new(hwnd)?;
        supplements
            .iter()
            .take(2)
            .enumerate()
            .map(|(i, candidate)| {
                let label = supplement_label(count + i + 1);
                let text: Vec<_> = candidate.text.encode_utf16().collect();
                let (ordinal, word) = if let Some(native) = &self.native {
                    (native.size(&label, true)?, native.size(&text, false)?)
                } else {
                    (
                        measure_text(dc.1, &self.fonts.ordinal, std::iter::once(label.as_slice()))?
                            .pop()
                            .ok_or(E_FAIL)?,
                        measure_text(dc.1, &self.fonts.word, std::iter::once(text.as_slice()))?
                            .pop()
                            .ok_or(E_FAIL)?,
                    )
                };
                Ok((candidate.clone(), cell_measure(ordinal, word)))
            })
            .collect()
    }

    pub(crate) fn pack(&self, work_width_px: i32) -> Option<L1Rows> {
        pack_l1_rows(
            &self.measures,
            work_width_px,
            self.dpi,
            self.presentation,
            self.item_limit,
            self.ellipsis_width_px,
        )
    }

    fn frame(
        &self,
        page: L1PageLayout,
        active_numbers: Range<usize>,
        selected: usize,
    ) -> Result<Option<Frame>> {
        if !page.page.contains(&selected)
            || !active_numbers.contains(&selected)
            || active_numbers.start < page.page.start
            || active_numbers.end > page.page.end
            || active_numbers.len() > self.ordinals.len()
            || page.page.end > self.words.len()
        {
            return Ok(None);
        }
        let word_ellipses = self.measures[page.page.clone()]
            .iter()
            .zip(&page.popup.cells)
            .map(|(measure, cell)| {
                (measure.word_width > cell.word.right - cell.word.left).then(|| RECT {
                    left: cell.word.right - self.ellipsis_width_px,
                    ..cell.word
                })
            })
            .collect();
        let items = page
            .page
            .map(|index| PopupItem {
                ordinal: if active_numbers.contains(&index) {
                    self.ordinals[index - active_numbers.start].clone()
                } else {
                    Vec::new()
                },
                word: self.words[index].clone(),
                selected: index == selected,
            })
            .collect();
        let mut frame = Frame::new(
            page.popup,
            items,
            self.pinyin.clone(),
            Rc::clone(&self.fonts),
            self.dpi,
        )?;
        frame.native = self.native.clone();
        frame.word_ellipses = word_ellipses;
        Ok(Some(frame))
    }
}

struct Frame {
    native: Option<Rc<RenderedText>>,
    layout: PopupLayout,
    // Supplements appended later may occupy the space under the expand control.
    l1_cells: usize,
    items: Vec<PopupItem>,
    word_ellipses: Vec<Option<RECT>>,
    pinyin: Vec<u16>,
    fonts: Rc<PopupFonts>,
    selected_diameter: i32,
    accent_width: i32,
    chevron: Option<(RECT, bool)>,
}

impl Frame {
    fn new(
        layout: PopupLayout,
        items: Vec<PopupItem>,
        pinyin: Vec<u16>,
        fonts: Rc<PopupFonts>,
        dpi: u32,
    ) -> Result<Self> {
        Ok(Self {
            l1_cells: layout.cells.len(),
            layout,
            items,
            word_ellipses: Vec::new(),
            pinyin,
            fonts,
            native: None,
            selected_diameter: scale(8, dpi)?,
            accent_width: scale(3, dpi)?,
            chevron: None,
        })
    }

    fn accessible_name(&self) -> Vec<u16> {
        let mut name = Vec::new();
        for item in &self.items {
            if !name.is_empty() {
                name.extend("，".encode_utf16());
            }
            if !item.ordinal.is_empty() {
                name.extend(&item.ordinal);
                name.push(b' ' as u16);
            }
            name.extend(&item.word);
        }
        if let Some((_, expanded)) = self.chevron {
            name.extend(
                if expanded {
                    "，收起候选"
                } else {
                    "，展开候选"
                }
                .encode_utf16(),
            );
        }
        name.push(0);
        name
    }

    fn client(&self) -> RECT {
        let bounds = self.layout.bounds;
        RECT {
            right: bounds.right - bounds.left,
            bottom: bounds.bottom - bounds.top,
            ..Default::default()
        }
    }

    fn dividers(&self) -> impl Iterator<Item = RECT> + '_ {
        let vertical = chevron_divider(
            self.chevron.map(|(rect, _)| rect),
            &self.layout.cells[..self.l1_cells],
        );
        vertical.into_iter().flat_map(|line| {
            let left = self.layout.cells[0].bounds.left;
            let rows = self.layout.cells[..self.l1_cells]
                .windows(2)
                .filter_map(move |pair| {
                    let bottom = pair[0].bounds.bottom;
                    let gap = pair[1].bounds.top - bottom;
                    if gap <= 0 {
                        return None;
                    }
                    let top = bottom + gap / 2;
                    Some(RECT {
                        left,
                        top,
                        right: line.left,
                        bottom: top + 1,
                    })
                });
            std::iter::once(line).chain(rows)
        })
    }

    fn chevron_points(&self) -> Option<[windows::Win32::Foundation::POINT; 3]> {
        use windows::Win32::Foundation::POINT;
        let (bounds, expanded) = self.chevron?;
        let center_x = bounds.left + (bounds.right - bounds.left) / 2;
        let center_y = bounds.top + (bounds.bottom - bounds.top) / 2;
        let dx = (bounds.right - bounds.left) / 6;
        let dy = if expanded { -dx / 2 } else { dx / 2 };
        Some([
            POINT {
                x: center_x - dx,
                y: center_y - dy,
            },
            POINT {
                x: center_x,
                y: center_y + dy,
            },
            POINT {
                x: center_x + dx,
                y: center_y - dy,
            },
        ])
    }

    fn accent_bar(&self, bounds: RECT) -> RECT {
        let height = bounds.bottom - bounds.top;
        RECT {
            left: bounds.left + 1,
            top: bounds.top + height / 4,
            right: bounds.left + 1 + self.accent_width,
            bottom: bounds.bottom - height / 4,
        }
    }

    fn paint(&mut self, dc: HDC, colors: Palette) -> Result<()> {
        let client = self.client();
        let background = GdiObject::new(unsafe { CreateSolidBrush(colors.background) }.into())?;
        let outline = GdiObject::new(unsafe { CreateSolidBrush(colors.outline) }.into())?;
        if unsafe { FillRect(dc, &client, HBRUSH(background.0 .0)) } == 0
            || unsafe { FrameRect(dc, &client, HBRUSH(outline.0 .0)) } == 0
        {
            return Err(E_FAIL.into());
        }
        if self.chevron.is_some() {
            let divider = GdiObject::new(unsafe { CreateSolidBrush(colors.divider) }.into())?;
            for separator in self.dividers() {
                if unsafe { FillRect(dc, &separator, HBRUSH(divider.0 .0)) } == 0 {
                    return Err(E_FAIL.into());
                }
            }
        }
        // The selected candidate carries a soft accent wash and a leading accent bar.
        if self.items.iter().any(|item| item.selected) {
            let selected = GdiObject::new(unsafe { CreateSolidBrush(colors.selected) }.into())?;
            let selected_pen =
                GdiObject::new(unsafe { CreatePen(PS_SOLID, 1, colors.selected) }.into())?;
            let selection = GdiObject::new(unsafe { CreateSolidBrush(colors.selection) }.into())?;
            let selection_pen =
                GdiObject::new(unsafe { CreatePen(PS_SOLID, 1, colors.selection) }.into())?;
            let accent = GdiObject::new(unsafe { CreateSolidBrush(colors.accent) }.into())?;
            let accent_pen =
                GdiObject::new(unsafe { CreatePen(PS_SOLID, 1, colors.accent) }.into())?;
            for (cell, item) in self.layout.cells.iter().zip(&self.items) {
                if !item.selected {
                    continue;
                }
                if colors.high_contrast {
                    round_rect(
                        dc,
                        &selected,
                        &selected_pen,
                        cell.bounds,
                        self.selected_diameter,
                    )?;
                    continue;
                }
                round_rect(
                    dc,
                    &selection,
                    &selection_pen,
                    cell.bounds,
                    self.selected_diameter,
                )?;
                // The bar sits right before the ordinal of the selected item.
                let bar = self.accent_bar(cell.bounds);
                if bar.right > bar.left && bar.bottom > bar.top {
                    round_rect(dc, &accent, &accent_pen, bar, self.accent_width)?;
                }
            }
        }
        unsafe {
            SetBkMode(dc, TRANSPARENT);
        }
        if let Some(header) = self.layout.header {
            draw_text(
                dc,
                &self.fonts.ordinal,
                &mut self.pinyin,
                header,
                colors.ordinal,
                true,
            )?;
        }
        if let Some(points) = self.chevron_points() {
            let pen = GdiObject::new(unsafe { CreatePen(PS_SOLID, 1, colors.foreground) }.into())?;
            let _pen = SelectedObject::new(dc, &pen)?;
            if !unsafe { Polyline(dc, &points) }.as_bool() {
                return Err(E_FAIL.into());
            }
        }
        for (index, (cell, item)) in self.layout.cells.iter().zip(&mut self.items).enumerate() {
            let (ordinal, word) = colors.item_colors(item.selected);
            draw_text(
                dc,
                &self.fonts.ordinal,
                &mut item.ordinal,
                cell.ordinal,
                ordinal,
                false,
            )?;
            if let Some(marker) = self.word_ellipses.get(index).copied().flatten() {
                // GDI's automatic ellipsis can put a prefix in the marker's space.
                let prefix = RECT {
                    right: marker.left,
                    ..cell.word
                };
                draw_text(dc, &self.fonts.word, &mut item.word, prefix, word, false)?;
                let mut text = END_ELLIPSIS;
                draw_text(dc, &self.fonts.word, &mut text, marker, word, false)?;
            } else {
                draw_text(dc, &self.fonts.word, &mut item.word, cell.word, word, true)?;
            }
        }
        Ok(())
    }
}

fn round_rect(
    dc: HDC,
    fill: &GdiObject,
    outline: &GdiObject,
    rect: RECT,
    diameter: i32,
) -> Result<()> {
    let _brush = SelectedObject::new(dc, fill)?;
    let _pen = SelectedObject::new(dc, outline)?;
    let diameter = diameter
        .min(rect.right - rect.left)
        .min(rect.bottom - rect.top);
    if !unsafe {
        RoundRect(
            dc,
            rect.left,
            rect.top,
            rect.right,
            rect.bottom,
            diameter,
            diameter,
        )
    }
    .as_bool()
    {
        return Err(E_FAIL.into());
    }
    Ok(())
}

fn draw_text(
    dc: HDC,
    font: &GdiObject,
    text: &mut [u16],
    mut rect: RECT,
    color: COLORREF,
    ellipsis: bool,
) -> Result<()> {
    if text.is_empty() || rect.right <= rect.left {
        return Ok(());
    }
    let _font = SelectedObject::new(dc, font)?;
    let mut flags = DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX;
    if ellipsis {
        flags |= DT_END_ELLIPSIS;
    }
    unsafe {
        SetTextColor(dc, color);
        // Without DT_MODIFYSTRING the full snapshot text is unchanged.
        if DrawTextW(dc, text, &mut rect, flags) == 0 {
            return Err(E_FAIL.into());
        }
    }
    Ok(())
}

#[derive(Clone, Copy)]
struct Palette {
    background: COLORREF,
    outline: COLORREF,
    divider: COLORREF,
    foreground: COLORREF,
    ordinal: COLORREF,
    accent: COLORREF,
    selection: COLORREF,
    selected: COLORREF,
    selected_text: COLORREF,
    high_contrast: bool,
}

/// Reads one of the user's light-theme switches. A missing value means the light theme.
pub(crate) fn light_theme_disabled(value: PCWSTR) -> bool {
    let mut light = 1u32;
    let mut size = std::mem::size_of_val(&light) as u32;
    let read = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            value,
            RRF_RT_REG_DWORD,
            None,
            Some((&mut light as *mut u32).cast()),
            Some(&mut size),
        )
    };
    read.is_ok() && light == 0
}

impl Palette {
    fn system() -> Self {
        let mut contrast = HIGHCONTRASTW {
            cbSize: std::mem::size_of::<HIGHCONTRASTW>() as u32,
            ..Default::default()
        };
        let high_contrast = unsafe {
            SystemParametersInfoW(
                SPI_GETHIGHCONTRAST,
                contrast.cbSize,
                Some((&mut contrast as *mut HIGHCONTRASTW).cast()),
                SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
            )
        }
        .is_ok()
            && contrast.dwFlags.contains(HCF_HIGHCONTRASTON);
        if high_contrast {
            return Self::system_pairs();
        }
        let (dark, accent) = match ui_colors() {
            Ok((background, foreground, accent)) => {
                if brightness(background).abs_diff(brightness(foreground)) < 64 {
                    return Self::system_pairs();
                }
                (brightness(background) < brightness(foreground), accent)
            }
            Err(_) => (
                light_theme_disabled(w!("AppsUseLightTheme")),
                system_accent(),
            ),
        };
        let (background, outline, divider, foreground, ordinal) = if dark {
            (0x242424u32, 0x686868, 0x3f3f3f, 0xf2f2f2, 0xbdbdbd)
        } else {
            (0xfcfcfc, 0xc7c7c7, 0xe0e0e0, 0x202020, 0x606060)
        };
        let accent = if brightness(accent).abs_diff(brightness(rgb(background))) < 48 {
            rgb(foreground)
        } else {
            accent
        };
        Self {
            background: rgb(background),
            outline: rgb(outline),
            divider: rgb(divider),
            foreground: rgb(foreground),
            ordinal: rgb(ordinal),
            accent,
            selection: mix(accent, rgb(background), if dark { 22 } else { 12 }),
            selected: accent,
            selected_text: rgb(0xffffff),
            high_contrast: false,
        }
    }

    fn system_pairs() -> Self {
        let system = |index| COLORREF(unsafe { GetSysColor(index) });
        Self {
            background: system(COLOR_WINDOW),
            outline: system(COLOR_WINDOWTEXT),
            divider: system(COLOR_WINDOWTEXT),
            foreground: system(COLOR_WINDOWTEXT),
            ordinal: system(COLOR_WINDOWTEXT),
            accent: system(COLOR_HIGHLIGHT),
            selection: system(COLOR_HIGHLIGHT),
            selected: system(COLOR_HIGHLIGHT),
            selected_text: system(COLOR_HIGHLIGHTTEXT),
            high_contrast: true,
        }
    }

    fn item_colors(self, selected: bool) -> (COLORREF, COLORREF) {
        if selected {
            let text = if self.high_contrast {
                self.selected_text
            } else {
                self.foreground
            };
            (text, text)
        } else {
            (self.ordinal, self.foreground)
        }
    }

    fn apply(self, hwnd: HWND) {
        self.apply_attributes(|attribute, value| unsafe {
            DwmSetWindowAttribute(
                hwnd,
                attribute,
                std::ptr::from_ref(&value).cast(),
                std::mem::size_of_val(&value) as u32,
            )
        });
    }

    fn apply_attributes(self, mut set: impl FnMut(DWMWINDOWATTRIBUTE, u32) -> Result<()>) {
        // A rejected attribute leaves the opaque, bordered client area intact.
        let dark = brightness(self.background) < brightness(self.foreground);
        for (attribute, value) in [
            (DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND.0 as u32),
            (DWMWA_USE_IMMERSIVE_DARK_MODE, u32::from(dark)),
            (DWMWA_BORDER_COLOR, self.outline.0),
        ] {
            let _ = set(attribute, value);
        }
    }
}

fn brightness(color: COLORREF) -> u32 {
    (299 * (color.0 & 255) + 587 * ((color.0 >> 8) & 255) + 114 * ((color.0 >> 16) & 255)) / 1000
}

fn rgb(value: u32) -> COLORREF {
    COLORREF(((value & 0xff) << 16) | (value & 0xff00) | ((value >> 16) & 0xff))
}

fn ui_colors() -> Result<(COLORREF, COLORREF, COLORREF)> {
    use windows::Win32::System::WinRT::RoActivateInstance;
    use windows::UI::ViewManagement::{UIColorType, UISettings};
    use windows_core::{Interface, HSTRING};
    // Activate directly so an uninitialized host never acquires an implicit MTA.
    let settings: UISettings =
        unsafe { RoActivateInstance(&HSTRING::from("Windows.UI.ViewManagement.UISettings")) }?
            .cast()?;
    let get = |kind| {
        settings
            .GetColorValue(kind)
            .map(|color| COLORREF(u32::from_le_bytes([color.R, color.G, color.B, 0])))
    };
    Ok((
        get(UIColorType::Background)?,
        get(UIColorType::Foreground)?,
        get(UIColorType::Accent)?,
    ))
}

/// The system accent color, with the classic highlight color as the fallback.
fn system_accent() -> COLORREF {
    let mut color = 0u32;
    let mut opaque = windows_core::BOOL(0);
    if unsafe { DwmGetColorizationColor(&mut color, &mut opaque) }.is_ok() && color != 0 {
        return rgb(color);
    }
    COLORREF(unsafe { GetSysColor(COLOR_HIGHLIGHT) })
}

/// Blends the accent into the background for the selection wash.
fn mix(accent: COLORREF, background: COLORREF, weight: u32) -> COLORREF {
    let channel = |shift: u32| {
        let accent = (accent.0 >> shift) & 0xff;
        let background = (background.0 >> shift) & 0xff;
        (accent * weight + background * (100 - weight)) / 100
    };
    COLORREF(channel(0) | (channel(8) << 8) | (channel(16) << 16))
}

#[cfg(test)]
#[test]
fn candidate_popup_dispatches_on_the_apartment_and_cancels_a_retired_hit() {
    use crate::candidate_view::CandidateHitAction;
    use std::time::{Duration, Instant};

    let received = Rc::new(Cell::new(None));
    let callback = received.clone();
    let reflows = Rc::new(Cell::new(0));
    let reflow_count = reflows.clone();
    let thread = std::thread::current().id();
    use crate::keys_tests::{candidate_draft, measured_view};
    let owner = unsafe { GetDesktopWindow() };
    let popup = CandidatePopup::new(owner, move |command| {
        assert_eq!(std::thread::current().id(), thread);
        match command {
            PopupCommand::Hit(hit) => assert!(callback.replace(Some(hit)).is_none()),
            PopupCommand::Reflow => reflow_count.set(reflow_count.get() + 1),
        }
    })
    .unwrap();
    let draft = Rc::new(candidate_draft());
    let selection = Selection {
        index: 1,
        expanded: false,
        ..Default::default()
    };
    let view = |id| Rc::new(measured_view(id, &draft, selection, 96, 800, 600));
    let stale = CandidateHit {
        view_id: 10,
        action: CandidateHitAction::Select(1),
    };
    popup.set_test_view(view(10));
    popup.state.queue_hit(stale);
    let retired = popup.state.pending_hit.get().unwrap().0;
    popup.revoke_layout();
    let reflow = popup.state.reflow_timer.get();
    popup.revoke_layout();
    assert_ne!(reflow, 0);
    assert_eq!(popup.state.reflow_timer.get(), reflow);
    let fresh = CandidateHit {
        view_id: 11,
        action: CandidateHitAction::Select(1),
    };
    popup.set_test_view(view(11));
    popup.state.queue_hit(fresh);
    let hwnd = popup.state.hwnd.get();
    // Deliver an old, data-only WM_TIMER to the still-live HWND. It must
    // not mutate the newer token or call the command handler.
    unsafe { SendMessageW(hwnd, WM_TIMER, Some(WPARAM(retired)), Some(LPARAM(0))) };
    assert_eq!(received.get(), None);
    assert_eq!(popup.state.pending_hit.get().unwrap().1, fresh);
    let deadline = Instant::now() + Duration::from_secs(2);
    while Instant::now() < deadline && (received.get().is_none() || reflows.get() == 0) {
        let mut message = MSG::default();
        if unsafe { PeekMessageW(&mut message, Some(hwnd), WM_TIMER, WM_TIMER, PM_REMOVE) }
            .as_bool()
        {
            assert_eq!(message.lParam, LPARAM(0));
            unsafe { DispatchMessageW(&message) };
        } else {
            std::thread::sleep(Duration::from_millis(1));
        }
    }
    assert_eq!(received.get(), Some(fresh));
    assert_eq!(reflows.get(), 1);
    assert!(popup.state.pending_hit.get().is_none());
    assert_eq!(popup.state.reflow_timer.get(), 0);
    popup.state.queue_reflow();
    popup.close();
    assert!(!unsafe { IsWindow(Some(hwnd)) }.as_bool());
    assert!(popup.state.hwnd.get().is_invalid());
    assert_eq!(popup.state.reflow_timer.get(), 0);
}

#[cfg(test)]
#[test]
fn candidate_popup_native_accessible_name_numbers_only_the_active_row() {
    use crate::keys_tests::{candidate_draft, measured_view};
    use windows::Win32::System::Com::{CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED};
    use windows::Win32::System::Variant::VARIANT;
    use windows::Win32::UI::Accessibility::{AccessibleObjectFromWindow, IAccessible};
    use windows_core::Interface;

    unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().unwrap() };
    struct Apartment;
    impl Drop for Apartment {
        fn drop(&mut self) {
            unsafe { CoUninitialize() };
        }
    }
    let _apartment = Apartment;
    let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let mut draft = candidate_draft();
    draft.candidates[0] = "首词".into();
    let draft = Rc::new(draft);
    let view = measured_view(
        11,
        &draft,
        Selection {
            index: 2,
            expanded: true,
            ..Default::default()
        },
        96,
        800,
        100,
    );
    let prepared = PreparedL1Popup::measure(hwnd, &draft, 96).unwrap();
    let mut frame = prepared
        .frame(
            view.layout.clone(),
            view.active_numbers.clone(),
            view.selection.index,
        )
        .unwrap()
        .unwrap();
    frame.chevron = view.layout.chevron.map(|bounds| (bounds, true));
    let name = frame.accessible_name();
    unsafe { SetWindowTextW(hwnd, PCWSTR(name.as_ptr())).unwrap() };
    let mut accessible = std::ptr::null_mut();
    unsafe {
        AccessibleObjectFromWindow(
            hwnd,
            OBJID_CLIENT.0 as u32,
            &IAccessible::IID,
            &mut accessible,
        )
        .unwrap()
    };
    let accessible = unsafe { IAccessible::from_raw(accessible) };
    assert_eq!(
        unsafe { accessible.get_accName(&VARIANT::from(0i32)) }
            .unwrap()
            .to_string(),
        "同，1 同，收起候选"
    );
}

#[cfg(test)]
#[test]
fn candidate_popup_shows_starred_supplements_and_retires_their_hit_tokens() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    use crate::{candidate_view::CandidateHitAction, keys_tests::candidate_draft};

    let owner = unsafe { GetForegroundWindow() };
    let popup = CandidatePopup::new(owner, |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let mut info = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    assert!(unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool());
    let work = info.rcWork;
    let anchor = RECT {
        left: work.left + 40,
        top: work.top + 20,
        right: work.left + 41,
        bottom: work.top + 40,
    };
    let mut draft = candidate_draft();
    draft.candidates = vec!["原词".into(), "次词".into()];
    draft.annotations.clear();
    draft.vertical = false;
    let draft = Rc::new(draft);
    let publish = |id, supplements: &[SupplementCandidate]| {
        popup
            .present(
                &draft,
                supplements,
                Selection::default(),
                anchor,
                work,
                96,
                || id,
                || true,
            )
            .unwrap();
        popup.view().unwrap()
    };
    let baseline = publish(1, &[]);
    let next = publish(
        2,
        &[
            SupplementCandidate {
                local_count: 2,
                token: 40,
                text: "原词".into(),
            },
            SupplementCandidate {
                local_count: 2,
                token: 41,
                text: "补词".into(),
            },
        ],
    );
    let overlay = next.supplements.as_ref().unwrap();
    assert_eq!(overlay.candidates.len(), 1);
    assert_eq!(baseline.active_numbers, next.active_numbers);
    assert_eq!(baseline.page_starts(), next.page_starts());
    assert_eq!(next.number_target(1), Some(0));
    assert_eq!(next.number_target(2), Some(1));
    assert_eq!(next.number_target(3), None);
    let bounds = overlay.layout.cells[0].bounds;
    let hit = popup.state.hit(bounds.left, bounds.top).unwrap();
    assert_eq!(
        next.validate_hit(hit),
        Some(CandidateHitAction::SelectSupplement(41))
    );
    let mut title = [0u16; 64];
    let len = unsafe { GetWindowTextW(hwnd, &mut title) };
    assert_eq!(
        String::from_utf16_lossy(&title[..len as usize]),
        "1 原词，2 次词，3 ✦ 补词"
    );

    let retired = publish(3, &[]);
    assert!(retired.supplements.is_none());
    assert_eq!(retired.validate_hit(hit), None);
    assert_eq!(popup.state.hit(bounds.left, bounds.top), None);

    let mut expanded = (*draft).clone();
    expanded.candidates = (0..20).map(|i| format!("候选{i}")).collect();
    popup
        .present(
            &Rc::new(expanded),
            &[SupplementCandidate {
                local_count: 2,
                token: 42,
                text: "补充词".into(),
            }],
            Selection {
                index: 0,
                expanded: true,
                ..Default::default()
            },
            anchor,
            work,
            96,
            || 4,
            || true,
        )
        .unwrap();
    let frame = popup.state.frame.borrow().clone().unwrap();
    let mut frame = frame.borrow_mut();
    assert!(popup.view().unwrap().supplements.is_none());
    assert!(frame.dividers().next().is_some());
    assert!(frame
        .items
        .iter()
        .all(|item| !item.ordinal.contains(&('✦' as u16))));
    let first = frame.layout.cells[0].bounds;
    let second = frame
        .layout
        .cells
        .iter()
        .find(|cell| cell.bounds.top > first.bottom)
        .unwrap();
    let center = (first.bottom + second.bounds.top) / 2;
    let window = MeasureDc::new(hwnd).unwrap();
    let dc = unsafe { CreateCompatibleDC(Some(window.1)) };
    let client = frame.client();
    let bitmap = GdiObject::new(
        unsafe { CreateCompatibleBitmap(window.1, client.right, client.bottom) }.into(),
    )
    .unwrap();
    let selected = SelectedObject::new(dc, &bitmap).unwrap();
    let colors = popup.state.palette.get();
    if let Some(native) = &frame.native {
        native.paint(dc, &frame, colors).unwrap();
        assert_eq!(
            unsafe { GetPixel(dc, first.left + 1, center) },
            colors.divider
        );
    }
    frame.paint(dc, colors).unwrap();
    assert_eq!(
        unsafe { GetPixel(dc, first.left + 1, center) },
        colors.divider
    );
    drop(selected);
    let _ = unsafe { DeleteDC(dc) };
}

#[cfg(test)]
#[test]
fn candidate_popup_revocation_hides_native_panel_and_clears_name_before_reflow() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    use crate::keys_tests::candidate_draft;

    struct TitleDelivery<'a> {
        state: &'a WindowState,
        wrote_retired_title: Cell<bool>,
    }

    unsafe extern "system" fn revoke_before_title_delivery(
        hwnd: HWND,
        message: u32,
        wparam: WPARAM,
        lparam: LPARAM,
        _: usize,
        data: usize,
    ) -> LRESULT {
        // Only interrupt the nonempty title, not its nested clearing message.
        if message == WM_SETTEXT && lparam.0 != 0 && unsafe { *(lparam.0 as *const u16) } != 0 {
            let delivery = unsafe { &*(data as *const TitleDelivery<'_>) };
            delivery.state.revoke_layout();
            let result = unsafe { DefSubclassProc(hwnd, message, wparam, lparam) };
            delivery
                .wrote_retired_title
                .set(unsafe { GetWindowTextLengthW(hwnd) } > 0);
            return result;
        }
        unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
    }

    let reflows = Rc::new(Cell::new(0));
    let dispatched = reflows.clone();
    let popup = CandidatePopup::new(unsafe { GetForegroundWindow() }, move |command| {
        if matches!(command, PopupCommand::Reflow) {
            dispatched.set(dispatched.get() + 1);
        }
    })
    .unwrap();
    let hwnd = popup.state.hwnd.get();
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let mut info = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    assert!(unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool());
    let work = info.rcWork;
    let anchor = RECT {
        left: work.left + 20,
        top: work.top + 20,
        right: work.left + 20,
        bottom: work.top + 40,
    };
    let mut draft = candidate_draft();
    draft.candidates = vec!["旧词".into()];
    draft.annotations.clear();
    let publish = |id, draft| {
        popup
            .present(
                &Rc::new(draft),
                &[],
                Selection::default(),
                anchor,
                work,
                96,
                || id,
                || true,
            )
            .unwrap();
    };
    let name = || {
        let mut text = [0u16; 32];
        let len = unsafe { GetWindowTextW(hwnd, &mut text) };
        String::from_utf16_lossy(&text[..len as usize])
    };
    publish(10, draft.clone());
    assert!(unsafe { IsWindowVisible(hwnd) }.as_bool());
    assert_eq!(name(), "1 旧词");

    popup.revoke_layout();
    assert!(popup.view().is_none());
    assert!(!unsafe { IsWindowVisible(hwnd) }.as_bool());
    assert_eq!(name(), "");
    assert_eq!(reflows.get(), 0);
    assert_ne!(popup.state.reflow_timer.get(), 0);

    let retired = Rc::new(draft.clone());
    draft.candidates[0] = "新词".into();
    publish(11, draft);
    assert!(popup
        .present(
            &retired,
            &[],
            Selection::default(),
            anchor,
            work,
            96,
            || 10,
            || false
        )
        .is_err());
    assert!(unsafe { IsWindowVisible(hwnd) }.as_bool());
    assert_eq!(name(), "1 新词");
    assert_eq!(popup.view().unwrap().view_id, 11);

    let reflow = popup.state.reflow_timer.get();
    let delivery = TitleDelivery {
        state: &popup.state,
        wrote_retired_title: Cell::new(false),
    };
    assert!(unsafe {
        SetWindowSubclass(
            hwnd,
            Some(revoke_before_title_delivery),
            1,
            &delivery as *const _ as usize,
        )
    }
    .as_bool());
    let interrupted = popup.present(
        &retired,
        &[],
        Selection::default(),
        anchor,
        work,
        96,
        || 12,
        || true,
    );
    assert!(unsafe { RemoveWindowSubclass(hwnd, Some(revoke_before_title_delivery), 1) }.as_bool());
    assert!(delivery.wrote_retired_title.get());
    assert!(interrupted.is_err());
    assert!(popup.view().is_none());
    assert!(!unsafe { IsWindowVisible(hwnd) }.as_bool());
    assert_eq!(name(), "");
    assert_eq!(reflows.get(), 0);
    assert_eq!(popup.state.reflow_timer.get(), reflow);

    let mut fresh = (*retired).clone();
    fresh.candidates[0] = "再发布".into();
    publish(13, fresh);
    assert!(unsafe { IsWindowVisible(hwnd) }.as_bool());
    assert_eq!(name(), "1 再发布");
    assert_eq!(popup.view().unwrap().view_id, 13);
}

#[cfg(test)]
#[test]
fn candidate_popup_title_never_paints_over_the_candidates() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    use crate::keys_tests::candidate_draft;

    let popup = CandidatePopup::new(unsafe { GetForegroundWindow() }, |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let mut info = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    assert!(unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool());
    let work = info.rcWork;
    let anchor = RECT {
        left: work.left + 40,
        top: work.top + 20,
        right: work.left + 41,
        bottom: work.top + 40,
    };
    popup
        .present(
            &Rc::new(candidate_draft()),
            &[],
            Selection::default(),
            anchor,
            work,
            96,
            || 1,
            || true,
        )
        .unwrap();
    assert!(unsafe { GetWindowTextLengthW(hwnd) } > 0);
    let mut client = RECT::default();
    unsafe { GetClientRect(hwnd, &mut client) }.unwrap();
    let (width, height) = (client.right, client.bottom);
    let window = MeasureDc::new(hwnd).unwrap();
    let pixels = || unsafe {
        let copy = CreateCompatibleDC(Some(window.1));
        let bitmap =
            GdiObject::new(CreateCompatibleBitmap(window.1, width, height).into()).unwrap();
        let selected = SelectedObject::new(copy, &bitmap).unwrap();
        BitBlt(copy, 0, 0, width, height, Some(window.1), 0, 0, SRCCOPY).unwrap();
        let read = (0..height)
            .flat_map(|y| (0..width).map(move |x| GetPixel(copy, x, y).0))
            .collect::<Vec<_>>();
        drop(selected);
        let _ = DeleteDC(copy);
        read
    };
    let shown = pixels();
    assert!(
        unsafe { RedrawWindow(Some(hwnd), None, None, RDW_INVALIDATE | RDW_UPDATENOW) }.as_bool()
    );
    let candidates = pixels();
    assert!(candidates.iter().any(|&pixel| pixel != candidates[0]));
    let covered = shown
        .iter()
        .zip(&candidates)
        .filter(|(a, b)| a != b)
        .count();
    assert_eq!(covered, 0, "the title painted over {covered} pixels");
}

#[cfg(test)]
#[test]
fn candidate_popup_says_when_a_code_matches_nothing_without_offering_a_choice() {
    let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
    use crate::{keys_tests::candidate_draft, l1::Segment};

    let popup = CandidatePopup::new(unsafe { GetForegroundWindow() }, |_| {}).unwrap();
    let hwnd = popup.state.hwnd.get();
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let mut info = MONITORINFO {
        cbSize: std::mem::size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    assert!(unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool());
    let work = info.rcWork;
    let anchor = RECT {
        left: work.left + 40,
        top: work.top + 20,
        right: work.left + 41,
        bottom: work.top + 40,
    };
    let publish = |id, draft: Draft| {
        popup
            .present(
                &Rc::new(draft),
                &[],
                Selection::default(),
                anchor,
                work,
                96,
                || id,
                || true,
            )
            .unwrap();
        let mut title = [0u16; 64];
        let len = unsafe { GetWindowTextW(hwnd, &mut title) };
        (
            unsafe { IsWindowVisible(hwnd) }.as_bool(),
            String::from_utf16_lossy(&title[..len as usize]),
        )
    };
    let mut found = candidate_draft();
    found.candidates = vec!["你".into()];
    let mut nothing = candidate_draft();
    nothing.raw = b"ni;z".to_vec();
    nothing.candidates.clear();
    nothing.segment = Some(Segment {
        pinyin: b"ni".to_vec(),
        first: Some("你".into()),
    });
    let mut empty_code = nothing.clone();
    empty_code.raw = b"ni;".to_vec();

    assert_eq!(publish(1, found.clone()), (true, "1 你".to_owned()));
    for vertical in [false, true] {
        nothing.vertical = vertical;
        assert_eq!(publish(2, nothing.clone()), (true, "无匹配候选".to_owned()));
        assert!(popup.view().is_none());
        let mut bounds = RECT::default();
        unsafe { GetWindowRect(hwnd, &mut bounds) }.unwrap();
        for x in (0..bounds.right - bounds.left).step_by(4) {
            assert_eq!(popup.state.hit(x, (bounds.bottom - bounds.top) / 2), None);
        }
    }
    assert_eq!(publish(3, empty_code), (false, String::new()));
    assert_eq!(publish(4, nothing).1, "无匹配候选");
    assert_eq!(popup.state.reflow_timer.get(), 0);
    popup.state.painting.set(true);
    unsafe { SendMessageW(hwnd, WM_PAINT, Some(WPARAM(0)), Some(LPARAM(0))) };
    popup.state.painting.set(false);
    assert!(popup.view().is_none());
    assert_ne!(popup.state.reflow_timer.get(), 0);
    assert_eq!(publish(5, found), (true, "1 你".to_owned()));
    assert!(popup.view().is_some());
}

#[test]
fn rejected_popup_dpi_switch_prevents_window_creation() {
    let before = CREATE_ATTEMPTS.get();
    crate::dpi::REJECT_NEXT_SWITCH.set(true);
    let popup = CandidatePopup::new(unsafe { GetDesktopWindow() }, |_| panic!());
    assert_eq!(CREATE_ATTEMPTS.get(), before);
    assert!(matches!(popup, Err(error) if error.code() == E_FAIL));
}

#[test]
fn rejected_owner_dpi_switch_discards_timer_without_dispatch() {
    let calls = Rc::new(Cell::new(0));
    let count = calls.clone();
    let popup = CandidatePopup::new(unsafe { GetDesktopWindow() }, move |_| {
        count.set(count.get() + 1)
    })
    .unwrap();
    popup.revoke_layout();
    let timer = popup.state.reflow_timer.get();
    assert_ne!(timer, 0);
    crate::dpi::REJECT_NEXT_SWITCH.set(true);
    unsafe {
        SendMessageW(
            popup.state.hwnd.get(),
            WM_TIMER,
            Some(WPARAM(timer)),
            Some(LPARAM(0)),
        )
    };
    assert_eq!(popup.state.reflow_timer.get(), 0);
    assert_eq!(calls.get(), 0);
}

#[cfg(test)]
#[test]
fn candidate_popup_converts_argb_and_blends_in_colorref_order() {
    let accent = rgb(0xff1234ab);
    assert_eq!(accent, COLORREF(0xab3412));
    assert_eq!(mix(accent, COLORREF(0), 100), accent);
    assert_eq!(mix(accent, COLORREF(0), 50), COLORREF(0x551a09));
}
