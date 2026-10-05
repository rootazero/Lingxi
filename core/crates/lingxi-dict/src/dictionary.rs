//! 词库结构与按 id 取词。查询在 `lookup.rs`（Task 9），构建在 `build.rs`。
use lingxi_format::le::U16;
use lingxi_format::quant::decode_logp;
use lingxi_format::{Table, Text};

use crate::record::{KeyIndex, Slot, WordId};

pub struct Dictionary {
    // 由 `key_syllable`（lookup.rs 的区间收窄查询）读取。
    pub(crate) keys: Table<U16>,
    pub(crate) index: Table<KeyIndex>,
    pub(crate) slots: Table<Slot>,
    pub(crate) text: Text,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct WordRef<'a> {
    pub id: WordId,
    pub text: &'a str,
    pub logp: f32,
}

/// `entries()` 走出的一条：键是磁盘上的小端 U16 切片。
#[derive(Clone, Copy, Debug)]
pub struct DictEntry<'a> {
    pub id: WordId,
    pub key: &'a [U16],
    pub text: &'a str,
    pub logp: f32,
    pub flags: u8,
}

impl Dictionary {
    pub fn len(&self) -> usize {
        self.slots.len()
    }

    pub fn is_empty(&self) -> bool {
        self.slots.is_empty()
    }

    pub fn key_count(&self) -> usize {
        self.index.len()
    }

    pub fn text(&self, id: WordId) -> Option<&str> {
        let slot = self.slots.get(id as usize)?;
        let start = slot.text_off.get() as usize;
        // 记录字段来自磁盘，不信任它们：溢出就当没有这个词，不 panic。
        let end = start.checked_add(usize::from(slot.text_len))?;
        self.text.get(start..end)
    }

    pub fn logp(&self, id: WordId) -> Option<f32> {
        self.slots
            .get(id as usize)
            .map(|slot| decode_logp(slot.logp_q.get()))
    }

    pub fn word(&self, id: WordId) -> Option<WordRef<'_>> {
        Some(WordRef {
            id,
            text: self.text(id)?,
            logp: self.logp(id)?,
        })
    }

    /// 键 `entry` 第 `pos` 个音节；键更短时为 None。
    /// lookup.rs 的区间收窄查询调用它。
    pub(crate) fn key_syllable(&self, entry: &KeyIndex, pos: usize) -> Option<u16> {
        if pos >= usize::from(entry.key_len) {
            return None;
        }
        // 记录字段来自磁盘，不信任它们：溢出就当越界，不 panic。
        let index = (entry.key_off.get() as usize).checked_add(pos)?;
        self.keys.get(index).map(|s| s.get())
    }

    /// 词 `id` 所在的键（音节 id 序列）。`KIDX` 按键序排、`first_slot` 随之递增，二分找到包含
    /// `id` 的那个键；记录来自磁盘不可信，越界或找不到返回 None，不 panic。
    pub fn key_of(&self, id: WordId) -> Option<Vec<u16>> {
        let index = self
            .index
            .partition_point(|e| e.first_slot.get() <= id)
            .checked_sub(1)?;
        let entry = self.index.get(index)?;
        let end = entry
            .first_slot
            .get()
            .checked_add(u32::from(entry.slot_count.get()))?;
        if id >= end {
            return None;
        }
        Some(self.key_slice(entry)?.iter().map(|s| s.get()).collect())
    }

    pub fn flags(&self, id: WordId) -> Option<u8> {
        self.slots.get(id as usize).map(|slot| slot.flags)
    }

    /// 按 id 升序走过所有词槽，每条带上它的键。记录字段来自磁盘，越界的条目跳过。
    pub fn entries(&self) -> impl Iterator<Item = DictEntry<'_>> {
        self.index.iter().flat_map(move |entry| {
            let key = self.key_slice(entry).unwrap_or(&[]);
            let first = entry.first_slot.get();
            let count = u32::from(entry.slot_count.get());
            (first..first.saturating_add(count)).filter_map(move |id| {
                Some(DictEntry {
                    id,
                    key,
                    text: self.text(id)?,
                    logp: self.logp(id)?,
                    flags: self.flags(id)?,
                })
            })
        })
    }

    fn key_slice(&self, entry: &KeyIndex) -> Option<&[U16]> {
        let start = entry.key_off.get() as usize;
        let end = start.checked_add(usize::from(entry.key_len))?;
        self.keys.get(start..end)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entry::Entry;

    #[test]
    fn entries_walk_every_slot_in_id_order() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("好", "hao", 8000).unwrap(),
            Entry::new("号", "hao", 2000).unwrap(),
            Entry::new("好的", "hao de", 9000).unwrap(),
        ])
        .unwrap();
        let walked: Vec<(u32, Vec<u16>, &str)> = dict
            .entries()
            .map(|e| (e.id, e.key.iter().map(|s| s.get()).collect(), e.text))
            .collect();
        assert_eq!(
            walked,
            vec![
                (0, vec![119], "好"),
                (1, vec![119], "号"),
                (2, vec![119, 63], "好的"),
            ]
        );
        assert!(dict.entries().all(|e| e.flags == 0 && e.logp < 0.0));
    }

    #[test]
    fn key_of_finds_the_key_of_every_slot() {
        let dict = Dictionary::from_entries(vec![
            Entry::new("好", "hao", 8000).unwrap(),
            Entry::new("号", "hao", 2000).unwrap(),
            Entry::new("好的", "hao de", 9000).unwrap(),
        ])
        .unwrap();
        for entry in dict.entries() {
            let key: Vec<u16> = entry.key.iter().map(|s| s.get()).collect();
            assert_eq!(dict.key_of(entry.id), Some(key));
        }
        assert_eq!(dict.key_of(3), None);
        assert_eq!(dict.key_of(u32::MAX), None);
    }
}
