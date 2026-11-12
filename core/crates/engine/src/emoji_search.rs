//! Optional searchable emoji and symbol catalog. The recommendation resource remains exact-only.

use std::collections::HashSet;

use crate::emoji::{EmojiResourceError, MAX_EMOJI_FILE_BYTES};

pub const EMOJI_SEARCH_RESOURCE_HEADER: &str =
    "# lingxi-emoji-search-resource-v1 id category zh en aliases text";
const MAX_SEARCH_ENTRIES: usize = 200_000;
const MAX_FIELD_BYTES: usize = 512;
const MAX_PAGE_SIZE: usize = 50;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmojiSearchItem {
    pub id: String,
    pub label: String,
    pub text: String,
    pub category: String,
    en: String,
    aliases: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EmojiSearchPage {
    pub items: Vec<EmojiSearchItem>,
    pub total: usize,
    pub has_more: bool,
}

#[derive(Debug, Default)]
pub struct EmojiSearchIndex {
    entries: Vec<EmojiSearchItem>,
}

impl EmojiSearchIndex {
    pub fn parse(input: &str) -> Result<Self, EmojiResourceError> {
        Self::parse_bytes(input.as_bytes())
    }

    pub fn parse_bytes(bytes: &[u8]) -> Result<Self, EmojiResourceError> {
        if bytes.len() > MAX_EMOJI_FILE_BYTES {
            return Err(EmojiResourceError::FileTooLarge {
                actual: bytes.len(),
                limit: MAX_EMOJI_FILE_BYTES,
            });
        }
        let input = std::str::from_utf8(bytes).map_err(|_| EmojiResourceError::InvalidUtf8)?;
        let mut lines = input.lines();
        if lines.next() != Some(EMOJI_SEARCH_RESOURCE_HEADER) {
            return Err(EmojiResourceError::MissingHeader {
                expected: EMOJI_SEARCH_RESOURCE_HEADER,
            });
        }
        let mut entries = Vec::new();
        let mut previous: Option<String> = None;
        for (index, raw_line) in lines.enumerate() {
            let line_number = index + 2;
            let line = raw_line.strip_suffix('\r').unwrap_or(raw_line);
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            let columns: Vec<_> = line.split('\t').collect();
            if columns.len() != 6 {
                return Err(EmojiResourceError::InvalidColumns { line: line_number });
            }
            let [id, category, zh, en, aliases, text] = columns.as_slice() else {
                unreachable!();
            };
            for (field, value) in [
                ("id", id),
                ("category", category),
                ("zh", zh),
                ("en", en),
                ("aliases", aliases),
                ("text", text),
            ] {
                if matches!(field, "id" | "category" | "text") && value.is_empty() {
                    return Err(EmojiResourceError::EmptyField {
                        line: line_number,
                        field,
                    });
                }
                if value.len() > MAX_FIELD_BYTES {
                    return Err(EmojiResourceError::FieldTooLarge {
                        line: line_number,
                        field,
                        limit: MAX_FIELD_BYTES,
                    });
                }
            }
            if let Some(previous) = previous.as_deref() {
                if *id < previous {
                    return Err(EmojiResourceError::Unsorted {
                        line: line_number,
                        key: (*id).to_owned(),
                        previous: previous.to_owned(),
                    });
                }
                if *id == previous {
                    return Err(EmojiResourceError::Duplicate {
                        line: line_number,
                        key: (*id).to_owned(),
                    });
                }
            }
            if entries.len() == MAX_SEARCH_ENTRIES {
                return Err(EmojiResourceError::TooManyEntries {
                    limit: MAX_SEARCH_ENTRIES,
                });
            }
            entries.push(EmojiSearchItem {
                id: (*id).to_owned(),
                label: if !zh.is_empty() {
                    (*zh).to_owned()
                } else {
                    (*en).to_owned()
                },
                text: (*text).to_owned(),
                category: (*category).to_owned(),
                en: en.to_ascii_lowercase(),
                aliases: aliases
                    .split('|')
                    .filter(|alias| !alias.is_empty())
                    .map(|alias| alias.to_ascii_lowercase())
                    .collect(),
            });
            previous = Some((*id).to_owned());
        }
        Ok(Self { entries })
    }

    pub fn search(
        &self,
        query: &str,
        pinyin_words: &[String],
        offset: usize,
        limit: usize,
    ) -> EmojiSearchPage {
        self.search_category(query, pinyin_words, offset, limit, None)
    }

    pub fn search_category(
        &self,
        query: &str,
        pinyin_words: &[String],
        offset: usize,
        limit: usize,
        symbols: Option<bool>,
    ) -> EmojiSearchPage {
        let query = query.trim().to_ascii_lowercase();
        let pinyin_words: HashSet<_> = pinyin_words
            .iter()
            .map(|word| word.trim().to_ascii_lowercase())
            .filter(|word| !word.is_empty())
            .collect();
        let mut matches: Vec<(usize, &EmojiSearchItem)> = self
            .entries
            .iter()
            .enumerate()
            .filter_map(|(position, item)| {
                if symbols.is_some_and(|symbols| symbols != (item.category != "emoji")) {
                    return None;
                }
                let score = match_score(item, &query, &pinyin_words)?;
                Some((score, item, position))
            })
            .map(|(score, item, position)| (score * (self.entries.len() + 1) + position, item))
            .collect();
        matches.sort_by_key(|(score, _)| *score);
        let mut seen_text = HashSet::new();
        matches.retain(|(_, item)| seen_text.insert(item.text.clone()));
        let total = matches.len();
        let page_limit = limit.min(MAX_PAGE_SIZE);
        let items = matches
            .into_iter()
            .skip(offset)
            .take(page_limit)
            .map(|(_, item)| item.clone())
            .collect::<Vec<_>>();
        EmojiSearchPage {
            has_more: offset.saturating_add(items.len()) < total,
            items,
            total,
        }
    }
}

fn match_score(
    item: &EmojiSearchItem,
    query: &str,
    pinyin_words: &HashSet<String>,
) -> Option<usize> {
    if query.is_empty() && pinyin_words.is_empty() {
        return Some(0);
    }
    let exact = |value: &str| value == query || pinyin_words.contains(value);
    let prefix = |value: &str| !query.is_empty() && value.starts_with(query);
    let contains = |value: &str| !query.is_empty() && value.contains(query);
    if item.text == query || exact(&item.en) || item.aliases.iter().any(|alias| exact(alias)) {
        return Some(0);
    }
    if item
        .aliases
        .iter()
        .any(|alias| pinyin_words.contains(alias))
    {
        return Some(0);
    }
    if prefix(&item.text) {
        return Some(1);
    }
    if prefix(&item.en) || item.aliases.iter().any(|alias| prefix(alias)) {
        return Some(2);
    }
    if contains(&item.en) || item.aliases.iter().any(|alias| contains(alias)) {
        return Some(3);
    }
    if contains(&item.label) {
        return Some(4);
    }
    None
}
