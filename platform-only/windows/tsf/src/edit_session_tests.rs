use super::edit_session::request_write;
use crate::transaction::{Admission, Completion, Receipt};
use std::{cell::Cell, rc::Rc};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER,
    COINIT_APARTMENTTHREADED,
};
use windows::Win32::UI::TextServices::{
    CLSID_TF_ThreadMgr, ITfContext, ITfDocumentMgr, ITfThreadMgr, TF_POPF_ALL,
};
use windows_core::IUnknown;

pub(crate) fn with_document(run: impl FnOnce(ITfThreadMgr, ITfDocumentMgr, ITfContext, u32)) {
    unsafe {
        CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().unwrap();
        struct Apartment;
        impl Drop for Apartment {
            fn drop(&mut self) {
                unsafe { CoUninitialize() };
            }
        }
        let _apartment = Apartment;
        let manager: ITfThreadMgr =
            CoCreateInstance(&CLSID_TF_ThreadMgr, None::<&IUnknown>, CLSCTX_INPROC_SERVER).unwrap();
        let client = manager.Activate().unwrap();
        let doc = manager.CreateDocumentMgr().unwrap();
        let mut context = None;
        let mut cookie = 0;
        doc.CreateContext(client, 0, None::<&IUnknown>, &mut context, &mut cookie)
            .unwrap();
        let context = context.unwrap();
        doc.Push(&context).unwrap();
        manager.SetFocus(&doc).unwrap();
        run(manager.clone(), doc, context, client);
        manager.Deactivate().unwrap();
    }
}

#[test]
fn real_tsf_calls_the_write_callback_once_and_forwards_if_context_is_detached() {
    with_document(|_, doc, context, client| unsafe {
        let calls = Rc::new(Cell::new(0));
        let count = calls.clone();
        let write_context = context.clone();
        let result = request_write(&context, client, 8, move |cookie, attempt| {
            count.set(count.get() + 1);
            let range = write_context.GetStart(cookie)?;
            if attempt.enter_write(8) != Admission::Write {
                return Err(windows::Win32::Foundation::E_FAIL.into());
            }
            range.SetText(cookie, 0, &[0x4f60, 0x597d])?;
            attempt.record(Receipt::Applied);
            Ok(())
        });
        assert_eq!(result, Completion::Consume);
        assert_eq!(calls.get(), 1);
        doc.Pop(TF_POPF_ALL).unwrap();
        let count = calls.clone();
        let result = request_write(&context, client, 9, move |_, _| {
            count.set(count.get() + 1);
            Ok(())
        });
        assert_eq!(result, Completion::Forward);
        assert_eq!(calls.get(), 1);
    });
}

#[cfg(feature = "local-diagnostic")]
#[test]
fn denied_write_and_failed_session_preserve_their_hresults() {
    use crate::edit_session::trace_write;
    use windows::Win32::Foundation::{E_ACCESSDENIED, E_FAIL, S_OK};
    crate::EVENTS.with_borrow_mut(Vec::clear);
    trace_write(&Ok(S_OK));
    trace_write(&Err(E_ACCESSDENIED.into()));
    trace_write(&Ok(E_FAIL));
    crate::EVENTS.with_borrow(|events| {
        assert_eq!(
            events,
            &[
                "Edit failed reason=request-write hr=80070005",
                "Edit failed reason=request-write hr=80004005",
            ]
        )
    });
}
