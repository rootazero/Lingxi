use crate::field::{admits_offline, EditTarget, Scope};
use windows::Win32::Foundation::{E_FAIL, S_FALSE};
use windows::Win32::System::Com::CoTaskMemFree;
use windows::Win32::System::Variant::{VariantClear, VARIANT, VT_EMPTY, VT_I4, VT_UNKNOWN};
use windows::Win32::UI::Input::KeyboardAndMouse::GetFocus;
use windows::Win32::UI::TextServices::{
    ITfCompartmentMgr, ITfContext, ITfDocumentMgr, ITfInputScope, ITfRange, ITfReadOnlyProperty,
    ITfThreadMgr, ITfThreadMgrEx, InputScope, GUID_COMPARTMENT_EMPTYCONTEXT,
    GUID_COMPARTMENT_KEYBOARD_DISABLED, GUID_PROP_INPUTSCOPE, TF_SD_LOADING, TF_SD_READONLY,
    TF_TMAE_SECUREMODE,
};
use windows::Win32::UI::WindowsAndMessaging::{
    GetClassNameW, GetWindowLongW, ES_PASSWORD, GWL_STYLE,
};
use windows_core::{Interface, Result, GUID};

pub(crate) fn focused(manager: &ITfThreadMgr, context: &ITfContext) -> Option<ITfDocumentMgr> {
    let document = diagnosed!("Focus failed reason=document", unsafe {
        manager.GetFocus()
    })
    .ok()?;
    let top = diagnosed!("Focus failed reason=context", unsafe { document.GetTop() }).ok()?;
    if top != *context {
        diagnostic!("Focus rejected reason=context-mismatch");
        return None;
    }
    Some(document)
}

pub(crate) fn can_edit(
    manager: &ITfThreadMgr,
    context: &ITfContext,
    cookie: u32,
    range: &ITfRange,
) -> bool {
    let Ok(extended) = diagnosed!(
        "Writable failed reason=thread-manager",
        manager.cast::<ITfThreadMgrEx>()
    ) else {
        return false;
    };
    let secure = diagnosed!("Writable failed reason=active-flags", unsafe {
        extended.GetActiveFlags()
    })
    .map_or(true, |flags| flags & TF_TMAE_SECUREMODE != 0);
    if secure || focused(manager, context).is_none() {
        diagnostic!("Writable rejected reason=secure-or-unfocused");
        return false;
    }
    let disabled = compartment(context, &GUID_COMPARTMENT_KEYBOARD_DISABLED);
    let empty = compartment(context, &GUID_COMPARTMENT_EMPTYCONTEXT);
    let writable = diagnosed!("Writable failed reason=status", unsafe {
        context.GetStatus()
    })
    .ok()
    .map(|status| status.dwDynamicFlags & (TF_SD_READONLY | TF_SD_LOADING) == 0);
    let collapsed = diagnosed!("Writable failed reason=selection", unsafe {
        range.IsEmpty(cookie)
    })
    .ok()
    .map(|value| value.as_bool());
    #[cfg(feature = "local-diagnostic")]
    crate::trace(&format!(
        "Flags disabled={disabled:?} empty={empty:?} writable={writable:?} collapsed={collapsed:?}"
    ));
    if disabled != Some(false)
        || empty != Some(false)
        || writable != Some(true)
        || collapsed != Some(true)
    {
        diagnostic!("Writable rejected reason=compartment-status-or-selection");
        return false;
    }
    let scopes = diagnosed!(
        "Writable failed reason=input-scope",
        input_scopes(context, cookie, range)
    );
    let accepted = admits_offline(EditTarget {
        current_context: focused(manager, context).is_some(),
        secure_activation: secure,
        keyboard_disabled: disabled,
        empty_context: empty,
        writable,
        collapsed_selection: collapsed,
        scopes: match &scopes {
            Ok(Some(values)) => Scope::Reported(values),
            Ok(None) => Scope::Absent,
            Err(_) => Scope::Failed,
        },
    });
    if !accepted {
        diagnostic!("Writable rejected reason=scope-or-focus");
    }
    accepted
}

struct Value(VARIANT);
impl Drop for Value {
    fn drop(&mut self) {
        let _ = unsafe { VariantClear(&mut self.0) };
    }
}

