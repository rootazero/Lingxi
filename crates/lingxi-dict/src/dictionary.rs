//! 词库结构与按 id 取词。查询在 `lookup.rs`（Task 9），构建在 `build.rs`。
use lingxi_format::le::U16;
use lingxi_format::quant::decode_logp;
use lingxi_format::{Table, Text};

use crate::record::{KeyIndex, Slot, WordId};

pub struct Dictionary {
    // 由 `key_syllable`（Task 9 lookup.rs 的区间收窄查询）读取；本任务内尚无调用点。
    #[allow(dead_code)]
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
        self.text.get(start..start + usize::from(slot.text_len))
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
    /// Task 9（lookup.rs）的区间收窄查询会调用它；本任务尚无调用点，故显式 allow。
    #[allow(dead_code)]
    pub(crate) fn key_syllable(&self, entry: &KeyIndex, pos: usize) -> Option<u16> {
        if pos >= usize::from(entry.key_len) {
            return None;
        }
        self.keys
            .get(entry.key_off.get() as usize + pos)
            .map(|s| s.get())
    }
}
