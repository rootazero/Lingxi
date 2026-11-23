use crate::candidate_layout::{layout_candidate_popup, CellMeasure, PopupLayout};
use crate::com::Object;
use crate::keys::Draft;
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use windows::Win32::Foundation::{
    COLORREF, E_FAIL, E_INVALIDARG, HWND, LPARAM, LRESULT, RECT, SIZE, WPARAM,
};
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::Registry::{RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD};
use windows::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows::Win32::UI::WindowsAndMessaging::*;
use windows_core::{w, Result};

const SUBCLASS_ID: usize = 1;
const PRESENT_PENDING: u32 = WM_APP;

struct PendingFrame {
    draft: Draft,
    anchor: RECT,
    work: RECT,
    dpi: u32,
}

pub(crate) struct PopupItem {
    pub ordinal: Vec<u16>,
    pub word: Vec<u16>,
    pub selected: bool,
}

pub(crate) fn popup_items(draft: &Draft) -> Vec<PopupItem> {
    draft
        .candidates
        .iter()
        .enumerate()
        .map(|(index, word)| PopupItem {
            ordinal: (index + 1).to_string().encode_utf16().collect(),
            word: word.encode_utf16().collect(),
            selected: index == draft.highlighted,
        })
        .collect()
}

pub(crate) struct CandidatePopup {
    state: Rc<WindowState>,
}

struct WindowState {
    hwnd: Cell<HWND>,
    owner: HWND,
    revision: Cell<u64>,
    shape: Cell<(i32, i32, i32)>,
    palette: Cell<Palette>,
    posted: Cell<bool>,
    pending: RefCell<Option<PendingFrame>>,
    frame: RefCell<Option<Frame>>,
    _object: Object,
}

