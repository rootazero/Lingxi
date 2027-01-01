use crate::language_bar::{Installed, Mode};
use crate::runtime::{decode, Runtime};
use core::cell::{Cell, RefCell};
use core::ffi::c_void;
use core::ptr;
use core::sync::atomic::{AtomicUsize, Ordering};
use std::rc::{Rc, Weak};
use windows::Win32::Foundation::{
    CLASS_E_CLASSNOTAVAILABLE, CLASS_E_NOAGGREGATION, E_INVALIDARG, E_POINTER, E_UNEXPECTED,
    LPARAM, S_FALSE, S_OK, WPARAM,
};
use windows::Win32::System::Com::{IClassFactory, IClassFactory_Impl};
use windows::Win32::UI::TextServices::{
    ITfContext, ITfDocumentMgr, ITfKeyEventSink, ITfKeyEventSink_Impl, ITfKeystrokeMgr, ITfSource,
    ITfTextInputProcessorEx, ITfTextInputProcessorEx_Impl, ITfTextInputProcessor_Impl,
    ITfThreadMgr, ITfThreadMgrEventSink, ITfThreadMgrEventSink_Impl, TF_TMAE_COMLESS,
    TF_TMAE_SECUREMODE,
};
use windows_core::{
    implement, IUnknown, IUnknownImpl, Interface, Ref, Result, BOOL, GUID, HRESULT,
};

const TF_CLIENTID_NULL: u32 = 0;
pub const SERVICE_CLASS: GUID = GUID::from_u128(0xe5e8dd65_01dd_4282_8054_986a076cdda8);
static OBJECTS: AtomicUsize = AtomicUsize::new(0);
static LOCKS: AtomicUsize = AtomicUsize::new(0);

pub(crate) struct Object;
impl Object {
    pub(crate) fn new() -> Self {
        OBJECTS.fetch_add(1, Ordering::SeqCst);
        Self
    }
}
impl Drop for Object {
    fn drop(&mut self) {
        OBJECTS.fetch_sub(1, Ordering::SeqCst);
    }
}

#[implement(ITfTextInputProcessorEx, ITfKeyEventSink, ITfThreadMgrEventSink)]
struct Processor {
    active: Cell<bool>,
    runtime: RefCell<Option<Rc<Runtime>>>,
    sinks: RefCell<Option<Sinks>>,
    button: RefCell<Option<Installed>>,
    foreground: Cell<bool>,
    _object: Object,
}

struct Sinks {
    keys: ITfKeystrokeMgr,
    source: ITfSource,
    client: u32,
    cookie: u32,
}

impl Drop for Sinks {
    fn drop(&mut self) {
        unsafe {
            let _ = self.keys.UnadviseKeyEventSink(self.client);
            let _ = self.source.UnadviseSink(self.cookie);
        }
    }
}

impl ITfTextInputProcessor_Impl for Processor_Impl {
    fn Activate(&self, manager: Ref<ITfThreadMgr>, client: u32) -> Result<()> {
        self.ActivateEx(manager, client, 0)
    }

    fn Deactivate(&self) -> Result<()> {
        let button = self.button.replace(None);
        if let Some(button) = &button {
            button.invalidate();
        }
        self.active.set(false);
        self.foreground.set(false);
        if let Some(runtime) = self.runtime.replace(None) {
            runtime.stop();
        }
        drop(self.sinks.replace(None));
        drop(button);
        Ok(())
    }
}

