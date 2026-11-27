use crate::composition::{selection, Inline};
use crate::edit_session::request_write;
use crate::edit_session_tests::with_document;
use crate::transaction::{Admission, Completion, Receipt};

#[test]
fn real_tsf_replaces_only_the_owned_inline_range_once() {
    with_document(|_, _, context, client| {
        let edit = context.clone();
        let error = std::rc::Rc::new(std::cell::Cell::new(None));
        let caught = error.clone();
        let result = request_write(&context, client, 1, move |cookie, attempt| unsafe {
            let edit_result: windows_core::Result<()> = (|| {
                let initial = edit.GetStart(cookie)?;
                initial.SetText(cookie, 0, &['X' as u16])?;
                let caret = edit.GetEnd(cookie)?;
                crate::composition::set_caret(&edit, cookie, &caret)?;
                let caret = selection(&edit, cookie)?;
                let inline = Inline::start(&edit, cookie, &caret)?;
                inline.replace(cookie, &"nihao".encode_utf16().collect::<Vec<_>>())?;
                inline.move_caret_to_end(&edit, cookie)?;
                if inline.replace_if(cookie, &[0x4f60], || false)? {
                    return Err(windows::Win32::Foundation::E_FAIL.into());
                }
                if !inline.owns_caret(cookie, &selection(&edit, cookie)?, b"nihao")?
                    || attempt.enter_write(1) != Admission::Write
                {
                    return Err(windows::Win32::Foundation::E_FAIL.into());
                }
                inline.replace(cookie, &[0x4f60, 0x597d])?;
                attempt.record(Receipt::Applied);
                inline.end(cookie)?;
                let range = edit.GetStart(cookie)?;
                let mut moved = 0;
                range.ShiftEnd(cookie, 8, &mut moved, std::ptr::null())?;
                let mut actual = [0; 8];
                let mut length = 0;
                range.GetText(cookie, 0, &mut actual, &mut length)?;
                if actual.get(..length as usize) != Some(&[0x58, 0x4f60, 0x597d]) {
                    return Err(windows::Win32::Foundation::E_FAIL.into());
                }
                Ok(())
            })();
            caught.set(edit_result.as_ref().err().map(windows_core::Error::code));
            edit_result
        });
        assert_eq!(result, Completion::Consume, "edit error: {:?}", error.get());
    });
}
