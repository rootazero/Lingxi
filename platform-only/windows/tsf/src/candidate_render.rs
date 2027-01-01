//! Popup-thread DirectWrite layouts and Direct2D DC rendering. Keep the DLLs
//! alive until the last layout, target, brush, format and factory are released.
use super::{Frame, Palette};
use std::{cell::RefCell, collections::HashMap, ffi::c_void, rc::Rc};
use windows::Win32::Foundation::{FreeLibrary, COLORREF, E_FAIL, HMODULE, RECT, SIZE};
use windows::Win32::Graphics::Direct2D::Common::{
    D2D1_ALPHA_MODE_IGNORE, D2D1_COLOR_F, D2D1_PIXEL_FORMAT, D2D_RECT_F,
};
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::HDC;
use windows::Win32::System::LibraryLoader::{
    GetProcAddress, LoadLibraryExW, LOAD_LIBRARY_SEARCH_SYSTEM32,
};
use windows_core::{s, w, Interface, Result, GUID, HRESULT};
use windows_numerics::Vector2;

#[cfg(test)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Failure {
    Factory,
    Font,
    Layout,
    Target,
    Brush,
    Bind,
    EndDraw,
}

#[cfg(test)]
thread_local! {
    static FAILURE: std::cell::Cell<Option<Failure>> = const { std::cell::Cell::new(None) };
}

#[cfg(test)]
fn inject(point: Failure) -> Result<()> {
    if FAILURE.get() == Some(point) {
        FAILURE.set(None);
        return Err(if point == Failure::EndDraw {
            windows::Win32::Foundation::D2DERR_RECREATE_TARGET
        } else {
            E_FAIL
        }
        .into());
    }
    Ok(())
}

struct Library(HMODULE);
impl Drop for Library {
    fn drop(&mut self) {
        unsafe {
            let _ = FreeLibrary(self.0);
        }
    }
}

pub(super) struct Renderer {
    surface: RefCell<Option<(ID2D1DCRenderTarget, ID2D1SolidColorBrush)>>,
    ordinal: IDWriteTextFormat,
    word: IDWriteTextFormat,
    write: IDWriteFactory,
    d2d: ID2D1Factory,
    _libraries: [Library; 2],
}

impl Renderer {
    pub(super) fn new() -> Result<Self> {
        #[cfg(test)]
        inject(Failure::Factory)?;
        // Use the SDK signatures, without adding either optional DLL to the TIP's imports.
        type CreateWrite = unsafe extern "system" fn(
            DWRITE_FACTORY_TYPE,
            *const GUID,
            *mut *mut c_void,
        ) -> HRESULT;
        type CreateD2D = unsafe extern "system" fn(
            D2D1_FACTORY_TYPE,
            *const GUID,
            *const D2D1_FACTORY_OPTIONS,
            *mut *mut c_void,
        ) -> HRESULT;
        unsafe {
            let write_lib = Library(LoadLibraryExW(
                w!("dwrite.dll"),
                None,
                LOAD_LIBRARY_SEARCH_SYSTEM32,
            )?);
            let d2d_lib = Library(LoadLibraryExW(
                w!("d2d1.dll"),
                None,
                LOAD_LIBRARY_SEARCH_SYSTEM32,
            )?);
            let create_write: CreateWrite = std::mem::transmute(
                GetProcAddress(write_lib.0, s!("DWriteCreateFactory")).ok_or(E_FAIL)?,
            );
            let create_d2d: CreateD2D = std::mem::transmute(
                GetProcAddress(d2d_lib.0, s!("D2D1CreateFactory")).ok_or(E_FAIL)?,
            );
            let mut raw = std::ptr::null_mut();
            create_write(DWRITE_FACTORY_TYPE_SHARED, &IDWriteFactory::IID, &mut raw).ok()?;
            let write = IDWriteFactory::from_raw(raw);
            let mut raw = std::ptr::null_mut();
            create_d2d(
                D2D1_FACTORY_TYPE_SINGLE_THREADED,
                &ID2D1Factory::IID,
                std::ptr::null(),
                &mut raw,
            )
            .ok()?;
            let d2d = ID2D1Factory::from_raw(raw);
            Ok(Self {
                surface: RefCell::new(None),
                ordinal: text_format(&write, 11.0)?,
                word: text_format(&write, 16.0)?,
                write,
                d2d,
                _libraries: [write_lib, d2d_lib],
            })
        }
    }