impl ITfTextInputProcessorEx_Impl for Processor_Impl {
    fn ActivateEx(&self, manager: Ref<ITfThreadMgr>, client: u32, flags: u32) -> Result<()> {
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!("Activate flags={flags:x}"));
        let Some(manager) = manager.as_ref() else {
            diagnostic!("Activate failed reason=manager", E_INVALIDARG);
            return Err(E_INVALIDARG.into());
        };
        if client == TF_CLIENTID_NULL {
            diagnostic!("Activate failed reason=client", E_INVALIDARG);
            return Err(E_INVALIDARG.into());
        }
        if self.active.get() {
            diagnostic!("Activate failed reason=already-active", E_UNEXPECTED);
            return Err(E_UNEXPECTED.into());
        }
        if flags & (TF_TMAE_SECUREMODE | TF_TMAE_COMLESS) != 0 {
            diagnostic!("Sinks skipped reason=secure-or-comless");
            self.active.set(true);
            return Ok(());
        }
        let mode = Rc::new(Mode::default());
        let runtime = Runtime::load(manager.clone(), client, mode.clone());
        // Optional: typing must work without it, and without a dictionary it still opens settings.
        let target = runtime.as_ref().map_or_else(Weak::new, Rc::downgrade);
        let button = diagnosed!(
            "Mode button failed reason=add-item",
            Installed::new(manager, mode.clone(), target)
        )
        .ok();
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!("Mode button installed={}", button.is_some()));
        let Some(runtime) = runtime else {
            #[cfg(feature = "local-diagnostic")]
            crate::trace("Sinks skipped reason=runtime-unavailable");
            mode.activate();
            self.button.replace(button);
            self.active.set(true);
            return Ok(());
        };
        let keys: ITfKeystrokeMgr = diagnosed!("Sinks failed reason=key-manager", manager.cast())?;
        let source: ITfSource = diagnosed!("Sinks failed reason=thread-source", manager.cast())?;
        let key_sink = self.to_interface::<ITfKeyEventSink>();
        let thread_sink = self.to_interface::<ITfThreadMgrEventSink>();
        let cookie = diagnosed!("Sinks failed reason=advise-thread", unsafe {
            source.AdviseSink(&ITfThreadMgrEventSink::IID, &thread_sink)
        })?;
        if let Err(error) = unsafe { keys.AdviseKeyEventSink(client, &key_sink, true) } {
            diagnostic!("Sinks failed reason=advise-key", error.code());
            let _ = unsafe { source.UnadviseSink(cookie) };
            return Err(error);
        }
        #[cfg(feature = "local-diagnostic")]
        crate::trace("Sinks advised");
        self.runtime.replace(Some(runtime));
        self.button.replace(button);
        self.sinks.replace(Some(Sinks {
            keys,
            source,
            client,
            cookie,
        }));
        self.active.set(true);
        self.foreground.set(true);
        mode.activate();
        Ok(())
    }
}

impl Processor_Impl {
    fn invalidate(&self) {
        let runtime = self.runtime.borrow().clone();
        if let Some(runtime) = runtime {
            runtime.invalidate();
        }
    }
}

impl ITfKeyEventSink_Impl for Processor_Impl {
    fn OnSetFocus(&self, foreground: BOOL) -> Result<()> {
        self.foreground.set(foreground.as_bool());
        if !foreground.as_bool() {
            self.invalidate();
        }
        Ok(())
    }

    fn OnTestKeyDown(&self, context: Ref<ITfContext>, key: WPARAM, flags: LPARAM) -> Result<BOOL> {
        let runtime = self.runtime.borrow().clone();
        if self.foreground.get() {
            if let Some((runtime, context)) = runtime.as_ref().zip(context.as_ref()) {
                runtime.observe_key_down(context, key, flags.0);
            }
        }
        let accepted = self.foreground.get()
            && context
                .as_ref()
                .zip(decode(key))
                .zip(runtime)
                .is_some_and(|((context, key), runtime)| runtime.test(context, key));
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!(
            "OnTestKeyDown foreground={} context={} accepted={accepted}",
            self.foreground.get(),
            context.as_ref().is_some()
        ));
        Ok(accepted.into())
    }

    fn OnKeyDown(&self, context: Ref<ITfContext>, key: WPARAM, _: LPARAM) -> Result<BOOL> {
        #[cfg(feature = "local-diagnostic")]
        crate::trace("OnKeyDown");
        let runtime = self.runtime.borrow().clone();
        if self.foreground.get() {
            if let Some(((context, key), runtime)) = context.as_ref().zip(decode(key)).zip(runtime)
            {
                return Ok(runtime.key(context, key).into());
            }
            diagnostic!("OnKeyDown rejected reason=context-runtime-or-decode");
            self.invalidate();
        } else {
            diagnostic!("OnKeyDown rejected reason=foreground");
        }
        Ok(false.into())
    }

    fn OnTestKeyUp(&self, context: Ref<ITfContext>, key: WPARAM, _: LPARAM) -> Result<BOOL> {
        let runtime = self.runtime.borrow().clone();
        Ok((self.foreground.get()
            && runtime
                .as_ref()
                .zip(context.as_ref())
                .is_some_and(|(runtime, context)| runtime.tests_switch_release(context, key)))
        .into())
    }
    fn OnKeyUp(&self, context: Ref<ITfContext>, key: WPARAM, _: LPARAM) -> Result<BOOL> {
        let runtime = self.runtime.borrow().clone();
        if self.foreground.get() {
            if let Some((runtime, context)) = runtime.as_ref().zip(context.as_ref()) {
                return Ok(runtime.switch_release(context, key).into());
            }
        }
        Ok(false.into())
    }
    fn OnPreservedKey(&self, _: Ref<ITfContext>, _: *const GUID) -> Result<BOOL> {
        Ok(false.into())
    }
}

