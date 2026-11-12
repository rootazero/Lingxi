//! Deterministic commit formatting. Only the host can supply proven adjacent graphemes.
use crate::utilities::FormatPolicy;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SpacingOptions {
    pub han_latin: bool,
    pub han_digit: bool,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AdjacentText {
    pub left: Option<String>,
    pub right: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FormattedCommit {
    pub text: String,
    pub utf16_len: usize,
    pub inserted_prefix: bool,
    pub inserted_suffix: bool,
}

pub fn format_commit(
    text: &str,
    options: SpacingOptions,
    adjacent: &AdjacentText,
    policy: FormatPolicy,
) -> FormattedCommit {
    if policy != FormatPolicy::Eligible
        || (!options.han_latin && !options.han_digit)
        || ascii_structure(text)
    {
        return FormattedCommit {
            text: text.to_owned(),
            utf16_len: text.encode_utf16().count(),
            inserted_prefix: false,
            inserted_suffix: false,
        };
    }
    let mut formatted = String::with_capacity(text.len());
    let mut previous = adjacent.left.as_deref().and_then(last_class);
    let mut inserted_prefix = false;
    for (offset, character) in text.char_indices() {
        if extends_grapheme(character) {
            formatted.push(character);
            continue;
        }
        let next = class(character);
        if needs_space(previous, next, options) {
            formatted.push(' ');
            inserted_prefix |= offset == 0;
        }
        formatted.push(character);
        previous = next;
    }
    let inserted_suffix = !text.is_empty()
        && needs_space(
            previous,
            adjacent.right.as_deref().and_then(first_class),
            options,
        );
    if inserted_suffix {
        formatted.push(' ');
    }
    FormattedCommit {
        utf16_len: formatted.encode_utf16().count(),
        text: formatted,
        inserted_prefix,
        inserted_suffix,
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Class {
    Han,
    Latin,
    Digit,
}

fn needs_space(left: Option<Class>, right: Option<Class>, options: SpacingOptions) -> bool {
    matches!(
        (left, right),
        (Some(Class::Han), Some(Class::Latin)) | (Some(Class::Latin), Some(Class::Han))
    ) && options.han_latin
        || matches!(
            (left, right),
            (Some(Class::Han), Some(Class::Digit)) | (Some(Class::Digit), Some(Class::Han))
        ) && options.han_digit
}

fn first_class(text: &str) -> Option<Class> {
    text.chars().next().and_then(class)
}

fn last_class(text: &str) -> Option<Class> {
    text.chars()
        .rev()
        .find(|character| !extends_grapheme(*character))
        .and_then(class)
}

fn class(character: char) -> Option<Class> {
    match character as u32 {
        0x3400..=0x4dbf | 0x4e00..=0x9fff | 0xf900..=0xfaff | 0x20000..=0x323af => Some(Class::Han),
        0x30..=0x39 => Some(Class::Digit),
        0x41..=0x5a | 0x61..=0x7a => Some(Class::Latin),
        0xc0..=0x24f | 0x1e00..=0x1eff | 0xa720..=0xa7ff | 0xab30..=0xab6f
            if character.is_alphabetic() =>
        {
            Some(Class::Latin)
        }
        _ => None,
    }
}

fn extends_grapheme(character: char) -> bool {
    matches!(character as u32, 0x300..=0x36f | 0x1ab0..=0x1aff | 0x1dc0..=0x1dff | 0x20d0..=0x20ff | 0xfe00..=0xfe0f | 0xfe20..=0xfe2f | 0xe0100..=0xe01ef)
}

fn ascii_structure(text: &str) -> bool {
    text.contains("://")
        || text.contains("www.")
        || text.contains('@')
        || text.contains('`')
        || text.contains("::")
        || text.contains('\\')
}
