use crate::candidate_popup::CandidatePopup;
use crate::com::Object;
use crate::keys::Draft;
use std::cell::{Cell, RefCell};
use windows::Win32::Foundation::{E_INVALIDARG, E_NOTIMPL, HWND, RECT};
use windows::Win32::Graphics::Gdi::{
    GetMonitorInfoW, MonitorFromRect, MONITORINFO, MONITOR_DEFAULTTONULL,
};
use windows::Win32::UI::HiDpi::GetDpiForWindow;
use windows::Win32::UI::TextServices::{
    ITfCandidateListUIElement, ITfCandidateListUIElement_Impl, ITfDocumentMgr, ITfThreadMgr,
    ITfUIElementMgr, ITfUIElement_Impl, TF_CLUIE_COUNT, TF_CLUIE_CURRENTPAGE, TF_CLUIE_DOCUMENTMGR,
    TF_CLUIE_PAGEINDEX, TF_CLUIE_SELECTION, TF_CLUIE_STRING,
};
use windows::Win32::UI::WindowsAndMessaging::{GetAncestor, GetForegroundWindow, GA_ROOT};
use windows_core::{implement, ComObject, Interface, Result, BOOL, BSTR, GUID};

#[implement(ITfCandidateListUIElement)]
struct List {
    document: ITfDocumentMgr,
    draft: RefCell<Draft>,
    allowed: Cell<bool>,
    popup: CandidatePopup,
    _object: Object,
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
            self.popup.hide();
        }
        Ok(())
    }
    fn IsShown(&self) -> Result<BOOL> {
        Ok(self.popup.is_shown().into())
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
        let draft = self.draft.borrow();
        let pages = draft.candidates.len().div_ceil(draft.page_size);
        unsafe {
            count.write(pages as u32);
            for index in 0..pages.min(capacity as usize) {
                indexes.add(index).write((index * draft.page_size) as u32);
            }
        }
        Ok(())
    }
    fn SetPageIndex(&self, _: *const u32, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn GetCurrentPage(&self) -> Result<u32> {
        let draft = self.draft.borrow();
        Ok((draft.page_start() / draft.page_size) as u32)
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
        let popup = CandidatePopup::new(owner)?;
        let list = List {
            document,
            draft: RefCell::new(draft),
            allowed: Cell::new(true),
            popup,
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
        self.list.popup.hide();
    }

    pub fn show(&self, draft: &Draft, bounds: RECT) -> Result<()> {
        let result = self.update_and_present(draft, bounds);
        if result.is_err() {
            self.hide();
        }
        result
    }

    fn update_and_present(&self, draft: &Draft, bounds: RECT) -> Result<()> {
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
        let dpi = unsafe { GetDpiForWindow(self.owner) };
        self.list.popup.present(draft, bounds, info.rcWork, dpi)?;
        #[cfg(feature = "local-diagnostic")]
        if self.list.popup.is_shown() {
            crate::trace("Candidate window shown");
        }
        Ok(())
    }
}

impl Drop for Candidates {
    fn drop(&mut self) {
        self.hide();
        unsafe {
            let _ = self.manager.EndUIElement(self.id);
        }
    }
}
