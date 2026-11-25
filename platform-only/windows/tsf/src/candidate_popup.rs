use crate::candidate_layout::{
    layout_candidate_popup, pack_l1_rows, CellMeasure, L1PageLayout, L1Rows, PopupLayout,
    Presentation,
};
use crate::com::Object;
use crate::keys::Draft;
use std::cell::{Cell, RefCell};
use std::ops::Range;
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
// DT_END_ELLIPSIS inserts three periods, not U+2026.
const END_ELLIPSIS: [u16; 3] = [b'.' as u16; 3];

pub(crate) struct PopupItem {
    pub ordinal: Vec<u16>,
    pub word: Vec<u16>,
    pub selected: bool,
}

pub(crate) fn popup_items(draft: &Draft) -> Vec<PopupItem> {
    draft
        .visible()
        .iter()
        .enumerate()
        .map(|(index, word)| PopupItem {
            ordinal: (index + 1).to_string().encode_utf16().collect(),
            word: popup_word(draft, index + draft.page_start(), word),
            selected: index + draft.page_start() == draft.highlighted,
        })
        .collect()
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

struct WindowState {
    hwnd: Cell<HWND>,
    owner: HWND,
    revision: Cell<u64>,
    shape: Cell<(i32, i32, i32)>,
    palette: Cell<Palette>,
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
        self.state.frame.borrow().is_some()
            && unsafe { IsWindowVisible(self.state.hwnd.get()) }.as_bool()
    }

    pub(crate) fn present(&self, draft: &Draft, anchor: RECT, work: RECT, dpi: u32) -> Result<()> {
        let result = self.present_frame(draft, anchor, work, dpi);
        if result.is_err() {
            self.hide();
        }
        result
    }

    fn present_frame(&self, draft: &Draft, anchor: RECT, work: RECT, mut dpi: u32) -> Result<()> {
        let state = &self.state;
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
            let frame = Frame::measure(hwnd, draft, anchor, work, dpi)?;
            if !current() {
                return Err(E_INVALIDARG.into());
            }
            let Some(frame) = frame else {
                // The edit target is still valid. A work area that cannot fit
                // any frame must hide only the popup, not end composition.
                self.hide();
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
            state.frame.replace(None);
            unsafe {
                detach(hwnd, data);
            }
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
fn measurement_test_draft() -> Draft {
    Draft {
        raw: b"nihao".to_vec(),
        candidates: vec!["你好".into()],
        highlighted: 0,
        page_size: 5,
        annotations: Vec::new(),
        auxiliary_trigger: None,
        auxiliary_active: false,
        accepts_semicolon: false,
        pinyin: String::new(),
        vertical: false,
        width_dip: 520,
    }
}

#[cfg(test)]
#[test]
fn candidate_measurement_does_not_fail_when_no_popup_can_fit() {
    let popup = CandidatePopup::new(HWND::default()).unwrap();
    let draft = measurement_test_draft();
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
fn candidate_popup_prepares_all_measures_and_reserves_hidden_ordinals() {
    use crate::candidate_layout::layout_measured_candidate_popup;

    let popup = CandidatePopup::new(HWND::default()).unwrap();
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
    assert_eq!(popup_items(&draft).len(), 2);
    assert_eq!(prepared.measures.len(), 3);
    assert!(prepared.measures[0].word_width > prepared.measures[1].word_width);
    let rows = prepared.pack(800).unwrap();
    assert_eq!(rows.rows(), &[0..1, 1..3]);
    let layout = || layout_measured_candidate_popup(&rows, 0..3, anchor, work).unwrap();
    let first_row = prepared.frame(layout(), 0..1, 0).unwrap().unwrap();
    let second_row = prepared.frame(layout(), 1..3, 2).unwrap().unwrap();
    assert_eq!(second_row.items[0].word, popup_word(&draft, 0, "同"));
    assert!(second_row.items[0].ordinal.is_empty());
    assert_eq!(second_row.items[1].ordinal, vec![b'1' as u16]);
    assert_eq!(second_row.items[2].ordinal, vec![b'2' as u16]);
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

    let popup = CandidatePopup::new(HWND::default()).unwrap();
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
        foreground: black,
        ordinal: black,
        selected: white,
        selected_text: black,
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

// Cached for one candidate snapshot and DPI; viewport and selection do not require a new GDI measure.
#[allow(dead_code)]
pub(crate) struct PreparedL1Popup {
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

#[allow(dead_code)]
impl PreparedL1Popup {
    pub(crate) fn measure(hwnd: HWND, draft: &Draft, dpi: u32) -> Result<Self> {
        let dc = MeasureDc::new(hwnd)?;
        let fonts = Rc::new(PopupFonts::new(dpi)?);
        let ordinals: Vec<_> = (1..=draft.page_size.min(draft.candidates.len()))
            .map(|ordinal| ordinal.to_string().encode_utf16().collect())
            .collect();
        let words: Vec<_> = draft
            .candidates
            .iter()
            .enumerate()
            .map(|(index, word)| popup_word(draft, index, word))
            .collect();
        // Every row uses the same measured ordinal slot, whether numbered or not.
        let ordinal_sizes = measure_text(dc.1, &fonts.ordinal, ordinals.iter().map(Vec::as_slice))?;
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
        let mut word_sizes = measure_text(
            dc.1,
            &fonts.word,
            words
                .iter()
                .map(Vec::as_slice)
                .chain([END_ELLIPSIS.as_slice()]),
        )?;
        let ellipsis_width_px = word_sizes.pop().ok_or(E_FAIL)?.cx;
        let measures = word_sizes
            .into_iter()
            .map(|word| cell_measure(ordinal, word))
            .collect();
        Ok(Self {
            dpi,
            item_limit: draft.page_size,
            presentation: presentation(draft, dpi)?,
            fonts,
            measures,
            ellipsis_width_px,
            ordinals,
            words,
            pinyin: draft.pinyin.encode_utf16().collect(),
        })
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
        frame.word_ellipses = word_ellipses;
        Ok(Some(frame))
    }
}

struct Frame {
    layout: PopupLayout,
    items: Vec<PopupItem>,
    word_ellipses: Vec<Option<RECT>>,
    pinyin: Vec<u16>,
    fonts: Rc<PopupFonts>,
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
        let fonts = Rc::new(PopupFonts::new(dpi)?);
        let ordinals = measure_text(
            dc.1,
            &fonts.ordinal,
            items.iter().map(|item| item.ordinal.as_slice()),
        )?;
        let words = measure_text(
            dc.1,
            &fonts.word,
            items.iter().map(|item| item.word.as_slice()),
        )?;
        let measures: Vec<_> = ordinals
            .into_iter()
            .zip(words)
            .map(|(ordinal, word)| cell_measure(ordinal, word))
            .collect();
        let Some(layout) =
            layout_candidate_popup(&measures, anchor, work, dpi, presentation(draft, dpi)?)
        else {
            return Ok(None);
        };
        Self::new(
            layout,
            items,
            draft.pinyin.encode_utf16().collect(),
            fonts,
            dpi,
        )
        .map(Some)
    }

    fn new(
        layout: PopupLayout,
        items: Vec<PopupItem>,
        pinyin: Vec<u16>,
        fonts: Rc<PopupFonts>,
        dpi: u32,
    ) -> Result<Self> {
        Ok(Self {
            layout,
            items,
            word_ellipses: Vec::new(),
            pinyin,
            fonts,
            panel_diameter: scale(12, dpi)?,
            selected_diameter: scale(8, dpi)?,
        })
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
        for (index, (cell, item)) in self.layout.cells.iter().zip(&mut self.items).enumerate() {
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