    fn create_surface(&self) -> Result<(ID2D1DCRenderTarget, ID2D1SolidColorBrush)> {
        let properties = D2D1_RENDER_TARGET_PROPERTIES {
            pixelFormat: D2D1_PIXEL_FORMAT {
                format: DXGI_FORMAT_B8G8R8A8_UNORM,
                alphaMode: D2D1_ALPHA_MODE_IGNORE,
            },
            ..Default::default()
        };
        unsafe {
            #[cfg(test)]
            inject(Failure::Target)?;
            let target = self.d2d.CreateDCRenderTarget(&properties)?;
            #[cfg(test)]
            inject(Failure::Brush)?;
            let brush = target.CreateSolidColorBrush(&D2D1_COLOR_F::default(), None)?;
            Ok((target, brush))
        }
    }
}

fn text_format(factory: &IDWriteFactory, size: f32) -> Result<IDWriteTextFormat> {
    unsafe {
        #[cfg(test)]
        inject(Failure::Font)?;
        let format = factory.CreateTextFormat(
            w!("Segoe UI"),
            None::<&IDWriteFontCollection>,
            DWRITE_FONT_WEIGHT_NORMAL,
            DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            size,
            w!("zh-CN"),
        )?;
        format.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
        format.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_LEADING)?;
        Ok(format)
    }
}

struct Text {
    layout: IDWriteTextLayout,
    size: SIZE,
    left: i32,
    ascent: i32,
    baseline: f32,
}

impl Text {
    fn new(
        factory: &IDWriteFactory,
        format: &IDWriteTextFormat,
        text: &[u16],
        dpi: u32,
    ) -> Result<Self> {
        #[cfg(test)]
        inject(Failure::Layout)?;
        let layout = unsafe { factory.CreateTextLayout(text, format, 8192.0, 8192.0) }?;
        let mut metrics = DWRITE_TEXT_METRICS::default();
        let mut line = [DWRITE_LINE_METRICS::default()];
        let mut count = 0;
        let ink = unsafe {
            layout.GetMetrics(&mut metrics)?;
            layout.GetLineMetrics(Some(&mut line), &mut count)?;
            layout.GetOverhangMetrics()?
        };
        if count != 1 || dpi == 0 {
            return Err(E_FAIL.into());
        }
        // Overhangs are relative to the layout box, not the advance width.
        let baseline = line[0].baseline;
        let left = to_pixels(ink.left, dpi);
        let ascent = to_pixels(baseline + ink.top.max(0.0), dpi);
        let right = metrics
            .widthIncludingTrailingWhitespace
            .max(metrics.layoutWidth + ink.right);
        let bottom = metrics.height.max(metrics.layoutHeight + ink.bottom);
        let size = SIZE {
            cx: left + to_pixels(right, dpi),
            cy: ascent + to_pixels(bottom - baseline, dpi),
        };
        Ok(Self {
            layout,
            size,
            left,
            ascent,
            baseline,
        })
    }

    fn clusters(&self, len: usize) -> Result<Vec<DWRITE_CLUSTER_METRICS>> {
        let mut clusters = vec![DWRITE_CLUSTER_METRICS::default(); len];
        let mut count = 0;
        unsafe {
            self.layout
                .GetClusterMetrics(Some(&mut clusters), &mut count)?;
        }
        clusters.truncate(count as usize);
        Ok(clusters)
    }
}

/// Layouts belong exclusively to the active draft and DPI. The owner drops last.
pub(super) struct RenderedText {
    ordinals: HashMap<Vec<u16>, Text>,
    words: HashMap<Vec<u16>, Text>,
    dpi: u32,
    renderer: Rc<Renderer>,
}

