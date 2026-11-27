use crate::candidate_view::{CandidateView, Selection};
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
    Up,
    Down,
    Expand,
    Collapse,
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
    pub page_size: usize,
    pub pinyin: String,
    pub vertical: bool,
    pub width_dip: u32,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Action {
    Update(Draft),
    Navigate(Selection),
    Select(usize),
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
            Self::Down if current.is_some_and(|draft| !draft.vertical) => Some(Self::Expand),
            Self::Up if current.is_some_and(|draft| !draft.vertical) => Some(Self::Collapse),
            Self::Punctuation(b'[' | b']') if current.is_some_and(|draft| !draft.vertical) => {
                Some(if matches!(self, Self::Punctuation(b'[')) {
                    Self::Expand
                } else {
                    Self::Collapse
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

    pub fn candidate_target(
        self,
        view: Option<&CandidateView>,
        fallback: Selection,
    ) -> Option<usize> {
        match self {
            Self::Space => Some(view.map_or(fallback.index, |view| view.selection.index)),
            Self::Number(number) => view?.number_target(number),
            _ => None,
        }
    }

    pub fn accepts(
        self,
        current: Option<&Draft>,
        view: Option<&CandidateView>,
        fallback: Selection,
    ) -> bool {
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
            Self::Space | Self::Number(_) => {
                self.candidate_target(view, fallback).is_some_and(|index| {
                    current.is_some_and(|draft| draft.candidates.get(index).is_some())
                })
            }
            Self::Next
            | Self::Previous
            | Self::Expand
            | Self::Collapse
            | Self::PageBackward
            | Self::PageForward => view.is_some_and(|view| view.navigate(self).is_some()),
            Self::Up | Self::Down => false,
            Self::Backspace | Self::Enter | Self::Escape => current.is_some(),
            Self::Punctuation(_) => current.is_none(),
        }
    }
}

pub(crate) fn plan(
    current: Option<&Draft>,
    key: Key,
    view: Option<&CandidateView>,
    fallback: Selection,
    engine: &mut LocalPinyin,
    options: &OfflineOptions,
) -> Option<Action> {
    let key = key.with_options(current, options)?;
    if !key.accepts(current, view, fallback) {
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
        Key::Space | Key::Number(_) => Some(Action::Select(key.candidate_target(view, fallback)?)),
        Key::Enter => Some(Action::Finish(
            String::from_utf8(current?.raw.clone()).ok()?,
        )),
        Key::Escape => Some(Action::Finish(String::new())),
        Key::Next
        | Key::Previous
        | Key::Expand
        | Key::Collapse
        | Key::PageBackward
        | Key::PageForward => Some(Action::Navigate(view?.navigate(key)?)),
        Key::Punctuation(_) | Key::Up | Key::Down => None,
    }
}