impl ITfThreadMgrEventSink_Impl for Processor_Impl {
    fn OnInitDocumentMgr(&self, _: Ref<ITfDocumentMgr>) -> Result<()> {
        Ok(())
    }
    fn OnUninitDocumentMgr(&self, _: Ref<ITfDocumentMgr>) -> Result<()> {
        self.invalidate();
        Ok(())
    }
    fn OnSetFocus(&self, focus: Ref<ITfDocumentMgr>, previous: Ref<ITfDocumentMgr>) -> Result<()> {
        if focus.as_ref() != previous.as_ref() {
            self.invalidate();
        }
        Ok(())
    }
    fn OnPushContext(&self, _: Ref<ITfContext>) -> Result<()> {
        self.invalidate();
        Ok(())
    }
    fn OnPopContext(&self, _: Ref<ITfContext>) -> Result<()> {
        self.invalidate();
        Ok(())
    }
}

#[implement(IClassFactory)]
struct Factory {
    _object: Object,
}

impl IClassFactory_Impl for Factory_Impl {
    fn CreateInstance(
        &self,
        outer: Ref<IUnknown>,
        iid: *const GUID,
        result: *mut *mut c_void,
    ) -> Result<()> {
        if result.is_null() {
            return Err(E_POINTER.into());
        }
        unsafe { result.write(ptr::null_mut()) };
        if iid.is_null() {
            return Err(E_POINTER.into());
        }
        if !outer.is_null() {
            return Err(CLASS_E_NOAGGREGATION.into());
        }
        let processor: ITfTextInputProcessorEx = Processor {
            active: Cell::new(false),
            runtime: RefCell::new(None),
            sinks: RefCell::new(None),
            button: RefCell::new(None),
            foreground: Cell::new(false),
            _object: Object::new(),
        }
        .into();
        unsafe { processor.query(iid, result).ok() }
    }

    fn LockServer(&self, lock: BOOL) -> Result<()> {
        if lock.as_bool() {
            LOCKS.fetch_add(1, Ordering::SeqCst);
            return Ok(());
        }
        LOCKS
            .try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1))
            .map(|_| ())
            .map_err(|_| E_UNEXPECTED.into())
    }
}

/// # Safety
/// Called through the COM DLL ABI. Non-null pointers must refer to readable GUIDs
/// and a writable pointer slot for the duration of the call.
#[no_mangle]
#[allow(non_snake_case)]
pub unsafe extern "system" fn DllGetClassObject(
    class: *const GUID,
    iid: *const GUID,
    result: *mut *mut c_void,
) -> HRESULT {
    if result.is_null() {
        return E_POINTER;
    }
    unsafe { result.write(ptr::null_mut()) };
    if class.is_null() || iid.is_null() {
        return E_POINTER;
    }
    if unsafe { *class } != SERVICE_CLASS {
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    let factory: IClassFactory = Factory {
        _object: Object::new(),
    }
    .into();
    unsafe { factory.query(iid, result) }
}

#[no_mangle]
#[allow(non_snake_case)]
pub extern "system" fn DllCanUnloadNow() -> HRESULT {
    if OBJECTS.load(Ordering::SeqCst) == 0 && LOCKS.load(Ordering::SeqCst) == 0 {
        S_OK
    } else {
        S_FALSE
    }
}

#[cfg(all(test, feature = "local-diagnostic"))]
#[test]
fn activation_and_key_rejections_report_only_the_stage_and_reason() {
    let processor: ITfTextInputProcessorEx = Processor {
        active: Cell::new(false),
        runtime: RefCell::new(None),
        sinks: RefCell::new(None),
        button: RefCell::new(None),
        foreground: Cell::new(false),
        _object: Object::new(),
    }
    .into();
    let keys: ITfKeyEventSink = processor.cast().unwrap();
    crate::EVENTS.with_borrow_mut(Vec::clear);
    unsafe {
        assert!(processor.ActivateEx(None::<&ITfThreadMgr>, 1, 0).is_err());
        for input in [WPARAM(0x41), WPARAM(0x42)] {
            assert!(!keys
                .OnKeyDown(None::<&ITfContext>, input, LPARAM(0))
                .unwrap()
                .as_bool());
        }
    }
    crate::EVENTS.with_borrow(|events| {
        assert_eq!(
            events,
            &[
                "Activate flags=0",
                "Activate failed reason=manager hr=80070057",
                "OnKeyDown",
                "OnKeyDown rejected reason=foreground",
                "OnKeyDown",
                "OnKeyDown rejected reason=foreground"
            ]
        );
    });
}

// The unregistered test process has a TSF host client ID, not an installed TIP ID.
#[cfg(test)]
pub(crate) fn candidate_test_sink(runtime: Rc<Runtime>) -> ITfKeyEventSink {
    Processor {
        active: Cell::new(true),
        runtime: RefCell::new(Some(runtime)),
        sinks: RefCell::new(None),
        button: RefCell::new(None),
        foreground: Cell::new(false),
        _object: Object::new(),
    }
    .into()
}
