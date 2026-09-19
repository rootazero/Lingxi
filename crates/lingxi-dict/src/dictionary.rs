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
}
