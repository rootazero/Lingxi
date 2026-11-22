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
