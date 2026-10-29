//! Fail-closed exact lookup for generated emoji annotations.

use std::collections::HashMap;

/// The only emoji annotation resource format accepted by the engine.
pub const EMOJI_RESOURCE_HEADER: &str = "# emoji-annotations-v1";
pub const MAX_EMOJI_FILE_BYTES: usize = 8 * 1024 * 1024;
pub const MAX_EMOJI_ENTRIES: usize = 200_000;
pub const MAX_EMOJI_WORD_BYTES: usize = 256;
pub const MAX_EMOJI_BYTES: usize = 64;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum EmojiResourceError {
    #[error("emoji resource is {actual} bytes, over the {limit}-byte limit")]
    FileTooLarge { actual: usize, limit: usize },
    #[error("emoji resource is missing the `{expected}` header")]
    MissingHeader { expected: &'static str },
    #[error("emoji resource is not valid UTF-8")]
    InvalidUtf8,
    #[error("line {line}: expected 2 tab-separated columns (word, emoji)")]
    InvalidColumns { line: usize },
    #[error("line {line}: {field} is empty")]
    EmptyField { line: usize, field: &'static str },
    #[error("line {line}: {field} exceeds {limit} bytes")]
    FieldTooLarge {
        line: usize,
        field: &'static str,
        limit: usize,
    },
    #[error("line {line}: emoji value must contain an emoji codepoint")]
    InvalidEmoji { line: usize },
    #[error("line {line}: key `{key}` is not sorted after `{previous}`")]
    Unsorted {
        line: usize,
        key: String,
        previous: String,
    },
    #[error("line {line}: duplicate key `{key}`")]
    Duplicate { line: usize, key: String },
    #[error("emoji resource contains more than {limit} entries")]
    TooManyEntries { limit: usize },
}

/// Immutable exact-match emoji index.
#[derive(Debug, Default)]
pub struct EmojiIndex {
    entries: HashMap<String, String>,
}

impl EmojiIndex {
    /// Parse a UTF-8 v1 resource.
    pub fn parse(input: &str) -> Result<Self, EmojiResourceError> {
        Self::parse_bytes(input.as_bytes())
    }

    /// Parse raw bytes, retaining the fail-closed UTF-8 boundary for callers loading files.
    pub fn parse_bytes(bytes: &[u8]) -> Result<Self, EmojiResourceError> {
        if bytes.len() > MAX_EMOJI_FILE_BYTES {
            return Err(EmojiResourceError::FileTooLarge {
                actual: bytes.len(),
                limit: MAX_EMOJI_FILE_BYTES,
            });
        }
        let input = std::str::from_utf8(bytes).map_err(|_| EmojiResourceError::InvalidUtf8)?;
        let mut lines = input.lines();
        if lines.next() != Some(EMOJI_RESOURCE_HEADER) {
            return Err(EmojiResourceError::MissingHeader {
                expected: EMOJI_RESOURCE_HEADER,
            });
        }

        let mut entries = HashMap::new();
        let mut previous: Option<&str> = None;
        for (index, raw_line) in lines.enumerate() {
            let line_number = index + 2;
            let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let mut columns = line.split('\t');
            let word = columns
                .next()
                .ok_or(EmojiResourceError::InvalidColumns { line: line_number })?;
            let emoji = columns
                .next()
                .ok_or(EmojiResourceError::InvalidColumns { line: line_number })?;
            if columns.next().is_some() {
                return Err(EmojiResourceError::InvalidColumns { line: line_number });
            }
            if word.is_empty() {
                return Err(EmojiResourceError::EmptyField {
                    line: line_number,
                    field: "word",
                });
            }
            if emoji.is_empty() {
                return Err(EmojiResourceError::EmptyField {
                    line: line_number,
                    field: "emoji",
                });
            }
            if word.len() > MAX_EMOJI_WORD_BYTES {
                return Err(EmojiResourceError::FieldTooLarge {
                    line: line_number,
                    field: "word",
                    limit: MAX_EMOJI_WORD_BYTES,
                });
            }
            if emoji.len() > MAX_EMOJI_BYTES {
                return Err(EmojiResourceError::FieldTooLarge {
                    line: line_number,
                    field: "emoji",
                    limit: MAX_EMOJI_BYTES,
                });
            }
            if !contains_emoji_codepoint(emoji) {
                return Err(EmojiResourceError::InvalidEmoji { line: line_number });
            }
            if let Some(previous) = previous {
                if word < previous {
                    return Err(EmojiResourceError::Unsorted {
                        line: line_number,
                        key: word.to_owned(),
                        previous: previous.to_owned(),
                    });
                }
                if word == previous {
                    return Err(EmojiResourceError::Duplicate {
                        line: line_number,
                        key: word.to_owned(),
                    });
                }
            }
            if entries.len() == MAX_EMOJI_ENTRIES {
                return Err(EmojiResourceError::TooManyEntries {
                    limit: MAX_EMOJI_ENTRIES,
                });
            }
            entries.insert(word.to_owned(), emoji.to_owned());
            previous = Some(word);
        }
        Ok(Self { entries })
    }

    /// Return the exact emoji for a source word; no prefix, case, or substring matching.
    pub fn lookup(&self, word: &str) -> Option<&str> {
        self.entries.get(word).map(String::as_str)
    }
}

fn contains_emoji_codepoint(value: &str) -> bool {
    value.chars().any(|character| {
        let codepoint = character as u32;
        matches!(
            codepoint,
            0x00A9
                | 0x00AE
                | 0x203C
                | 0x2049
                | 0x2122
                | 0x2139
                | 0x2194..=0x21FF
                | 0x2300..=0x23FF
                | 0x2600..=0x27BF
                | 0x2B00..=0x2BFF
                | 0x3030
                | 0x303D
                | 0x3297
                | 0x3299
                | 0x1F000..=0x1FAFF
        )
    })
}

#[cfg(test)]
mod tests;