impl RenderedText {
    pub(super) fn measure(
        renderer: Rc<Renderer>,
        dpi: u32,
        ordinals: &[Vec<u16>],
        words: &[Vec<u16>],
        header: &[u16],
        supplements: &[super::SupplementCandidate],
    ) -> Result<Self> {
        let mut measured = Self {
            ordinals: HashMap::new(),
            words: HashMap::new(),
            dpi,
            renderer,
        };
        let markers: Vec<_> = if supplements.is_empty() {
            vec![]
        } else {
            (1..=10).map(super::supplement_label).collect()
        };
        for text in ordinals
            .iter()
            .map(Vec::as_slice)
            .chain((!header.is_empty()).then_some(header))
            .chain((!header.is_empty()).then_some(super::END_ELLIPSIS.as_slice()))
            .chain(markers.iter().map(Vec::as_slice))
        {
            measured.ordinals.insert(
                text.to_vec(),
                Text::new(
                    &measured.renderer.write,
                    &measured.renderer.ordinal,
                    text,
                    dpi,
                )?,
            );
        }
        for text in words
            .iter()
            .cloned()
            .chain([super::END_ELLIPSIS.to_vec()])
            .chain(
                supplements
                    .iter()
                    .take(2)
                    .map(|s| s.text.encode_utf16().collect()),
            )
        {
            if !text.is_empty() && !measured.words.contains_key(&text) {
                let layout = Text::new(
                    &measured.renderer.write,
                    &measured.renderer.word,
                    &text,
                    dpi,
                )?;
                measured.words.insert(text, layout);
            }
        }
        Ok(measured)
    }

    pub(super) fn size(&self, text: &[u16], ordinal: bool) -> Result<SIZE> {
        let map = if ordinal { &self.ordinals } else { &self.words };
        map.get(text)
            .map(|text| text.size)
            .ok_or_else(|| E_FAIL.into())
    }

    pub(super) fn paint(&self, dc: HDC, frame: &Frame, colors: Palette) -> Result<()> {
        // Take ownership across graphics calls. Every error discards the target
        // and brush together, including D2DERR_RECREATE_TARGET from EndDraw.
        let surface = match self.renderer.surface.take() {
            Some(surface) => surface,
            None => self.renderer.create_surface()?,
        };
        let (target, brush) = &surface;
        let client = frame.client();
        unsafe {
            target.SetDpi(self.dpi as f32, self.dpi as f32);
            #[cfg(test)]
            inject(Failure::Bind)?;
            target.BindDC(dc, &client)?;
            target.BeginDraw();
        }
        let canvas = Canvas {
            target,
            brush,
            scale: 96.0 / self.dpi as f32,
            colors,
        };
        let result = self.draw(&canvas, frame);
        unsafe {
            target.EndDraw(None, None)?;
        }
        #[cfg(test)]
        inject(Failure::EndDraw)?;
        result?;
        self.renderer.surface.replace(Some(surface));
        Ok(())
    }

    fn draw(&self, canvas: &Canvas, frame: &Frame) -> Result<()> {
        let colors = canvas.colors;
        let client = frame.client();
        unsafe {
            canvas.target.Clear(Some(&color(colors.outline)));
        }
        canvas.fill(
            RECT {
                left: 1,
                top: 1,
                right: client.right - 1,
                bottom: client.bottom - 1,
            },
            0,
            colors.background,
        );
        for separator in frame.dividers() {
            canvas.fill(separator, 0, colors.divider);
        }
        if let Some(header) = frame.layout.header {
            self.draw_text(canvas, &frame.pinyin, header, colors.ordinal, true)?;
        }
        if let Some(points) = frame.chevron_points() {
            let points = points.map(|p| Vector2 {
                X: p.x as f32 * canvas.scale,
                Y: p.y as f32 * canvas.scale,
            });
            for pair in points.windows(2) {
                unsafe {
                    canvas.target.DrawLine(
                        pair[0],
                        pair[1],
                        canvas.brush(colors.foreground),
                        canvas.scale,
                        None::<&ID2D1StrokeStyle>,
                    );
                }
            }
        }
        for (cell, item) in frame.layout.cells.iter().zip(&frame.items) {
            if item.selected {
                canvas.fill(
                    cell.bounds,
                    frame.selected_diameter,
                    if colors.high_contrast {
                        colors.selected
                    } else {
                        colors.selection
                    },
                );
                if !colors.high_contrast {
                    canvas.fill(
                        frame.accent_bar(cell.bounds),
                        frame.accent_width,
                        colors.accent,
                    );
                }
            }
            let (ordinal, word) = colors.item_colors(item.selected);
            if !item.ordinal.is_empty() {
                self.draw_text(canvas, &item.ordinal, cell.ordinal, ordinal, true)?;
            }
            self.draw_text(canvas, &item.word, cell.word, word, false)?;
        }
        Ok(())
    }