impl CandidatePopup {
    pub(crate) fn new(owner: HWND) -> Result<Self> {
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
        let state = Rc::new(WindowState {
            hwnd: Cell::new(hwnd),
            owner,
            revision: Cell::new(0),
            shape: Cell::new((0, 0, 0)),
            palette: Cell::new(Palette::system()),
            posted: Cell::new(false),
            pending: RefCell::new(None),
            frame: RefCell::new(None),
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
        Ok(Self { state })
    }

    pub(crate) fn hide(&self) {
        self.state.hide();
    }

    pub(crate) fn is_shown(&self) -> bool {
        self.state.is_shown()
    }

    pub(crate) fn present(&self, draft: &Draft, anchor: RECT, work: RECT, dpi: u32) -> Result<()> {
        let state = &self.state;
        let hwnd = state.hwnd.get();
        if hwnd.is_invalid() || dpi == 0 {
            return Err(E_INVALIDARG.into());
        }
        // The write session and its follow-up layout read may both supply an
        // anchor for this draft. Paint only the most recent snapshot, after
        // both have returned to the host thread's message loop.
        if !state.posted.get() {
            unsafe { PostMessageW(Some(hwnd), PRESENT_PENDING, WPARAM(0), LPARAM(0))? };
            state.posted.set(true);
        }
        state.pending.replace(Some(PendingFrame {
            draft: draft.clone(),
            anchor,
            work,
            dpi,
        }));
        Ok(())
    }
}

impl WindowState {
    fn is_shown(&self) -> bool {
        self.frame.borrow().is_some() && unsafe { IsWindowVisible(self.hwnd.get()) }.as_bool()
    }

    fn present_pending(&self) {
        self.posted.set(false);
        let pending = self.pending.borrow_mut().take();
        let Some(frame) = pending else { return };
        if self.present_frame(frame).is_err() {
            self.clear_frame();
        }
        #[cfg(feature = "local-diagnostic")]
        if self.is_shown() {
            crate::trace("Candidate window shown");
        }
    }

    fn present_frame(&self, pending: PendingFrame) -> Result<()> {
        let PendingFrame {
            draft,
            anchor,
            work,
            mut dpi,
        } = pending;
        let state = self;
        let hwnd = state.hwnd.get();
        let revision = state.revision.get();
        let current = || {
            state.hwnd.get() == hwnd
                && !hwnd.is_invalid()
                && state.revision.get() == revision
                && unsafe { GetForegroundWindow() } == state.owner
        };
        if !current() {
            return Err(E_INVALIDARG.into());
        }

        // Moving a per-monitor window can change its effective DPI. Verify
        // it at the destination before publishing any frame; unaware hosts
        // consistently operate with virtualized 96-DPI dimensions.
        for _ in 0..2 {
            let frame = Frame::measure(hwnd, &draft, anchor, work, dpi)?;
            if !current() {
                return Err(E_INVALIDARG.into());
            }
            let Some(frame) = frame else {
                // The edit target is still valid. A work area that cannot fit
                // any frame must hide only the popup, not end composition.
                self.clear_frame();
                return Ok(());
            };
            let bounds = frame.layout.bounds;
            let width = bounds.right - bounds.left;
            let height = bounds.bottom - bounds.top;
            let mut previous = RECT::default();
            unsafe { GetWindowRect(hwnd, &mut previous)? };
            if previous != bounds {
                state.frame.replace(None);
                unsafe {
                    SetWindowPos(
                        hwnd,
                        None,
                        bounds.left,
                        bounds.top,
                        width,
                        height,
                        SWP_NOACTIVATE,
                    )?
                };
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
                continue;
            }
            state.update_shape(hwnd, width, height, dpi)?;
            if !current() {
                return Err(E_INVALIDARG.into());
            }
            state.frame.replace(Some(frame));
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
            if current() && self.is_shown() {
                return Ok(());
            }
            return Err(E_FAIL.into());
        }
        Err(E_FAIL.into())
    }
}

impl Drop for CandidatePopup {
    fn drop(&mut self) {
        self.hide();
        let hwnd = self.state.hwnd.get();
        if !hwnd.is_invalid() {
            unsafe {
                detach(hwnd, Rc::as_ptr(&self.state));
                let _ = DestroyWindow(hwnd);
            }
        }
    }
}

impl WindowState {
    fn hide(&self) {
        self.revision.set(self.revision.get().wrapping_add(1));
        self.pending.replace(None);
        self.clear_frame();
    }

    fn clear_frame(&self) {
        self.frame.replace(None);
        let hwnd = self.hwnd.get();
        if !hwnd.is_invalid() {
            unsafe {
                let _ = ShowWindow(hwnd, SW_HIDE);
            }
        }
    }

    fn update_shape(&self, hwnd: HWND, width: i32, height: i32, dpi: u32) -> Result<()> {
        let diameter = scale(12, dpi)?.min(width).min(height);
        let shape = (width, height, diameter);
        if self.shape.get() == shape {
            return Ok(());
        }
        let region = unsafe { CreateRoundRectRgn(0, 0, width, height, diameter, diameter) };
        let region_handle = GdiObject::new(region.into())?;
        if unsafe { SetWindowRgn(hwnd, Some(region), false) } == 0 {
            return Err(E_FAIL.into());
        }
        // Win32 owns the region after successful SetWindowRgn.
        std::mem::forget(region_handle);
        self.shape.set(shape);
        Ok(())
    }
}

unsafe fn detach(hwnd: HWND, data: *const WindowState) {
    if unsafe { RemoveWindowSubclass(hwnd, Some(window_proc), SUBCLASS_ID) }.as_bool() {
        unsafe {
            drop(Rc::from_raw(data));
        }
    }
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
            state.hwnd.set(HWND::default());
            state.pending.replace(None);
            state.frame.replace(None);
            unsafe {
                detach(hwnd, data);
            }
        }
        PRESENT_PENDING => {
            state.present_pending();
            return LRESULT(0);
        }
        WM_PAINT => {
            let mut paint = PAINTSTRUCT::default();
            let dc = unsafe { BeginPaint(hwnd, &mut paint) };
            let painted = if dc.is_invalid() || unsafe { GetForegroundWindow() } != state.owner {
                false
            } else {
                state
                    .frame
                    .borrow_mut()
                    .as_mut()
                    .is_some_and(|frame| frame.paint(dc, state.palette.get()).is_ok())
            };
            unsafe {
                let _ = EndPaint(hwnd, &paint);
            }
            if !painted {
                state.clear_frame();
            }
            return LRESULT(0);
        }
        WM_ERASEBKGND => return LRESULT(1),
        WM_MOUSEACTIVATE => return LRESULT(MA_NOACTIVATEANDEAT as isize),
        WM_NCHITTEST => return LRESULT(HTTRANSPARENT as isize),
        WM_DPICHANGED => state.clear_frame(),
        WM_THEMECHANGED | WM_SETTINGCHANGE | WM_SYSCOLORCHANGE => {
            state.palette.set(Palette::system());
            unsafe {
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
        }
        _ => {}
    }
    unsafe { DefSubclassProc(hwnd, message, wparam, lparam) }
}

struct GdiObject(HGDIOBJ);

impl GdiObject {
    fn new(handle: HGDIOBJ) -> Result<Self> {
        if handle.is_invalid() {
            Err(E_FAIL.into())
        } else {
            Ok(Self(handle))
        }
    }

