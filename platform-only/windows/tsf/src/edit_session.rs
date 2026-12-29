use crate::transaction::{Attempt, Completion};
use std::{cell::Cell, rc::Rc};
use windows::Win32::Foundation::{E_UNEXPECTED, S_OK};
use windows::Win32::UI::TextServices::{
    ITfContext, ITfEditSession, ITfEditSession_Impl, TF_ES_READ, TF_ES_READWRITE, TF_ES_SYNC,
};
use windows_core::{implement, Result};

type Callback = Box<dyn FnOnce(u32, &mut Attempt) -> Result<()>>;

struct Request {
    epoch: u64,
    pending: Cell<Option<Callback>>,
    outcome: Cell<Completion>,
}

#[implement(ITfEditSession)]
struct EditSession(Rc<Request>, crate::com::Object);

impl ITfEditSession_Impl for EditSession_Impl {
    fn DoEditSession(&self, cookie: u32) -> Result<()> {
        let Some(callback) = self.0.pending.take() else {
            return Err(E_UNEXPECTED.into());
        };
        let mut attempt = Attempt::new(self.0.epoch);
        let result = callback(cookie, &mut attempt);
        self.0.outcome.set(attempt.finish());
        result
    }
}

#[cfg(feature = "local-diagnostic")]
pub(crate) fn trace_write(result: &Result<windows_core::HRESULT>) {
    let status = result.as_ref().map_or_else(|error| error.code(), |hr| *hr);
    if status != S_OK {
        diagnostic!("Edit failed reason=request-write", status);
    }
}

pub(crate) fn request_write(
    context: &ITfContext,
    client: u32,
    epoch: u64,
    callback: impl FnOnce(u32, &mut Attempt) -> Result<()> + 'static,
) -> Completion {
    let request = Rc::new(Request {
        epoch,
        pending: Cell::new(Some(Box::new(callback))),
        outcome: Cell::new(Completion::Forward),
    });
    let session: ITfEditSession = EditSession(request.clone(), crate::com::Object::new()).into();
    let session_result =
        unsafe { context.RequestEditSession(client, &session, TF_ES_SYNC | TF_ES_READWRITE) };
    #[cfg(feature = "local-diagnostic")]
    trace_write(&session_result);
    // A retained or repeated callback must never cause a later write.
    request.pending.take();
    match request.outcome.replace(Completion::Forward) {
        Completion::Consume if !matches!(session_result, Ok(hr) if hr == S_OK) => {
            Completion::ConsumeAndInvalidate
        }
        outcome => outcome,
    }
}

#[implement(ITfEditSession)]
struct ReadSession(Cell<Option<ReadCallback>>, crate::com::Object);

type ReadCallback = Box<dyn FnOnce(u32) -> Result<()>>;

impl ITfEditSession_Impl for ReadSession_Impl {
    fn DoEditSession(&self, cookie: u32) -> Result<()> {
        self.0.take().ok_or(E_UNEXPECTED)?(cookie)
    }
}

pub(crate) fn request_layout_read(
    context: &ITfContext,
    client: u32,
    callback: impl FnOnce(u32) -> Result<()> + 'static,
) {
    let session: ITfEditSession = ReadSession(
        Cell::new(Some(Box::new(callback))),
        crate::com::Object::new(),
    )
    .into();
    // May be deferred by the host; the callback only refreshes matching UI.
    let _result = diagnosed!("Layout failed reason=request-read", unsafe {
        context.RequestEditSession(client, &session, TF_ES_READ)
    });
    #[cfg(feature = "local-diagnostic")]
    if let Ok(status) = _result {
        diagnostic!("Layout request-read", status);
    }
}