    fn draw_text(
        &self,
        canvas: &Canvas,
        text: &[u16],
        bounds: RECT,
        color: COLORREF,
        ordinal: bool,
    ) -> Result<()> {
        let (map, format) = if ordinal {
            (&self.ordinals, &self.renderer.ordinal)
        } else {
            (&self.words, &self.renderer.word)
        };
        let full = map.get(text).ok_or(E_FAIL)?;
        let width = bounds.right - bounds.left;
        if full.size.cx <= width {
            canvas.text(full, bounds, color);
            return Ok(());
        }
        let marker = map.get(super::END_ELLIPSIS.as_slice()).ok_or(E_FAIL)?;
        let room = width - marker.size.cx;
        if room < 0 {
            return Err(E_FAIL.into());
        }
        let marker_bounds = RECT {
            left: bounds.left + room,
            ..bounds
        };
        if room > 0 {
            let clusters = full.clusters(text.len())?;
            let mut advance = 0.0;
            let mut end = 0;
            let mut count = 0;
            for cluster in &clusters {
                advance += cluster.width;
                if to_pixels(advance, self.dpi) > room {
                    break;
                }
                end += usize::from(cluster.length);
                count += 1;
            }
            // Re-shaping a prefix can change its last glyph and overhang.
            while count > 0 {
                let prefix = Text::new(&self.renderer.write, format, &text[..end], self.dpi)?;
                if prefix.size.cx <= room {
                    canvas.text(
                        &prefix,
                        RECT {
                            right: marker_bounds.left,
                            ..bounds
                        },
                        color,
                    );
                    break;
                }
                count -= 1;
                end -= usize::from(clusters[count].length);
            }
        }
        canvas.text(marker, marker_bounds, color);
        Ok(())
    }
}

struct Canvas<'a> {
    target: &'a ID2D1DCRenderTarget,
    brush: &'a ID2D1SolidColorBrush,
    scale: f32,
    colors: Palette,
}

impl Canvas<'_> {
    fn brush(&self, value: COLORREF) -> &ID2D1SolidColorBrush {
        unsafe {
            self.brush.SetColor(&color(value));
        }
        self.brush
    }

    fn fill(&self, bounds: RECT, diameter: i32, value: COLORREF) {
        let rect = rect(bounds, self.scale);
        let radius = diameter as f32 * self.scale / 2.0;
        unsafe {
            if diameter == 0 {
                self.target.FillRectangle(&rect, self.brush(value));
            } else {
                self.target.FillRoundedRectangle(
                    &D2D1_ROUNDED_RECT {
                        rect,
                        radiusX: radius,
                        radiusY: radius,
                    },
                    self.brush(value),
                );
            }
        }
    }

    fn text(&self, text: &Text, bounds: RECT, value: COLORREF) {
        let top = bounds.top + (bounds.bottom - bounds.top - text.size.cy) / 2;
        let origin = Vector2 {
            X: (bounds.left + text.left) as f32 * self.scale,
            Y: (top + text.ascent) as f32 * self.scale - text.baseline,
        };
        let options = if self.colors.high_contrast {
            D2D1_DRAW_TEXT_OPTIONS_NONE
        } else {
            D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT
        };
        unsafe {
            self.target
                .PushAxisAlignedClip(&rect(bounds, self.scale), D2D1_ANTIALIAS_MODE_ALIASED);
            self.target
                .DrawTextLayout(origin, &text.layout, self.brush(value), options);
            self.target.PopAxisAlignedClip();
        }
    }
}

