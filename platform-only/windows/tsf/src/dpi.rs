//! The popup draws in physical pixels whatever the host's DPI awareness is.
use windows::Win32::Foundation::{E_FAIL, HWND, POINT, RECT};
use windows::Win32::UI::HiDpi::{
    GetWindowDpiAwarenessContext, LogicalToPhysicalPointForPerMonitorDPI,
    SetThreadDpiAwarenessContext, DPI_AWARENESS_CONTEXT,
    DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2,
};
use windows_core::Result;

/// Restores the host thread's awareness on drop. Never hold it across a call into the host.
pub(crate) struct ThreadDpi(DPI_AWARENESS_CONTEXT);

impl ThreadDpi {
    pub(crate) fn per_monitor() -> Self {
        Self(unsafe { SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2) })
    }

    /// For calls back into the host from the popup's own window procedure.
    pub(crate) fn of_window(hwnd: HWND) -> Self {
        Self(unsafe { SetThreadDpiAwarenessContext(GetWindowDpiAwarenessContext(hwnd)) })
    }
}

impl Drop for ThreadDpi {
    fn drop(&mut self) {
        // A null context means the switch was rejected and nothing changed.
        if !self.0 .0.is_null() {
            unsafe { SetThreadDpiAwarenessContext(self.0) };
        }
    }
}

/// Converts a rectangle reported by the host of `hwnd` into physical screen pixels.
pub(crate) fn physical_rect(hwnd: HWND, rect: RECT) -> Result<RECT> {
    let point = |x, y| {
        let mut point = POINT { x, y };
        unsafe { LogicalToPhysicalPointForPerMonitorDPI(Some(hwnd), &mut point) }
            .as_bool()
            .then_some(point)
            .ok_or(E_FAIL)
    };
    let start = point(rect.left, rect.top)?;
    let end = point(rect.right, rect.bottom)?;
    Ok(RECT {
        left: start.x,
        top: start.y,
        right: end.x,
        bottom: end.y,
    })
}
