use crate::com::Object;
use crate::keys::Draft;
use std::cell::{Cell, RefCell};
use windows::Win32::Foundation::{E_INVALIDARG, E_NOTIMPL, HWND, RECT};
use windows::Win32::Graphics::Gdi::{
    GetMonitorInfoW, MonitorFromRect, MONITORINFO, MONITOR_DEFAULTTONULL,
};
use windows::Win32::UI::TextServices::{
    ITfCandidateListUIElement, ITfCandidateListUIElement_Impl, ITfDocumentMgr, ITfThreadMgr,
    ITfUIElementMgr, ITfUIElement_Impl, TF_CLUIE_COUNT, TF_CLUIE_CURRENTPAGE, TF_CLUIE_DOCUMENTMGR,
    TF_CLUIE_PAGEINDEX, TF_CLUIE_SELECTION, TF_CLUIE_STRING,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CreateWindowExW, DestroyWindow, GetAncestor, GetForegroundWindow, SetWindowPos, SetWindowTextW,
    ShowWindow, GA_ROOT, SWP_NOACTIVATE, SWP_SHOWWINDOW, SW_HIDE, WINDOW_STYLE, WS_BORDER,
    WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_POPUP,
};
use windows_core::{implement, w, ComObject, Interface, Result, BOOL, BSTR, GUID, PCWSTR};

// SS_CENTERIMAGE from WinUser.h (static-control style).
const STATIC_CENTER_IMAGE: WINDOW_STYLE = WINDOW_STYLE(0x0200);

pub(crate) fn candidate_line(draft: &Draft) -> String {
    draft
        .candidates
        .iter()
        .enumerate()
        .map(|(index, word)| {
            let mark = if index == draft.highlighted {
                "›"
            } else {
                ""
            };
            format!("{mark}{}. {word}", index + 1)
        })
        .collect::<Vec<_>>()
        .join("     ")
}

#[implement(ITfCandidateListUIElement)]
struct List {
    document: ITfDocumentMgr,
    draft: RefCell<Draft>,
    allowed: Cell<bool>,
    visible: Cell<bool>,
    window: HWND,
    _object: Object,
}

impl Drop for List {
    fn drop(&mut self) {
        let _ = unsafe { DestroyWindow(self.window) };
    }
}

impl ITfUIElement_Impl for List_Impl {
    fn GetDescription(&self) -> Result<BSTR> {
        Ok(BSTR::from("灵犀候选"))
    }
    fn GetGUID(&self) -> Result<GUID> {
        Ok(GUID::from_u128(0x72a3817e_b24e_4b3f_9c88_612c64227acb))
    }
    fn Show(&self, show: BOOL) -> Result<()> {
        self.allowed.set(show.as_bool());
        if !show.as_bool() {
            self.visible.set(false);
            let _ = unsafe { ShowWindow(self.window, SW_HIDE) };
        }
        Ok(())
    }
    fn IsShown(&self) -> Result<BOOL> {
        Ok(self.visible.get().into())
    }
}