fn to_pixels(dip: f32, dpi: u32) -> i32 {
    (dip * dpi as f32 / 96.0).ceil().max(0.0) as i32
}

fn rect(bounds: RECT, scale: f32) -> D2D_RECT_F {
    D2D_RECT_F {
        left: bounds.left as f32 * scale,
        top: bounds.top as f32 * scale,
        right: bounds.right as f32 * scale,
        bottom: bounds.bottom as f32 * scale,
    }
}

fn color(color: COLORREF) -> D2D1_COLOR_F {
    D2D1_COLOR_F {
        r: (color.0 & 0xff) as f32 / 255.0,
        g: ((color.0 >> 8) & 0xff) as f32 / 255.0,
        b: ((color.0 >> 16) & 0xff) as f32 / 255.0,
        a: 1.0,
    }
}

#[cfg(test)]
mod tests {
    use super::super::{
        measurement_test_draft, CandidatePopup, GdiObject, MeasureDc, PreparedL1Popup,
        SelectedObject, Selection,
    };
    use super::*;
    use crate::candidate_layout::layout_measured_candidate_popup;
    use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
    use windows::Win32::Graphics::Gdi::*;
    use windows::Win32::UI::WindowsAndMessaging::*;

    fn offscreen_pixels(hwnd: HWND, frame: &Frame, colors: Palette) -> Vec<u32> {
        struct Dc(HDC);
        impl Drop for Dc {
            fn drop(&mut self) {
                unsafe {
                    let _ = DeleteDC(self.0);
                }
            }
        }
        let client = frame.client();
        let window = MeasureDc::new(hwnd).unwrap();
        let surface = Dc(unsafe { CreateCompatibleDC(Some(window.1)) });
        let bitmap = GdiObject::new(
            unsafe { CreateCompatibleBitmap(window.1, client.right, client.bottom) }.into(),
        )
        .unwrap();
        let _selected = SelectedObject::new(surface.0, &bitmap).unwrap();
        frame
            .native
            .as_ref()
            .unwrap()
            .paint(surface.0, frame, colors)
            .unwrap();
        word_pixels(surface.0, frame.layout.cells[0].word)
    }

    fn word_pixels(dc: HDC, word: RECT) -> Vec<u32> {
        let pixels = (word.top..word.bottom)
            .flat_map(|y| (word.left..word.right).map(move |x| unsafe { GetPixel(dc, x, y).0 }))
            .collect::<Vec<_>>();
        assert!(!pixels.contains(&CLR_INVALID));
        pixels
    }

