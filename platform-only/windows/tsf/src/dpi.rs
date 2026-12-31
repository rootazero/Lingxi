//! The popup draws in physical pixels whatever the host's DPI awareness is.
use windows::Win32::Foundation::{E_FAIL, HWND, RECT};
use windows::Win32::UI::HiDpi::{
    GetWindowDpiAwarenessContext, SetThreadDpiAwarenessContext, DPI_AWARENESS_CONTEXT,
    DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
};
use windows::Win32::UI::WindowsAndMessaging::{GetAncestor, GetWindowRect, GA_ROOT};
use windows_core::Result;

/// Restores the host thread's awareness on drop. Never hold it across a call into the host.
pub(crate) struct ThreadDpi(DPI_AWARENESS_CONTEXT);

#[cfg(test)]
thread_local! {
    pub(crate) static REJECT_NEXT_SWITCH: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

impl ThreadDpi {
    fn switch(context: DPI_AWARENESS_CONTEXT) -> Result<Self> {
        // Exercise the real API's null-return path without changing the caller's DPI context.
        #[cfg(test)]
        let context = if REJECT_NEXT_SWITCH.replace(false) {
            DPI_AWARENESS_CONTEXT::default()
        } else {
            context
        };
        let previous = unsafe { SetThreadDpiAwarenessContext(context) };
        if previous.0.is_null() {
            return Err(E_FAIL.into());
        }
        Ok(Self(previous))
    }

    pub(crate) fn per_monitor() -> Result<Self> {
        Self::switch(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)
    }

    /// For calls back into the host from the popup's own window procedure.
    pub(crate) fn of_window(hwnd: HWND) -> Result<Self> {
        Self::switch(unsafe { GetWindowDpiAwarenessContext(hwnd) })
    }
}

impl Drop for ThreadDpi {
    fn drop(&mut self) {
        unsafe { SetThreadDpiAwarenessContext(self.0) };
    }
}

/// Converts a rectangle reported by the host of `hwnd` into physical screen pixels.
///
/// `LogicalToPhysicalPointForPerMonitorDPI` rejects points outside the window, but a caret may
/// stick out of it, so scale by the top-level window's rectangle in both coordinate spaces instead.
/// `hwnd` itself may be an empty input window, as in Windows Terminal.
pub(crate) fn physical_rect(hwnd: HWND, rect: RECT) -> Result<RECT> {
    let hwnd = unsafe { GetAncestor(hwnd, GA_ROOT) };
    let logical = window_rect(hwnd)?;
    let _awareness = ThreadDpi::per_monitor()?;
    map_rect(rect, logical, window_rect(hwnd)?).ok_or_else(|| E_FAIL.into())
}

fn window_rect(hwnd: HWND) -> Result<RECT> {
    let mut rect = RECT::default();
    unsafe { GetWindowRect(hwnd, &mut rect)? };
    Ok(rect)
}

pub(crate) fn map_rect(rect: RECT, from: RECT, to: RECT) -> Option<RECT> {
    if rect.right < rect.left || rect.bottom <= rect.top {
        return None;
    }
    let map = |value: i32, from: (i32, i32), to: (i32, i32)| {
        let size = i64::from(from.1) - i64::from(from.0);
        let scaled = i64::from(to.1) - i64::from(to.0);
        if size <= 0 || scaled <= 0 {
            return None;
        }
        let offset = (i64::from(value) - i64::from(from.0)).checked_mul(scaled)?;
        let delta = offset.checked_add(size / 2)?.div_euclid(size);
        i32::try_from(i64::from(to.0).checked_add(delta)?).ok()
    };
    let x = |value| map(value, (from.left, from.right), (to.left, to.right));
    let y = |value| map(value, (from.top, from.bottom), (to.top, to.bottom));
    let left = x(rect.left)?;
    let top = y(rect.top)?;
    Some(RECT {
        left,
        top,
        right: x(rect.right)?.max(left.checked_add(1)?),
        bottom: y(rect.bottom)?.max(top.checked_add(1)?),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use windows::Win32::UI::HiDpi::DPI_AWARENESS_CONTEXT_UNAWARE;
    use windows::Win32::UI::WindowsAndMessaging::{
        CreateWindowExW, DestroyWindow, WINDOW_EX_STYLE, WS_CHILD, WS_POPUP,
    };
    use windows_core::w;

    #[test]
    fn rejected_switch_does_not_create_a_dpi_guard() {
        assert!(ThreadDpi::switch(DPI_AWARENESS_CONTEXT::default()).is_err());
    }

    #[test]
    fn caret_outside_the_host_window_still_has_a_position() {
        for awareness in [
            DPI_AWARENESS_CONTEXT_UNAWARE,
            DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
        ] {
            let host = ThreadDpi::switch(awareness).unwrap();
            let hwnd = unsafe {
                CreateWindowExW(
                    WINDOW_EX_STYLE(0),
                    w!("STATIC"),
                    w!(""),
                    WS_POPUP,
                    200,
                    200,
                    300,
                    200,
                    None,
                    None,
                    None,
                    None,
                )
            }
            .unwrap();
            let caret = RECT {
                left: 300,
                top: 390,
                right: 301,
                bottom: 410,
            };
            let converted = physical_rect(hwnd, caret);
            unsafe { DestroyWindow(hwnd) }.unwrap();
            drop(host);
            assert!(converted.is_ok(), "the candidate window would be hidden");
        }
    }

    #[test]
    fn caret_of_an_empty_child_window_uses_the_top_level_window() {
        // Windows Terminal reports a zero-size XAML input window as the owner of its text.
        for awareness in [
            DPI_AWARENESS_CONTEXT_UNAWARE,
            DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
        ] {
            let host = ThreadDpi::switch(awareness).unwrap();
            let window = |style, size: (i32, i32), parent| unsafe {
                CreateWindowExW(
                    WINDOW_EX_STYLE(0),
                    w!("STATIC"),
                    w!(""),
                    style,
                    0,
                    0,
                    size.0,
                    size.1,
                    parent,
                    None,
                    None,
                    None,
                )
                .unwrap()
            };
            let top = window(WS_POPUP, (300, 200), None);
            let input = window(WS_CHILD, (0, 0), Some(top));
            let caret = RECT {
                left: 40,
                top: 60,
                right: 48,
                bottom: 80,
            };
            let expected = physical_rect(top, caret);
            let converted = physical_rect(input, caret);
            unsafe { DestroyWindow(top) }.unwrap();
            drop(host);
            assert_eq!(converted.unwrap(), expected.unwrap());
        }
    }

    #[test]
    fn caret_scales_with_the_host_window_and_is_unchanged_for_aware_hosts() {
        let rect = |left, top, right, bottom| RECT {
            left,
            top,
            right,
            bottom,
        };
        let host = rect(-100, 50, 300, 250);
        // 100% bitmap host on a 200% monitor; the caret hangs below the window.
        let doubled = rect(-200, 100, 600, 500);
        let caret = rect(0, 240, 1, 260);
        assert_eq!(map_rect(caret, host, doubled), Some(rect(0, 480, 2, 520)));
        assert_eq!(map_rect(caret, host, host), Some(caret));
        assert_eq!(map_rect(caret, rect(5, 5, 5, 5), doubled), None);
    }

    #[test]
    fn shrinking_from_150_to_100_preserves_one_pixel_across_monitor_edges() {
        let rect = |left, top, right, bottom| RECT {
            left,
            top,
            right,
            bottom,
        };
        let host = rect(-150, -150, 150, 150);
        let physical = rect(-100, -100, 100, 100);
        for (caret, expected) in [
            (rect(-149, -149, -148, -148), rect(-99, -99, -98, -98)),
            (rect(-1, -1, 1, 1), rect(-1, -1, 1, 1)),
            (rect(151, 151, 152, 152), rect(101, 101, 102, 102)),
            (rect(-152, 149, -151, 152), rect(-101, 99, -100, 101)),
        ] {
            assert_eq!(map_rect(caret, host, physical), Some(expected));
        }
        assert_eq!(map_rect(rect(10, 20, 9, 21), host, physical), None);
    }
}