impl ITfCandidateListUIElement_Impl for List_Impl {
    fn GetUpdatedFlags(&self) -> Result<u32> {
        Ok(TF_CLUIE_COUNT
            | TF_CLUIE_CURRENTPAGE
            | TF_CLUIE_DOCUMENTMGR
            | TF_CLUIE_PAGEINDEX
            | TF_CLUIE_SELECTION
            | TF_CLUIE_STRING)
    }
    fn GetDocumentMgr(&self) -> Result<ITfDocumentMgr> {
        Ok(self.document.clone())
    }
    fn GetCount(&self) -> Result<u32> {
        Ok(self.draft.borrow().candidates.len() as u32)
    }
    fn GetSelection(&self) -> Result<u32> {
        Ok(self.draft.borrow().highlighted as u32)
    }
    fn GetString(&self, index: u32) -> Result<BSTR> {
        self.draft
            .borrow()
            .candidates
            .get(index as usize)
            .map(|text| BSTR::from(text.as_str()))
            .ok_or_else(|| E_INVALIDARG.into())
    }
    fn GetPageIndex(&self, indexes: *mut u32, capacity: u32, count: *mut u32) -> Result<()> {
        if count.is_null() || (capacity > 0 && indexes.is_null()) {
            return Err(E_INVALIDARG.into());
        }
        unsafe {
            count.write(1);
            if capacity > 0 {
                indexes.write(0);
            }
        }
        Ok(())
    }
    fn SetPageIndex(&self, _: *const u32, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn GetCurrentPage(&self) -> Result<u32> {
        Ok(0)
    }
}

pub(crate) struct Candidates {
    manager: ITfUIElementMgr,
    list: ComObject<List>,
    id: u32,
    owner: HWND,
}

impl Candidates {
    pub fn start(
        manager: &ITfThreadMgr,
        document: ITfDocumentMgr,
        owner: HWND,
        draft: Draft,
    ) -> Result<Self> {
        let manager: ITfUIElementMgr = manager.cast()?;
        let owner = unsafe { GetAncestor(owner, GA_ROOT) };
        if owner.is_invalid() || owner != unsafe { GetForegroundWindow() } {
            return Err(E_INVALIDARG.into());
        }
        let window = unsafe {
            CreateWindowExW(
                WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
                w!("STATIC"),
                w!(""),
                WS_POPUP | WS_BORDER | STATIC_CENTER_IMAGE,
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
        let list = List {
            document,
            draft: RefCell::new(draft),
            allowed: Cell::new(true),
            visible: Cell::new(false),
            window,
            _object: Object::new(),
        }
        .into();
        let list: ComObject<List> = list;
        let interface = list.to_interface::<ITfCandidateListUIElement>();
        let mut allowed = BOOL(1);
        let mut id = 0;
        unsafe { manager.BeginUIElement(&interface, &mut allowed, &mut id)? };
        let result = Self {
            manager,
            list,
            id,
            owner,
        };
        if !allowed.as_bool() {
            return Err(E_NOTIMPL.into());
        }
        Ok(result)
    }

    pub fn hide(&self) {
        self.list.visible.set(false);
        let _ = unsafe { ShowWindow(self.list.window, SW_HIDE) };
    }

    pub fn show(&self, draft: &Draft, bounds: RECT) -> Result<()> {
        if self.owner != unsafe { GetForegroundWindow() } || !self.list.allowed.get() {
            return Err(E_INVALIDARG.into());
        }
        self.list.draft.replace(draft.clone());
        unsafe { self.manager.UpdateUIElement(self.id)? };
        if !self.list.allowed.get() || self.owner != unsafe { GetForegroundWindow() } {
            return Err(E_INVALIDARG.into());
        }
        if draft.candidates.is_empty() {
            self.hide();
            return Ok(());
        }
        if bounds.right < bounds.left || bounds.bottom <= bounds.top {
            return Err(E_INVALIDARG.into());
        }
        let monitor = unsafe { MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL) };
        let mut info = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if monitor.is_invalid() || !unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool() {
            return Err(E_INVALIDARG.into());
        }
        let line = candidate_line(draft);
        let width = (18 * line.chars().count().min(300) as i32 + 16)
            .min(info.rcWork.right.saturating_sub(info.rcWork.left));
        let height = 30;
        if width <= 0 || info.rcWork.bottom.saturating_sub(info.rcWork.top) < height {
            return Err(E_INVALIDARG.into());
        }
        let x = bounds
            .left
            .clamp(info.rcWork.left, info.rcWork.right - width);
        let y = if bounds.bottom > info.rcWork.bottom - height {
            bounds.top.saturating_sub(height)
        } else {
            bounds.bottom
        }
        .clamp(info.rcWork.top, info.rcWork.bottom - height);
        let wide: Vec<_> = line.encode_utf16().chain([0]).collect();
        unsafe {
            SetWindowTextW(self.list.window, PCWSTR(wide.as_ptr()))?;
            SetWindowPos(
                self.list.window,
                None,
                x,
                y,
                width,
                height,
                SWP_NOACTIVATE | SWP_SHOWWINDOW,
            )?;
        }
        self.list.visible.set(true);
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Candidate window shown");
        Ok(())
    }
}

impl Drop for Candidates {
    fn drop(&mut self) {
        self.list.visible.set(false);
        unsafe {
            let _ = ShowWindow(self.list.window, SW_HIDE);
            let _ = self.manager.EndUIElement(self.id);
        }
    }
}