    #[test]
    fn native_color_emoji_and_complete_marker_at_each_dpi() {
        let popup = CandidatePopup::new(HWND::default(), |_| {}).unwrap();
        let hwnd = popup.state.hwnd.get();
        let white = COLORREF(0xffffff);
        let black = COLORREF(0);
        let colors = Palette {
            background: white,
            outline: white,
            divider: white,
            ordinal: black,
            foreground: black,
            accent: black,
            selection: white,
            selected: black,
            selected_text: white,
            high_contrast: false,
        };
        let mut draft = measurement_test_draft();
        draft.candidates = vec!["😀".into(), "𠀀中A👩‍💻e\u{301}  ".into(), "...".into()];
        for dpi in [96, 144, 192] {
            let prepared = popup.state.measure_native(hwnd, &draft, dpi, &[]).unwrap();
            let native = prepared.native.as_ref().unwrap();
            let text = &prepared.words[1];
            let clusters = native.words[text].clusters(text.len()).unwrap();
            let mut index = 0;
            for cluster in clusters {
                index += usize::from(cluster.length);
                assert!(String::from_utf16(&text[..index]).is_ok());
            }
            assert_eq!(index, text.len());
            let chrome = 2 * super::super::scale(4, dpi).unwrap()
                + super::super::scale(28, dpi).unwrap()
                + 2 * super::super::scale(6, dpi).unwrap()
                + super::super::scale(4, dpi).unwrap()
                + prepared.measures[0].ordinal_width;
            let threshold = chrome + prepared.ellipsis_width_px;
            assert!(prepared.pack(0).is_none());
            assert!(prepared.pack(threshold - 1).is_none());
            let frame = |i, width| {
                let rows = prepared.pack(width).unwrap();
                let work = RECT {
                    right: width,
                    bottom: 500,
                    ..Default::default()
                };
                let page = layout_measured_candidate_popup(&rows, i..i + 1, RECT::default(), work)
                    .unwrap();
                prepared.frame(page, i..i + 1, i).unwrap().unwrap()
            };
            let emoji = frame(0, chrome + prepared.measures[0].word_width);
            let pixels = offscreen_pixels(hwnd, &emoji, colors);
            assert!(
                pixels
                    .iter()
                    .any(|pixel| (pixel & 255) > 180 && (pixel >> 16 & 255) < 100),
                "missing yellow emoji pixels at {dpi}"
            );
            let long = frame(1, threshold);
            let marker = frame(2, threshold);
            let pixels = offscreen_pixels(hwnd, &long, colors);
            assert!(pixels.iter().any(|&pixel| pixel != white.0));
            assert!(
                pixels == offscreen_pixels(hwnd, &marker, colors),
                "partial cluster at {dpi}"
            );
            assert_eq!(long.items[0].word, *text);
            assert_eq!(
                String::from_utf16_lossy(&long.accessible_name()),
                format!("1 {}\0", draft.candidates[1])
            );
            let contrast = Palette {
                high_contrast: true,
                ..colors
            };
            let mut requests = Vec::new();
            contrast.apply_attributes(|attribute, _| {
                requests.push(attribute);
                Err(E_FAIL.into())
            });
            use windows::Win32::Graphics::Dwm::{
                DWMWA_BORDER_COLOR, DWMWA_USE_IMMERSIVE_DARK_MODE, DWMWA_WINDOW_CORNER_PREFERENCE,
            };
            assert_eq!(
                requests,
                [
                    DWMWA_WINDOW_CORNER_PREFERENCE,
                    DWMWA_USE_IMMERSIVE_DARK_MODE,
                    DWMWA_BORDER_COLOR
                ]
            );
            let pixels = offscreen_pixels(hwnd, &long, contrast);
            assert!(pixels.contains(&black.0) && pixels.iter().any(|&pixel| pixel != black.0));
        }
    }

    fn publish(popup: &CandidatePopup, id: u64) {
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
        popup
            .present(
                &Rc::new(measurement_test_draft()),
                &[],
                Selection::default(),
                anchor,
                work,
                96,
                || id,
                || true,
            )
            .unwrap();
        assert_eq!(popup.view().unwrap().view_id, id);
        assert!(popup.state.painted.get());
        assert!(unsafe { IsWindowVisible(hwnd) }.as_bool());
    }