fn compartment(context: &ITfContext, id: &GUID) -> Option<bool> {
    let manager: ITfCompartmentMgr =
        diagnosed!("Writable failed reason=compartment-manager", context.cast()).ok()?;
    let value = Value(
        diagnosed!("Writable failed reason=compartment", unsafe {
            manager.GetCompartment(id).and_then(|item| item.GetValue())
        })
        .ok()?,
    );
    let data = unsafe { &*value.0.Anonymous.Anonymous };
    match data.vt {
        VT_I4 => Some(unsafe { data.Anonymous.lVal } != 0),
        // An unset flag is distinct from a failed query. It does not waive
        // the current-document, selection, and writable edit-session checks.
        VT_EMPTY => Some(false),
        _ => None,
    }
}

fn ordinary_native_edit(context: &ITfContext) -> bool {
    let Ok(hwnd) = (unsafe { context.GetActiveView().and_then(|view| view.GetWnd()) }) else {
        return false;
    };
    if hwnd.is_invalid() || hwnd != unsafe { GetFocus() } {
        return false;
    }
    let mut name = [0u16; 32];
    let len = unsafe { GetClassNameW(hwnd, &mut name) };
    let class = "RichEditD2DPT".encode_utf16();
    let style = unsafe { GetWindowLongW(hwnd, GWL_STYLE) };
    len > 0
        && name[..len as usize].iter().copied().eq(class)
        && style != 0
        && style & ES_PASSWORD == 0
}

fn input_scopes(context: &ITfContext, cookie: u32, range: &ITfRange) -> Result<Option<Vec<i32>>> {
    // The generated wrapper cannot represent S_FALSE with its null out pointer.
    // Preserve that documented no-property result separately from query failure.
    let mut out = std::ptr::null_mut();
    let status = unsafe {
        (Interface::vtable(context).GetAppProperty)(
            context.as_raw(),
            &GUID_PROP_INPUTSCOPE,
            &mut out,
        )
    };
    let property = (!out.is_null()).then(|| unsafe { ITfReadOnlyProperty::from_raw(out) });
    #[cfg(feature = "local-diagnostic")]
    crate::trace(&format!(
        "GetAppProperty {:08x} has={}",
        status.0,
        property.is_some()
    ));
    if status == S_FALSE && property.is_none() {
        return Ok(None);
    }
    status.ok()?;
    let property = property.ok_or(E_FAIL)?;
    let mut variant = Value(VARIANT::default());
    let status = unsafe {
        (Interface::vtable(&property).GetValue)(
            property.as_raw(),
            cookie,
            range.as_raw(),
            &mut variant.0,
        )
    };
    #[cfg(feature = "local-diagnostic")]
    crate::trace(&format!("Scope GetValue {:08x} vt={}", status.0, unsafe {
        variant.0.Anonymous.Anonymous.vt.0
    }));
    let value = unsafe { &*variant.0.Anonymous.Anonymous };
    // Notepad's ordinary native editor returns E_FAIL / VT_EMPTY. Only
    // recover when the exact native edit HWND supports a non-password check.
    if status == E_FAIL && value.vt == VT_EMPTY && ordinary_native_edit(context) {
        return Ok(None);
    }
    status.ok()?;
    match value.vt {
        VT_EMPTY => Ok(None),
        VT_UNKNOWN => {
            let unknown = unsafe { &*value.Anonymous.punkVal };
            let scope: ITfInputScope = unknown.as_ref().ok_or(E_FAIL)?.cast()?;
            let mut data: *mut InputScope = std::ptr::null_mut();
            let mut count = 0;
            let result = unsafe { scope.GetInputScopes(&mut data, &mut count) };
            let scopes = if result.is_ok() && !data.is_null() && (1..=64).contains(&count) {
                Some(
                    unsafe { std::slice::from_raw_parts(data, count as usize) }
                        .iter()
                        .map(|value| value.0)
                        .collect(),
                )
            } else {
                None
            };
            if !data.is_null() {
                unsafe { CoTaskMemFree(Some(data.cast())) }
            };
            result?;
            scopes.map(Some).ok_or_else(|| E_FAIL.into())
        }
        _ => Err(E_FAIL.into()),
    }
}
