use crate::l1::LocalPinyin;
use lingxi_windows_offline_settings::{OfflineOptions, PagingKeys};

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
    PageForward,
    PageBackward,
    Punctuation(u8),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Draft {
    pub raw: Vec<u8>,
    pub candidates: Vec<String>,
    pub annotations: Vec<Option<String>>,
    pub auxiliary_trigger: Option<u8>,
    pub auxiliary_active: bool,
    pub accepts_semicolon: bool,
    pub highlighted: usize,
    pub page_size: usize,
    pub pinyin: String,
    pub vertical: bool,
    pub width_dip: u32,
}

impl Draft {
    pub fn page_start(&self) -> usize {
        self.highlighted / self.page_size * self.page_size
    }

    pub fn visible(&self) -> &[String] {
        let start = self.page_start();
        &self.candidates[start..self.candidates.len().min(start + self.page_size)]
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Action {
    Update(Draft),
    Highlight(Draft),
    Finish(String),
}

impl Key {
    pub fn with_options(self, current: Option<&Draft>, options: &OfflineOptions) -> Option<Self> {
        match self {
            Self::Punctuation(value)
                if current.is_some_and(|draft| {
                    draft.auxiliary_trigger == Some(value)
                        || (value == b';' && draft.accepts_semicolon)
                }) =>
            {
                Some(Self::Letter(value))
            }
            Self::Punctuation(b'-' | b'=')
                if current.is_some()
                    && matches!(
                        options.paging_keys,
                        PagingKeys::Both | PagingKeys::MinusEquals
                    ) =>
            {
                Some(if matches!(self, Self::Punctuation(b'-')) {
                    Self::PageBackward
                } else {
                    Self::PageForward
                })
            }
            Self::Punctuation(b'[' | b']')
                if current.is_some()
                    && matches!(options.paging_keys, PagingKeys::Both | PagingKeys::Brackets) =>
            {
                Some(if matches!(self, Self::Punctuation(b'[')) {
                    Self::PageBackward
                } else {
                    Self::PageForward
                })
            }
            Self::Letter(b'\'') if current.is_none() => Some(Self::Punctuation(b'\'')),
            _ => Some(self),
        }
    }

    pub fn accepts(self, current: Option<&Draft>) -> bool {
        match self {
            Self::Letter(letter) => {
                (letter.is_ascii_lowercase()
                    && current.is_none_or(|draft| draft.raw.len() < MAX_RAW))
                    || current.is_some_and(|draft| {
                        draft.raw.len() < MAX_RAW
                            && ((letter == b'\''
                                && !draft.auxiliary_active
                                && draft.raw.last() != Some(&letter))
                                || (letter == b';' && draft.accepts_semicolon)
                                || draft.auxiliary_trigger == Some(letter))
                    })
            }
            Self::Space => {
                current.is_some_and(|draft| draft.candidates.get(draft.highlighted).is_some())
            }
            Self::Number(number) => {
                current.is_some_and(|draft| number > 0 && number <= draft.visible().len())
            }
            Self::Next | Self::Previous => current.is_some_and(|draft| draft.candidates.len() > 1),
            Self::PageBackward => current.is_some_and(|draft| draft.page_start() > 0),
            Self::PageForward => current
                .is_some_and(|draft| draft.page_start() + draft.page_size < draft.candidates.len()),
            Self::Backspace | Self::Enter | Self::Escape => current.is_some(),
            Self::Punctuation(_) => current.is_none(),
        }
    }
}

pub(crate) fn plan(
    current: Option<&Draft>,
    key: Key,
    engine: &mut LocalPinyin,
    options: &OfflineOptions,
) -> Option<Action> {
    let key = key.with_options(current, options)?;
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
            let state = engine.candidates_for(&raw);
            Some(Action::Update(Draft {
                raw,
                candidates: state.words,
                annotations: state.annotations,
                auxiliary_trigger: state.auxiliary_trigger,
                auxiliary_active: state.auxiliary_active,
                accepts_semicolon: state.accepts_semicolon,
                highlighted: 0,
                page_size: usize::from(options.page_size),
                pinyin: if options.show_pinyin {
                    state.pinyin
                } else {
                    String::new()
                },
                vertical: matches!(
                    options.candidate_orientation,
                    lingxi_windows_offline_settings::CandidateOrientation::Vertical
                ),
                width_dip: options.horizontal_width,
            }))
        }
        Key::Space => {
            let draft = current?;
            Some(Action::Finish(
                draft.candidates.get(draft.highlighted)?.clone(),
            ))
        }
        Key::Number(number) => Some(Action::Finish(
            current?.visible().get(number.checked_sub(1)?)?.clone(),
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
        Key::PageForward | Key::PageBackward => {
            let mut draft = current?.clone();
            draft.highlighted = if matches!(key, Key::PageForward) {
                draft.page_start() + draft.page_size
            } else {
                draft.page_start() - draft.page_size
            };
            Some(Action::Highlight(draft))
        }
        Key::Punctuation(_) => None,
    }
}