    #[test]
    fn native_failures_republish_visible_gdi_then_rebuild_or_lock() {
        let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
        for failure in [
            Failure::Factory,
            Failure::Font,
            Failure::Layout,
            Failure::Target,
            Failure::Brush,
            Failure::Bind,
            Failure::EndDraw,
        ] {
            let popup = CandidatePopup::new(unsafe { GetForegroundWindow() }, |_| {}).unwrap();
            let state = &popup.state;
            let hwnd = state.hwnd.get();
            FAILURE.set(Some(failure));
            publish(&popup, 1);
            assert_eq!(
                FAILURE.take(),
                None,
                "failure point was never reached: {failure:?}"
            );
            assert_eq!(state.native_failures.get(), 1);
            let view = popup.view().unwrap();
            let cell = &view.layout.popup.cells[0];
            let old = state.hit(cell.bounds.left, cell.bounds.top).unwrap();
            state.pressed.set(Some(old));
            state.queue_hit(old);
            let dc = MeasureDc::new(hwnd).unwrap();
            let pixels = word_pixels(dc.1, cell.word);
            assert!(
                pixels.iter().any(|pixel| *pixel != pixels[0]),
                "blank GDI after {failure:?}"
            );
            drop(dc);
            let dpi = unsafe { windows::Win32::UI::HiDpi::GetDpiForWindow(hwnd) };
            let gdi = PreparedL1Popup::measure(hwnd, &view.draft, dpi).unwrap();
            assert_eq!(cell.word.right - cell.word.left, gdi.measures[0].word_width);
            assert!(state
                .measured
                .borrow()
                .as_ref()
                .unwrap()
                .prepared
                .native
                .is_none());
            if failure == Failure::EndDraw {
                assert!(state
                    .renderer
                    .borrow()
                    .as_ref()
                    .unwrap()
                    .surface
                    .borrow()
                    .is_none());
            } else {
                FAILURE.set(Some(Failure::EndDraw));
            }
            publish(&popup, 2);
            assert!(state.pressed.get().is_none() && state.pending_hit.get().is_none());
            assert_eq!(popup.view().unwrap().validate_hit(old), None);
            if failure == Failure::EndDraw {
                assert_eq!(state.native_failures.get(), 0);
                assert!(state
                    .renderer
                    .borrow()
                    .as_ref()
                    .unwrap()
                    .surface
                    .borrow()
                    .is_some());
            } else {
                assert_eq!(FAILURE.take(), None);
                assert_eq!(state.native_failures.get(), 2);
                publish(&popup, 3);
                assert!(state
                    .measured
                    .borrow()
                    .as_ref()
                    .unwrap()
                    .prepared
                    .native
                    .is_none());
            }
        }
    }

    #[test]
    fn asynchronous_device_loss_revokes_before_gdi_reflow() {
        let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
        let popup = CandidatePopup::new(unsafe { GetForegroundWindow() }, |_| {}).unwrap();
        publish(&popup, 1);
        let state = &popup.state;
        let hwnd = state.hwnd.get();
        let cell = popup.view().unwrap().layout.popup.cells[0].bounds;
        let old = state.hit(cell.left, cell.top).unwrap();
        state.pressed.set(Some(old));
        state.queue_hit(old);
        FAILURE.set(Some(Failure::EndDraw));
        unsafe {
            assert!(InvalidateRect(Some(hwnd), None, false).as_bool());
            assert!(UpdateWindow(hwnd).as_bool());
        }
        assert_eq!(FAILURE.take(), None);
        assert!(popup.view().is_none());
        assert!(state.pressed.get().is_none() && state.pending_hit.get().is_none());
        assert_eq!(unsafe { GetWindowTextLengthW(hwnd) }, 0);
        assert!(state.retry_gdi.get());
        assert_ne!(state.reflow_timer.get(), 0);
        publish(&popup, 2);
        assert!(state
            .measured
            .borrow()
            .as_ref()
            .unwrap()
            .prepared
            .native
            .is_none());
        assert_eq!(popup.view().unwrap().validate_hit(old), None);
        publish(&popup, 3);
        assert!(state
            .measured
            .borrow()
            .as_ref()
            .unwrap()
            .prepared
            .native
            .is_some());
    }

    #[test]
    fn repaint_reentry_retires_text_hits_and_name() {
        let _foreground = crate::TEST_FOREGROUND.read().unwrap_or_else(|e| e.into_inner());
        let popup = CandidatePopup::new(unsafe { GetForegroundWindow() }, |_| {}).unwrap();
        publish(&popup, 1);
        let state = &popup.state;
        let hwnd = state.hwnd.get();
        let frame = state.frame.borrow().clone().unwrap();
        let _drawing = frame.borrow_mut();
        state.painting.set(true);
        unsafe {
            SendMessageW(hwnd, WM_PAINT, Some(WPARAM(0)), Some(LPARAM(0)));
        }
        state.painting.set(false);
        assert!(popup.view().is_none());
        assert!(!state.painted.get());
        assert!(state.frame.borrow().is_none() && state.measured.borrow().is_none());
        assert_eq!(unsafe { GetWindowTextLengthW(hwnd) }, 0);
        assert!(!unsafe { IsWindowVisible(hwnd) }.as_bool());
    }
}
