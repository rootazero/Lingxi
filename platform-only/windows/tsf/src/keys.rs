use crate::candidate_view::{CandidateView, Selection};
use crate::l1::{LocalPinyin, Segment};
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
    pub segment: Option<Segment>,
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

impl Draft {
    /// The typed keys and the word that punctuation commits. Punctuation leaves an auxiliary
    /// segment first, so inside one the word is the first unfiltered candidate.
    pub fn before_punctuation(&self, highlighted: usize) -> (&[u8], Option<&str>) {
        match &self.segment {
            Some(segment) => (&segment.pinyin, segment.first.as_deref()),
            None => (
                &self.raw,
                self.candidates.get(highlighted).map(String::as_str),
            ),
        }
    }

    /// Whether a typed auxiliary code leaves no candidate, which the popup says.
    pub fn matches_nothing(&self) -> bool {
        self.candidates.is_empty()
            && self
                .segment
                .as_ref()
                .is_some_and(|segment| self.raw.len() > segment.pinyin.len() + 1)
    }

    /// A segment that matches nothing takes selection and paging keys without acting on them.
    pub fn ignores(&self, key: Key) -> bool {
        self.segment.is_some()
            && self.candidates.is_empty()
            && matches!(
                key,
                Key::Space
                    | Key::Number(_)
                    | Key::Next
                    | Key::Previous
                    | Key::Up
                    | Key::Down
                    | Key::Expand
                    | Key::Collapse
                    | Key::PageForward
                    | Key::PageBackward
            )
    }
}

impl Key {
    /// Whether acting on this key depends on where the candidates are shown.
    pub fn needs_anchor(self, current: Option<&Draft>) -> bool {
        !current.is_some_and(|draft| draft.ignores(self))
            && matches!(
                self,
                Self::Number(_)
                    | Self::Up
                    | Self::Down
                    | Self::Expand
                    | Self::Collapse
                    | Self::PageForward
                    | Self::PageBackward
                    | Self::Next
                    | Self::Previous
            )
    }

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
        if current.is_some_and(|draft| draft.ignores(self)) {
            return true;
        }
        match self {
            Self::Letter(letter) => {
                (letter.is_ascii_lowercase()
                    && current.is_none_or(|draft| draft.raw.len() < MAX_RAW))
                    || current.is_some_and(|draft| {
                        draft.raw.len() < MAX_RAW
                            && ((letter == b'\''
                                && (draft.segment.is_some() || draft.raw.last() != Some(&letter)))
                                || (letter == b';' && draft.accepts_semicolon)
                                || draft.auxiliary_trigger == Some(letter))
                    })
            }
            Self::Number(n) if view.is_some_and(|v| v.supplement_number(n).is_some()) => true,
            Self::Space | Self::Number(_) => {
                self.candidate_target(view, fallback).is_some_and(|index| {
                    current.is_some_and(|draft| draft.candidates.get(index).is_some())
                })
            }
            Self::Next
            | Self::Previous
            | Self::Expand
            | Self::Collapse
            | Self::Up
            | Self::Down
            | Self::PageBackward
            | Self::PageForward => view.is_some_and(|view| view.navigate(self).is_some()),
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
    if let Some(draft) = current.filter(|draft| draft.ignores(key)) {
        return Some(Action::Update(draft.clone()));
    }
    let segment = current.and_then(|draft| draft.segment.as_ref());
    match key {
        Key::Escape if segment.is_none() => Some(Action::Finish(String::new())),
        Key::Letter(_) | Key::Backspace | Key::Escape => {
            let mut raw = current.map_or_else(Vec::new, |draft| draft.raw.clone());
            match (key, segment) {
                (Key::Escape, Some(segment)) => raw.clone_from(&segment.pinyin),
                // An apostrophe is not a code letter: leave the segment, then separate syllables.
                (Key::Letter(b'\''), Some(segment)) => {
                    raw.clone_from(&segment.pinyin);
                    if raw.last() != Some(&b'\'') {
                        raw.push(b'\'');
                    }
                }
                (Key::Letter(letter), _) => raw.push(letter),
                _ => {
                    raw.pop();
                }
            }
            if let (Key::Backspace, Some(segment)) = (key, segment) {
                // Only the trigger is left.
                if !options.auxiliary.keep_empty && raw.len() == segment.pinyin.len() + 1 {
                    raw.pop();
                }
            }
            if raw.is_empty() {
                return Some(Action::Finish(String::new()));
            }
            let state = engine.candidates_for(&raw);
            Some(Action::Update(Draft {
                raw: state.raw,
                candidates: state.words,
                annotations: state.annotations,
                auxiliary_trigger: state.auxiliary_trigger,
                segment: state.segment,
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
            String::from_utf8(
                segment
                    .map_or(&current?.raw, |segment| &segment.pinyin)
                    .clone(),
            )
            .ok()?,
        )),
        Key::Next
        | Key::Previous
        | Key::Expand
        | Key::Collapse
        | Key::Up
        | Key::Down
        | Key::PageBackward
        | Key::PageForward => Some(Action::Navigate(view?.navigate(key)?)),
        Key::Punctuation(_) => None,
    }
}
