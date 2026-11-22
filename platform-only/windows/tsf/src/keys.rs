use crate::l1::LocalPinyin;

pub(crate) const MAX_RAW: usize = 48;

#[derive(Clone, Copy, Debug)]
pub(crate) enum Key {
    Letter(u8),
    Space,
    Enter,
    Escape,
    Backspace,
    Number(usize),
    Next,
    Previous,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Draft {
    pub raw: Vec<u8>,
    pub candidates: Vec<String>,
    pub highlighted: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Action {
    Update(Draft),
    Highlight(Draft),
    Finish(String),
}

impl Key {
    pub fn accepts(self, current: Option<&Draft>) -> bool {
        match self {
            Self::Letter(letter) => {
                (letter.is_ascii_lowercase()
                    && current.is_none_or(|draft| draft.raw.len() < MAX_RAW))
                    || (letter == b'\''
                        && current.is_some_and(|draft| {
                            draft.raw.len() < MAX_RAW && draft.raw.last() != Some(&letter)
                        }))
            }
            Self::Space => {
                current.is_some_and(|draft| draft.candidates.get(draft.highlighted).is_some())
            }
            Self::Number(number) => {
                current.is_some_and(|draft| number > 0 && number <= draft.candidates.len())
            }
            Self::Next | Self::Previous => current.is_some_and(|draft| draft.candidates.len() > 1),
            Self::Backspace | Self::Enter | Self::Escape => current.is_some(),
        }
    }
}

pub(crate) fn plan(current: Option<&Draft>, key: Key, engine: &mut LocalPinyin) -> Option<Action> {
    if !key.accepts(current) {
        return None;
    }
    match key {
        Key::Letter(_) | Key::Backspace => {
            let mut raw = current.map_or_else(Vec::new, |draft| draft.raw.clone());
            if let Key::Letter(letter) = key {
                raw.push(letter);
            } else {
                raw.pop();
            }
            if raw.is_empty() {
                return Some(Action::Finish(String::new()));
            }
            let candidates = engine.candidates(&raw);
            Some(Action::Update(Draft {
                raw,
                candidates,
                highlighted: 0,
            }))
        }
        Key::Space => {
            let draft = current?;
            Some(Action::Finish(
                draft.candidates.get(draft.highlighted)?.clone(),
            ))
        }
        Key::Number(number) => Some(Action::Finish(
            current?.candidates.get(number.checked_sub(1)?)?.clone(),
        )),
        Key::Enter => Some(Action::Finish(
            String::from_utf8(current?.raw.clone()).ok()?,
        )),
        Key::Escape => Some(Action::Finish(String::new())),
        Key::Next | Key::Previous => {
            let mut draft = current?.clone();
            let count = draft.candidates.len();
            let step = if matches!(key, Key::Next) {
                1
            } else {
                count - 1
            };
            draft.highlighted = (draft.highlighted + step) % count;
            Some(Action::Highlight(draft))
        }
    }
}
