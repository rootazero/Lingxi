//! 从条目构建 Owned 词库：排序、同键去重、一元概率、构表。
use std::collections::HashSet;

use lingxi_format::le::{U16, U32};
use lingxi_format::quant::encode_logp;
use lingxi_format::{Table, Text};

use crate::dictionary::Dictionary;
use crate::entry::Entry;
use crate::error::Error;
use crate::record::{KeyIndex, MAX_SYLLABLES, MAX_TEXT_BYTES, Slot};

impl Dictionary {
    /// 键按音节 id 序列字典序，同键内按权重降序；同键同文本只保留权重最高的一条。
    /// 一元对数概率 = ln(weight / 全部权重之和)，权重 0 按 1 计。
    pub fn from_entries(mut entries: Vec<Entry>) -> Result<Dictionary, Error> {
        if entries.is_empty() {
            return Err(Error::Empty);
        }
        validate(&entries)?;
        entries.sort_by(|a, b| {
            a.syllables
                .cmp(&b.syllables)
                .then(b.weight.cmp(&a.weight))
                .then(a.text.cmp(&b.text))
        });
        let total: f64 = entries.iter().map(|e| f64::from(e.weight.max(1))).sum();
        let mut tables = Tables::default();
        let mut start = 0;
        while start < entries.len() {
            let end = group_end(&entries, start);
            tables.push_group(&entries[start..end], total)?;
            start = end;
        }
        Ok(tables.finish())
    }
}

fn validate(entries: &[Entry]) -> Result<(), Error> {
    for entry in entries {
        let bad = entry.syllables.is_empty()
            || entry.syllables.len() > MAX_SYLLABLES
            || entry.text.is_empty()
            || entry.text.len() > MAX_TEXT_BYTES;
        if bad {
            return Err(Error::InvalidEntry(entry.text.clone()));
        }
    }
    Ok(())
}

/// `start` 所在键组的结束下标（不含）；`entries` 已排序。
fn group_end(entries: &[Entry], start: usize) -> usize {
    let key = &entries[start].syllables;
    start
        + entries[start..]
            .iter()
            .take_while(|e| &e.syllables == key)
            .count()
}

/// 累计偏移/计数会随词库规模增长；溢出时报错而不是静默截断进磁盘布局。
fn checked_u32(value: usize, what: &str) -> Result<U32, Error> {
    u32::try_from(value)
        .map(U32::new)
        .map_err(|_| Error::InvalidEntry(format!("dictionary too large: {what} exceeds u32")))
}

fn checked_u16(value: usize, what: &str) -> Result<U16, Error> {
    u16::try_from(value)
        .map(U16::new)
        .map_err(|_| Error::InvalidEntry(format!("dictionary too large: {what} exceeds u16")))
}

#[derive(Default)]
struct Tables {
    keys: Vec<U16>,
    index: Vec<KeyIndex>,
    slots: Vec<Slot>,
    text: String,
}

impl Tables {
    fn push_group(&mut self, group: &[Entry], total: f64) -> Result<(), Error> {
        let key_off = checked_u32(self.keys.len(), "key_off")?;
        self.keys
            .extend(group[0].syllables.iter().map(|&s| U16::new(s)));
        let first_slot_idx = self.slots.len();
        let first_slot = checked_u32(first_slot_idx, "first_slot")?;
        let mut seen: HashSet<&str> = HashSet::new();
        for entry in group.iter().filter(|e| seen.insert(e.text.as_str())) {
            let logp = (f64::from(entry.weight.max(1)) / total).ln() as f32;
            let text_off = checked_u32(self.text.len(), "text_off")?;
            self.slots.push(Slot {
                text_off,
                text_len: entry.text.len() as u8,
                flags: 0,
                logp_q: U16::new(encode_logp(logp)),
            });
            self.text.push_str(&entry.text);
        }
        let slot_count = checked_u16(self.slots.len() - first_slot_idx, "slot_count")?;
        self.index.push(KeyIndex {
            key_off,
            key_len: group[0].syllables.len() as u8,
            first_slot,
            slot_count,
        });
        Ok(())
    }

    fn finish(self) -> Dictionary {
        Dictionary {
            keys: Table::owned(self.keys),
            index: Table::owned(self.index),
            slots: Table::owned(self.slots),
            text: Text::owned(self.text),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Entry;

    fn entries() -> Vec<Entry> {
        vec![
            Entry::new("好", "hao", 8000).unwrap(),
            Entry::new("号", "hao", 2000).unwrap(),
            Entry::new("的", "de", 9000).unwrap(),
            Entry::new("好的", "hao de", 9000).unwrap(),
            Entry::new("好", "hao", 1).unwrap(), // 同键同文本，保留权重高的
        ]
    }

    #[test]
    fn sorts_keys_then_slots_by_weight() {
        let dict = Dictionary::from_entries(entries()).unwrap();
        assert_eq!(dict.len(), 4);
        assert_eq!(dict.key_count(), 3); // [de] < [hao] < [hao de]
        assert_eq!(dict.text(0), Some("的"));
        assert_eq!(dict.text(1), Some("好"));
        assert_eq!(dict.text(2), Some("号"));
        assert_eq!(dict.text(3), Some("好的"));
        assert_eq!(dict.text(4), None);
        assert!(dict.logp(1).unwrap() > dict.logp(2).unwrap());
        assert_eq!(dict.word(3).unwrap().text, "好的");
        assert_eq!(dict.word(9), None);
    }

    #[test]
    fn logp_is_normalised_over_total_weight() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("好", "hao", 3).unwrap(),
            Entry::new("号", "hao", 1).unwrap(),
        ])
        .unwrap();
        assert!((dict.logp(0).unwrap() - 0.75_f32.ln()).abs() < 0.001);
        assert!((dict.logp(1).unwrap() - 0.25_f32.ln()).abs() < 0.001);
    }

    #[test]
    fn checked_helpers_reject_overflow_without_allocating() {
        assert!(matches!(checked_u16(5, "x"), Ok(v) if v.get() == 5));
        assert!(matches!(
            checked_u16(usize::from(u16::MAX) + 1, "slot_count"),
            Err(Error::InvalidEntry(msg)) if msg.contains("slot_count")
        ));
        assert!(matches!(checked_u32(5, "x"), Ok(v) if v.get() == 5));
        assert!(matches!(
            checked_u32(u32::MAX as usize + 1, "text_off"),
            Err(Error::InvalidEntry(msg)) if msg.contains("text_off")
        ));
    }

    #[test]
    fn rejects_empty_and_invalid_entries() {
        assert!(matches!(
            Dictionary::from_entries(vec![]),
            Err(Error::Empty)
        ));
        let too_many = Entry {
            syllables: vec![0; 9],
            text: "x".into(),
            weight: 1,
        };
        assert!(matches!(
            Dictionary::from_entries(vec![too_many]),
            Err(Error::InvalidEntry(_))
        ));
        let no_syllables = Entry {
            syllables: vec![],
            text: "x".into(),
            weight: 1,
        };
        assert!(matches!(
            Dictionary::from_entries(vec![no_syllables]),
            Err(Error::InvalidEntry(_))
        ));
        let empty_text = Entry {
            syllables: vec![0],
            text: String::new(),
            weight: 1,
        };
        assert!(matches!(
            Dictionary::from_entries(vec![empty_text]),
            Err(Error::InvalidEntry(_))
        ));
    }
}
