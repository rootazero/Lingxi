use crate::field::{admits_offline, EditTarget, Scope};

const WRITABLE: EditTarget<'static> = EditTarget {
    current_context: true,
    secure_activation: false,
    keyboard_disabled: Some(false),
    empty_context: Some(false),
    writable: Some(true),
    collapsed_selection: Some(true),
    scopes: Scope::Absent,
};

#[test]
fn confirmed_writable_without_semantic_label_admits_offline_only() {
    assert!(admits_offline(WRITABLE));
    assert!(admits_offline(EditTarget {
        scopes: Scope::Reported(&[0]),
        ..WRITABLE
    }));
}

#[test]
fn explicit_private_and_special_purpose_fields_bypass_even_with_default_scope() {
    for scope in [29, 30, 31, 32, 61, 62, 63, 64, 65, i32::MAX] {
        assert!(!admits_offline(EditTarget {
            scopes: Scope::Reported(&[0, scope]),
            ..WRITABLE
        }));
    }
}

#[test]
fn stale_secure_disabled_empty_readonly_noncollapsed_and_failed_checks_bypass() {
    for target in [
        EditTarget {
            current_context: false,
            ..WRITABLE
        },
        EditTarget {
            secure_activation: true,
            ..WRITABLE
        },
        EditTarget {
            keyboard_disabled: Some(true),
            ..WRITABLE
        },
        EditTarget {
            keyboard_disabled: None,
            ..WRITABLE
        },
        EditTarget {
            empty_context: Some(true),
            ..WRITABLE
        },
        EditTarget {
            empty_context: None,
            ..WRITABLE
        },
        EditTarget {
            writable: Some(false),
            ..WRITABLE
        },
        EditTarget {
            writable: None,
            ..WRITABLE
        },
        EditTarget {
            collapsed_selection: Some(false),
            ..WRITABLE
        },
        EditTarget {
            collapsed_selection: None,
            ..WRITABLE
        },
        EditTarget {
            scopes: Scope::Failed,
            ..WRITABLE
        },
    ] {
        assert!(!admits_offline(target));
    }
}

#[test]
fn full_composition_must_fit_the_declared_field() {
    use crate::{
        edit_session::request_write, edit_session_tests::with_document, field::covers_composition,
    };
    use std::{cell::Cell, rc::Rc};
    with_document(|_, _, context, client| {
        let ran = Rc::new(Cell::new(false));
        let result = ran.clone();
        let edit = context.clone();
        request_write(&context, client, 0, move |cookie, _| unsafe {
            let source = edit.GetStart(cookie)?;
            source.SetText(cookie, 0, &[88, 110, 105, 89])?;
            let composition = edit.GetStart(cookie)?;
            let mut moved = 0;
            composition.ShiftEnd(cookie, 3, &mut moved, std::ptr::null())?;
            composition.ShiftStart(cookie, 1, &mut moved, std::ptr::null())?;
            assert!(covers_composition(&edit, cookie, &composition, &(1..3))?);
            for span in [0..2, 2..4, 1..1, 0..5, -1..3] {
                assert!(!covers_composition(&edit, cookie, &composition, &span)?);
            }
            result.set(true);
            Ok(())
        });
        assert!(ran.get());
    });
}
