use crate::candidate_popup::{CandidatePopup, PopupCommand};
use crate::candidate_view::{CandidateView, Selection};
use crate::com::Object;
use crate::dpi::{physical_rect, ThreadDpi};
use crate::keys::Draft;
use std::{cell::Cell, rc::Rc};
use windows::Win32::Foundation::{E_FAIL, E_INVALIDARG, E_NOTIMPL, HWND, RECT};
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
        Ok(self.popup.view().is_some().into())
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
        Ok(self
            .popup
            .view()
            .map_or(0, |view| view.draft.candidates.len() as u32))
    }
    fn GetSelection(&self) -> Result<u32> {
        self.popup
            .view()
            .map(|view| view.selection.index as u32)
            .ok_or_else(|| E_FAIL.into())
    }
    fn GetString(&self, index: u32) -> Result<BSTR> {
        self.popup
            .view()
            .ok_or(E_INVALIDARG)?
            .draft
            .candidates
            .get(index as usize)
            .map(|text| BSTR::from(text.as_str()))
            .ok_or_else(|| E_INVALIDARG.into())
    }
    fn GetPageIndex(&self, indexes: *mut u32, capacity: u32, count: *mut u32) -> Result<()> {
        if count.is_null() || (capacity > 0 && indexes.is_null()) {
            return Err(E_INVALIDARG.into());
        }
        let starts = self
            .popup
            .view()
            .map_or_else(Vec::new, |view| view.page_starts());
        unsafe {
            count.write(starts.len() as u32);
            for (index, start) in starts.into_iter().take(capacity as usize).enumerate() {
                indexes.add(index).write(start);
            }
        }
        Ok(())
    }
    fn SetPageIndex(&self, _: *const u32, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn GetCurrentPage(&self) -> Result<u32> {
        self.popup
            .view()
            .map(|view| view.current_page as u32)
            .ok_or_else(|| E_FAIL.into())
    }
}

pub(crate) struct Candidates {
    manager: ITfUIElementMgr,
    list: ComObject<List>,
    id: u32,
    notified_view: Cell<Option<u64>>,
    owner: HWND,
}

impl Candidates {
    pub fn start(
        manager: &ITfThreadMgr,
        document: ITfDocumentMgr,
        owner: HWND,
        dispatch: impl Fn(PopupCommand) + 'static,
    ) -> Result<Self> {
        let owner = unsafe { GetAncestor(owner, GA_ROOT) };
        if owner.is_invalid() || owner != unsafe { GetForegroundWindow() } {
            return Err(E_INVALIDARG.into());
        }
        Self::begin(manager, document, owner, dispatch)
    }

    fn begin(
        manager: &ITfThreadMgr,
        document: ITfDocumentMgr,
        owner: HWND,
        dispatch: impl Fn(PopupCommand) + 'static,
    ) -> Result<Self> {
        let manager: ITfUIElementMgr = manager.cast()?;
        let popup = CandidatePopup::new(owner, dispatch)?;
        let list = List {
            document,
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
            notified_view: Cell::new(None),
            owner,
        };
        if !allowed.as_bool() || !result.list.allowed.get() {
            return Err(E_NOTIMPL.into());
        }
        Ok(result)
    }

    pub fn hide(&self) {
        self.list.popup.hide();
    }

    pub fn allowed(&self) -> bool {
        self.list.allowed.get() && self.owner == unsafe { GetForegroundWindow() }
    }

    pub fn revoke_layout(&self) {
        self.list.popup.revoke_layout();
    }

    pub fn queue_reflow(&self) {
        self.list.popup.queue_reflow();
    }

    #[cfg(test)]
    pub(crate) fn begin_for_test(
        manager: &ITfThreadMgr,
        document: ITfDocumentMgr,
        owner: HWND,
    ) -> Result<Self> {
        Self::begin(manager, document, owner, |_| {})
    }

    #[cfg(test)]
    pub(crate) fn set_test_view(&self, view: Rc<CandidateView>) {
        self.list.popup.set_test_view(view);
    }

    pub fn view(&self) -> Option<Rc<CandidateView>> {
        self.list.popup.view()
    }

    pub fn show(
        &self,
        draft: &Rc<Draft>,
        selection: Selection,
        bounds: RECT,
        next_id: impl Fn() -> u64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        let result = self.update_and_present(draft, selection, bounds, next_id, &current);
        if result.is_err() && current() {
            self.unavailable();
        }
        result
    }

    pub fn unavailable(&self) {
        self.hide();
        let _ = self.notify();
    }

    fn notify(&self) -> Result<()> {
        let view = self.view().map(|view| view.view_id);
        if self.notified_view.replace(view) != view {
            unsafe { self.manager.UpdateUIElement(self.id)? };
        }
        Ok(())
    }

    fn update_and_present(
        &self,
        draft: &Rc<Draft>,
        selection: Selection,
        bounds: RECT,
        next_id: impl Fn() -> u64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        if !current() || !self.allowed() {
            return Err(E_INVALIDARG.into());
        }
        if bounds.right < bounds.left || bounds.bottom <= bounds.top {
            return Err(E_INVALIDARG.into());
        }
        let bounds = physical_rect(self.owner, bounds)?;
        let awareness = ThreadDpi::per_monitor();
        let monitor = unsafe { MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL) };
        let mut info = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if monitor.is_invalid() || !unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool() {
            return Err(E_INVALIDARG.into());
        }
        let dpi = unsafe { GetDpiForWindow(self.owner) };
        self.list.popup.present(
            draft,
            &[],
            selection,
            bounds,
            info.rcWork,
            dpi,
            next_id,
            &current,
        )?;
        drop(awareness);
        if !current() {
            return Err(E_INVALIDARG.into());
        }
        self.notify()?;
        if !current() || !self.allowed() {
            return Err(E_INVALIDARG.into());
        }
        #[cfg(feature = "local-diagnostic")]
        if self.view().is_some() {
            crate::trace("Candidate window shown");
        }
        Ok(())
    }
}

impl Drop for Candidates {
    fn drop(&mut self) {
        self.list.popup.close();
        unsafe {
            let _ = self.manager.EndUIElement(self.id);
        }
    }
}

#[cfg(test)]
#[path = "candidate_tests.rs"]
mod tests;
