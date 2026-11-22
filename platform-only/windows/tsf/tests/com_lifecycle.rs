#![cfg(windows)]

use core::ffi::c_void;
use lingxi_windows_tsf::{DllCanUnloadNow, DllGetClassObject, SERVICE_CLASS};
use windows::Win32::Foundation::{S_FALSE, S_OK};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoUninitialize, IClassFactory, CLSCTX_INPROC_SERVER,
    COINIT_APARTMENTTHREADED,
};
use windows::Win32::UI::TextServices::{
    CLSID_TF_ThreadMgr, ITfTextInputProcessor, ITfTextInputProcessorEx, ITfThreadMgr,
    TF_TMAE_SECUREMODE,
};
use windows_core::{IUnknown, Interface};

#[test]
fn factory_activates_inert_secure_mode_on_a_real_tsf_thread_manager() {
    unsafe {
        CoInitializeEx(None, COINIT_APARTMENTTHREADED).ok().unwrap();
        struct Apartment;
        impl Drop for Apartment {
            fn drop(&mut self) {
                unsafe { CoUninitialize() };
            }
        }
        let _apartment = Apartment;
        let mut factory: *mut c_void = core::ptr::null_mut();
        DllGetClassObject(&SERVICE_CLASS, &IClassFactory::IID, &mut factory)
            .ok()
            .unwrap();
        let factory = IClassFactory::from_raw(factory);
        let processor: ITfTextInputProcessor = factory.CreateInstance(None::<&IUnknown>).unwrap();
        assert_eq!(DllCanUnloadNow(), S_FALSE);
        let manager: ITfThreadMgr =
            CoCreateInstance(&CLSID_TF_ThreadMgr, None::<&IUnknown>, CLSCTX_INPROC_SERVER).unwrap();
        let tid = manager.Activate().unwrap();
        // Activate() supplies the host client ID, not a registered TIP ID. A
        // standalone COM test can verify secure inert activation with this ID;
        // sink registration is exercised by a registered TIP in a host.
        let extended: ITfTextInputProcessorEx = processor.cast().unwrap();
        extended
            .ActivateEx(&manager, tid, TF_TMAE_SECUREMODE)
            .unwrap();
        drop(extended);
        processor.Deactivate().unwrap();
        manager.Deactivate().unwrap();
        drop(processor);
        drop(factory);
        assert_eq!(DllCanUnloadNow(), S_OK);
    }
}
