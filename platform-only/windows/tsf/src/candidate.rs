use crate::candidate_popup::{CandidatePopup, PopupCommand};
use crate::candidate_view::{CandidateView, Selection};
use crate::com::Object;
use crate::dpi::ThreadDpi;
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
        Ok(self.popup.view().map_or(0, |view| {
            (view.draft.candidates.len()
                + view.supplements.as_ref().map_or(0, |o| o.candidates.len())) as u32
        }))
    }
    fn GetSelection(&self) -> Result<u32> {
        self.popup
            .view()
            .map(|view| view.selected_index() as u32)
            .ok_or_else(|| E_FAIL.into())
    }
    fn GetString(&self, index: u32) -> Result<BSTR> {
        let view = self.popup.view().ok_or(E_INVALIDARG)?;
        let mut index = index as usize;
        if let Some(overlay) = &view.supplements {
            if let Some(offset) = index.checked_sub(view.active_numbers.end) {
                if let Some(candidate) = overlay.candidates.get(offset) {
                    return Ok(BSTR::from(candidate.text.as_str()));
                }
                index -= overlay.candidates.len();
            }
        }
        view.draft
            .candidates
            .get(index)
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
    #[cfg(test)]
    pub test_work_width: Cell<Option<i32>>,
    owner: HWND,
}

fn root_window(owner: HWND) -> Result<HWND> {
    let owner = unsafe { GetAncestor(owner, GA_ROOT) };
    if owner.is_invalid() {
        diagnostic!("Candidates failed reason=root-window", E_INVALIDARG);
        return Err(E_INVALIDARG.into());
    }
    if owner != unsafe { GetForegroundWindow() } {
        diagnostic!("Candidates failed reason=foreground", E_INVALIDARG);
        return Err(E_INVALIDARG.into());
    }
    Ok(owner)
}

#[cfg(all(test, feature = "local-diagnostic"))]
#[test]
fn missing_root_reports_candidate_permission_failure() {
    crate::EVENTS.with_borrow_mut(Vec::clear);
    assert!(root_window(HWND::default()).is_err());
    crate::EVENTS.with_borrow(|events| {
        assert_eq!(
            events,
            &["Candidates failed reason=root-window hr=80070057"]
        )
    });
}

impl Candidates {
    pub fn start(
        manager: &ITfThreadMgr,
        document: ITfDocumentMgr,
        owner: HWND,
        dispatch: impl Fn(PopupCommand) + 'static,
    ) -> Result<Self> {
        let owner = root_window(owner)?;
        Self::begin(manager, document, owner, dispatch)
    }

    fn begin(
        manager: &ITfThreadMgr,
        document: ITfDocumentMgr,
        owner: HWND,
        dispatch: impl Fn(PopupCommand) + 'static,
    ) -> Result<Self> {
        let manager: ITfUIElementMgr =
            diagnosed!("Candidates failed reason=ui-manager", manager.cast())?;
        let popup = diagnosed!(
            "Candidates failed reason=create-window",
            CandidatePopup::new(owner, dispatch)
        )?;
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
        diagnosed!("Candidates failed reason=BeginUIElement", unsafe {
            manager.BeginUIElement(&interface, &mut allowed, &mut id)
        })?;
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!(
            "BeginUIElement pbShow={} allowed={}",
            allowed.as_bool(),
            list.allowed.get()
        ));
        let result = Self {
            manager,
            list,
            id,
            notified_view: Cell::new(None),
            #[cfg(test)]
            test_work_width: Cell::new(None),
            owner,
        };
        if !allowed.as_bool() || !result.list.allowed.get() {
            diagnostic!("Candidates failed reason=self-draw-denied", E_NOTIMPL);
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

    pub(crate) fn window(&self) -> HWND {
        self.list.popup.window()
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
        supplements: &[crate::candidate_view::SupplementCandidate],
        selection: Selection,
        bounds: RECT,
        next_id: impl Fn() -> u64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        let result =
            self.update_and_present(draft, supplements, selection, bounds, next_id, &current);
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
        supplements: &[crate::candidate_view::SupplementCandidate],
        selection: Selection,
        bounds: RECT,
        next_id: impl Fn() -> u64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        if !current() || !self.allowed() {
            diagnostic!("Layout failed reason=stale-or-disallowed", E_INVALIDARG);
            return Err(E_INVALIDARG.into());
        }
        if bounds.right < bounds.left || bounds.bottom <= bounds.top {
            diagnostic!("Layout failed reason=invalid-rect", E_INVALIDARG);
            return Err(E_INVALIDARG.into());
        }
        let awareness = diagnosed!("Layout failed reason=dpi-context", ThreadDpi::per_monitor())?;
        let monitor = unsafe { MonitorFromRect(&bounds, MONITOR_DEFAULTTONULL) };
        let mut info = MONITORINFO {
            cbSize: std::mem::size_of::<MONITORINFO>() as u32,
            ..Default::default()
        };
        if monitor.is_invalid() || !unsafe { GetMonitorInfoW(monitor, &mut info) }.as_bool() {
            diagnostic!("Layout failed reason=monitor", E_INVALIDARG);
            return Err(E_INVALIDARG.into());
        }
        #[cfg(test)]
        if let Some(width) = self.test_work_width.get() {
            info.rcWork.right = info.rcWork.left + width;
        }
        let dpi = unsafe { GetDpiForWindow(self.owner) };
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!("Layout dpi-valid={}", dpi != 0));
        diagnosed!(
            "Layout failed reason=present",
            self.list.popup.present(
                draft,
                supplements,
                selection,
                bounds,
                info.rcWork,
                dpi,
                next_id,
                &current,
            )
        )?;
        drop(awareness);
        if !current() {
            return Err(E_INVALIDARG.into());
        }
        diagnosed!("Layout failed reason=UpdateUIElement", self.notify())?;
        if !current() || !self.allowed() {
            diagnostic!("Layout failed reason=stale-or-disallowed", E_INVALIDARG);
            return Err(E_INVALIDARG.into());
        }
        #[cfg(feature = "local-diagnostic")]
        if self.view().is_some() {
            crate::trace("Candidate window shown");
        } else {
            crate::trace("Layout rejected reason=no-published-view");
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