    fn font(height: i32) -> Result<Self> {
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

struct SelectedObject(HDC, HGDIOBJ);

impl SelectedObject {
    fn new(dc: HDC, object: &GdiObject) -> Result<Self> {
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
#[test]
fn candidate_measurement_does_not_fail_when_no_popup_can_fit() {
    let popup = CandidatePopup::new(HWND::default()).unwrap();
    let draft = Draft {
        raw: b"nihao".to_vec(),
        candidates: vec!["你好".into()],
        highlighted: 0,
    };
    let work = RECT {
        right: 1,
        bottom: 1,
        ..Default::default()
    };
    assert!(
        Frame::measure(popup.state.hwnd.get(), &draft, work, work, 96)
            .unwrap()
            .is_none()
    );
}

#[cfg(test)]
#[test]
fn pending_popup_can_be_cancelled_before_dispatch() {
    let popup = CandidatePopup::new(HWND::default()).unwrap();
    let draft = Draft {
        raw: b"n".to_vec(),
        candidates: vec!["你".into()],
        highlighted: 0,
    };
    let work = RECT {
        right: 640,
        bottom: 480,
        ..Default::default()
    };
    popup.present(&draft, work, work, 96).unwrap();
    let mut next = draft;
    next.candidates = vec!["你".into(), "呢".into()];
    next.highlighted = 1;
    popup.present(&next, work, work, 96).unwrap();
    {
        let pending = popup.state.pending.borrow();
        let draft = &pending.as_ref().unwrap().draft;
        assert_eq!(draft.highlighted, 1);
        assert_eq!(draft.candidates, ["你", "呢"]);
    }
    assert!(!popup.is_shown());
    popup.hide();
    assert!(popup.state.pending.borrow().is_none());
    let mut message = MSG::default();
    assert!(unsafe {
        PeekMessageW(
            &mut message,
            Some(popup.state.hwnd.get()),
            PRESENT_PENDING,
            PRESENT_PENDING,
            PM_REMOVE,
        )
    }
    .as_bool());
    unsafe { DispatchMessageW(&message) };
    assert!(!popup.is_shown());
    assert!(!unsafe {
        PeekMessageW(
            &mut message,
            Some(popup.state.hwnd.get()),
            PRESENT_PENDING,
            PRESENT_PENDING,
            PM_REMOVE,
        )
    }
    .as_bool());
}

struct Frame {
    layout: PopupLayout,
    items: Vec<PopupItem>,
    word_font: GdiObject,
    ordinal_font: GdiObject,
    panel_diameter: i32,
    selected_diameter: i32,
}

impl Frame {
    fn measure(
        hwnd: HWND,
        draft: &Draft,
        anchor: RECT,
        work: RECT,
        dpi: u32,
    ) -> Result<Option<Self>> {
        let items = popup_items(draft);
        let dc = MeasureDc::new(hwnd)?;
        let ordinal_font = GdiObject::font(scale(11, dpi)?)?;
        let word_font = GdiObject::font(scale(16, dpi)?)?;
        let measure = |font, ordinal| -> Result<Vec<SIZE>> {
            let _selection = SelectedObject::new(dc.1, font)?;
            let mut metrics = TEXTMETRICW::default();
            if !unsafe { GetTextMetricsW(dc.1, &mut metrics) }.as_bool() {
                return Err(E_FAIL.into());
            }
            items
                .iter()
                .map(|item| {
                    let text = if ordinal { &item.ordinal } else { &item.word };
                    let mut size = SIZE::default();
                    if !text.is_empty()
                        && !unsafe { GetTextExtentPoint32W(dc.1, text, &mut size) }.as_bool()
                    {
                        return Err(E_FAIL.into());
                    }
                    size.cy = size.cy.max(metrics.tmHeight);
                    Ok(size)
                })
                .collect()
        };
        let ordinals = measure(&ordinal_font, true)?;
        let words = measure(&word_font, false)?;
        let measures: Vec<_> = ordinals
            .into_iter()
            .zip(words)
            .map(|(ordinal, word)| CellMeasure {
                ordinal_width: ordinal.cx,
                word_width: word.cx,
                height: ordinal.cy.max(word.cy),
            })
            .collect();
        let Some(layout) = layout_candidate_popup(&measures, anchor, work, dpi) else {
            return Ok(None);
        };
        Ok(Some(Self {
            layout,
            items,
            ordinal_font,
            word_font,
            panel_diameter: scale(12, dpi)?,
            selected_diameter: scale(8, dpi)?,
        }))
    }

    fn paint(&mut self, dc: HDC, colors: Palette) -> Result<()> {
        let bounds = self.layout.bounds;
        let client = RECT {
            right: bounds.right - bounds.left,
            bottom: bounds.bottom - bounds.top,
            ..Default::default()
        };
        let background = GdiObject::new(unsafe { CreateSolidBrush(colors.background) }.into())?;
        let outline = GdiObject::new(unsafe { CreatePen(PS_SOLID, 1, colors.outline) }.into())?;
        let selected = GdiObject::new(unsafe { CreateSolidBrush(colors.selected) }.into())?;
        let selected_pen =
            GdiObject::new(unsafe { CreatePen(PS_SOLID, 1, colors.selected) }.into())?;
        if unsafe { FillRect(dc, &client, HBRUSH(background.0 .0)) } == 0 {
            return Err(E_FAIL.into());
        }
        round_rect(dc, &background, &outline, client, self.panel_diameter)?;
        for (cell, item) in self.layout.cells.iter().zip(&self.items) {
            if item.selected {
                round_rect(
                    dc,
                    &selected,
                    &selected_pen,
                    cell.bounds,
                    self.selected_diameter,
                )?;
            }
        }
        unsafe {
            SetBkMode(dc, TRANSPARENT);
        }
        for (cell, item) in self.layout.cells.iter().zip(&mut self.items) {
            let ordinal = if item.selected {
                colors.selected_text
            } else {
                colors.ordinal
            };
            let word = if item.selected {
                colors.selected_text
            } else {
                colors.foreground
            };
            draw_text(
                dc,
                &self.ordinal_font,
                &mut item.ordinal,
                cell.ordinal,
                ordinal,
                false,
            )?;
            draw_text(dc, &self.word_font, &mut item.word, cell.word, word, true)?;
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
    foreground: COLORREF,
    ordinal: COLORREF,
    selected: COLORREF,
    selected_text: COLORREF,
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
            let system = |index| COLORREF(unsafe { GetSysColor(index) });
            return Self {
                background: system(COLOR_WINDOW),
                outline: system(COLOR_WINDOWTEXT),
                foreground: system(COLOR_WINDOWTEXT),
                ordinal: system(COLOR_WINDOWTEXT),
                selected: system(COLOR_HIGHLIGHT),
                selected_text: system(COLOR_HIGHLIGHTTEXT),
            };
        }
        let mut light = 1u32;
        let mut size = std::mem::size_of_val(&light) as u32;
        let read = unsafe {
            RegGetValueW(
                HKEY_CURRENT_USER,
                w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
                w!("AppsUseLightTheme"),
                RRF_RT_REG_DWORD,
                None,
                Some((&mut light as *mut u32).cast()),
                Some(&mut size),
            )
        };
        let (background, outline, foreground, ordinal, selected) = if read.is_ok() && light == 0 {
            (0x242424, 0x686868, 0xf2f2f2, 0xbdbdbd, 0x075cb5)
        } else {
            (0xfcfcfc, 0xc7c7c7, 0x202020, 0x606060, 0x0a64d8)
        };
        let rgb = |v: u32| COLORREF(((v & 0xff) << 16) | (v & 0xff00) | ((v >> 16) & 0xff));
        Self {
            background: rgb(background),
            outline: rgb(outline),
            foreground: rgb(foreground),
            ordinal: rgb(ordinal),
            selected: rgb(selected),
            selected_text: rgb(0xffffff),
        }
    }
}
