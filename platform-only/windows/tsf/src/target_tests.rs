use crate::composition::{selection, set_caret};
use crate::edit_session::request_write;
use crate::edit_session_tests::with_document;
use crate::target::{can_edit, focused};
use windows::Win32::System::Variant::{VARIANT, VT_I4};
use windows::Win32::UI::TextServices::{ITfCompartmentMgr, GUID_COMPARTMENT_KEYBOARD_DISABLED};
use windows_core::Interface;

#[test]
fn focus_is_bound_to_the_document_and_explicit_keyboard_disable_blocks_editing() {
    with_document(|manager, doc, context, client| unsafe {
        assert!(focused(&manager, &context).is_some());
        let other = manager.CreateDocumentMgr().unwrap();
        manager.SetFocus(&other).unwrap();
        assert!(focused(&manager, &context).is_none());
        manager.SetFocus(&doc).unwrap();
        let compartments: ITfCompartmentMgr = context.cast().unwrap();
        let compartment = compartments
            .GetCompartment(&GUID_COMPARTMENT_KEYBOARD_DISABLED)
            .unwrap();
        let mut value = VARIANT::default();
        let data = &mut *value.Anonymous.Anonymous;
        data.vt = VT_I4;
        data.Anonymous.lVal = 1;
        compartment.SetValue(client, &value).unwrap();
        let edit = context.clone();
        let rejected = std::rc::Rc::new(std::cell::Cell::new(false));
        let observed = rejected.clone();
        request_write(&context, client, 1, move |cookie, _| {
            let caret = edit.GetStart(cookie)?;
            set_caret(&edit, cookie, &caret)?;
            observed.set(!can_edit(
                &manager,
                &edit,
                cookie,
                &selection(&edit, cookie)?,
            ));
            Ok(())
        });
        assert!(rejected.get());
    });
}
