#[derive(Clone, Copy)]
pub(crate) enum Scope<'a> {
    Absent,
    Reported(&'a [i32]),
    Failed,
}

#[derive(Clone, Copy)]
pub(crate) struct EditTarget<'a> {
    pub current_context: bool,
    pub secure_activation: bool,
    pub keyboard_disabled: Option<bool>,
    pub empty_context: Option<bool>,
    pub writable: Option<bool>,
    pub collapsed_selection: Option<bool>,
    pub scopes: Scope<'a>,
}

pub(crate) fn admits_offline(target: EditTarget<'_>) -> bool {
    target.current_context
        && !target.secure_activation
        && target.keyboard_disabled == Some(false)
        && target.empty_context == Some(false)
        && target.writable == Some(true)
        && target.collapsed_selection == Some(true)
        && match target.scopes {
            Scope::Absent => true,
            Scope::Failed => false,
            Scope::Reported(scopes) => scopes.iter().all(|scope| {
                // SDK InputScope values: Default, Chinese half/full width,
                // Native Script, Text, Chat, and Chat Without Emoji.
                matches!(scope, 0 | 53..=55 | 57..=58 | 68)
            }),
        }
}

/// A property value at the first ACP cannot attest to the rest of a composition.
/// Compare both ends in the same edit session, rejecting a truncated field.
pub(crate) fn covers_composition(
    context: &windows::Win32::UI::TextServices::ITfContext,
    cookie: u32,
    range: &windows::Win32::UI::TextServices::ITfRange,
    span: &std::ops::Range<i32>,
) -> windows_core::Result<bool> {
    use windows::Win32::UI::TextServices::{TF_ANCHOR_END, TF_ANCHOR_START};
    if span.start < 0 || span.start >= span.end {
        return Ok(false);
    }
    unsafe {
        if range.GetContext()? != *context || range.IsEmpty(cookie)?.as_bool() {
            return Ok(false);
        }
        let field = context.GetStart(cookie)?;
        let mut moved = 0;
        field.ShiftEnd(cookie, span.end, &mut moved, std::ptr::null())?;
        if moved != span.end {
            return Ok(false);
        }
        field.ShiftStart(cookie, span.start, &mut moved, std::ptr::null())?;
        Ok(moved == span.start
            && range.CompareStart(cookie, &field, TF_ANCHOR_START)? >= 0
            && range.CompareEnd(cookie, &field, TF_ANCHOR_END)? <= 0)
    }
}
