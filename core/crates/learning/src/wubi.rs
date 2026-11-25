//! Bounded, independent Wubi 86 selection counts. Access does not allocate unless inserting.
use std::collections::{BTreeMap, btree_map::Entry};

use crate::tsv::Wubi86Row;

pub(crate) const MAX_ENTRIES: usize = 16_384;
const MAX_TEXT_BYTES: usize = 256;
pub(crate) const MAX_FILE_BYTES: u64 =
    (128 + MAX_ENTRIES * (4 + 1 + MAX_TEXT_BYTES + 1 + 10 + 1)) as u64;

#[derive(Default)]
pub(crate) struct Wubi86Counts {
    by_code: BTreeMap<String, BTreeMap<String, u32>>,
    len: usize,
}

impl Wubi86Counts {
    pub(crate) fn get(&self, code: &str, text: &str) -> u32 {
        self.by_code
            .get(code)
            .and_then(|rows| rows.get(text))
            .copied()
            .unwrap_or(0)
    }

    pub(crate) fn record(&mut self, code: &str, text: &str) -> bool {
        if !valid_key(code, text) {
            return false;
        }
        if let Some(count) = self
            .by_code
            .get_mut(code)
            .and_then(|rows| rows.get_mut(text))
        {
            let next = count.saturating_add(1);
            let changed = *count != next;
            *count = next;
            return changed;
        }
        if self.len >= MAX_ENTRIES {
            return false;
        }
        self.insert(Wubi86Row {
            code: code.into(),
            text: text.into(),
            count: 1,
        })
    }

    pub(crate) fn insert(&mut self, row: Wubi86Row) -> bool {
        if self.len >= MAX_ENTRIES || !valid_key(&row.code, &row.text) || row.count == 0 {
            return false;
        }
        match self.by_code.entry(row.code).or_default().entry(row.text) {
            Entry::Occupied(_) => false,
            Entry::Vacant(entry) => {
                entry.insert(row.count);
                self.len += 1;
                true
            }
        }
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.len == 0
    }

    pub(crate) fn rows(&self) -> Vec<Wubi86Row> {
        self.by_code
            .iter()
            .flat_map(|(code, rows)| {
                rows.iter().map(|(text, &count)| Wubi86Row {
                    code: code.clone(),
                    text: text.clone(),
                    count,
                })
            })
            .collect()
    }
}

fn valid_key(code: &str, text: &str) -> bool {
    (2..=4).contains(&code.len())
        && code.bytes().all(|byte| (b'a'..=b'y').contains(&byte))
        && !text.is_empty()
        && text.len() <= MAX_TEXT_BYTES
        && !text.chars().any(char::is_control)
}

pub(crate) fn parse(line: &str) -> Option<Wubi86Row> {
    let (code, tail) = line.split_once('\t')?;
    let (text, count) = tail.split_once('\t')?;
    let count = count.parse().ok()?;
    (count != 0 && valid_key(code, text)).then(|| Wubi86Row {
        code: code.into(),
        text: text.into(),
        count,
    })
}

pub(crate) fn valid_row(row: &Wubi86Row) -> bool {
    row.count != 0 && valid_key(&row.code, &row.text)
}
