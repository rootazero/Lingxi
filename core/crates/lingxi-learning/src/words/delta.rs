//! 按（音节数，首音节）分桶；槽只在合成为空的可见性切换中释放和复用。
use super::WordKey;
use crate::intern::Interner;
use foldhash::HashMap;
use lingxi_engine::lexicon::{DELTA_USER_TAG, USER_WORD_TAG};
use lingxi_engine::{MAX_SYLLABLES, SyllableSpec};

#[derive(Default)]
pub(super) struct Delta {
    pub(super) slots: Vec<Option<WordKey>>,
    free: Vec<u32>,
    buckets: HashMap<(usize, u16), Vec<u32>>,
}

impl Delta {
    pub(super) fn trim_full_slots(&mut self, cap: usize) {
        if self.slots.len() >= cap
            && self.slots.capacity() > self.slots.len() + self.slots.len() / 4
        {
            self.slots.shrink_to_fit();
        }
    }
    pub fn is_empty(&self) -> bool {
        self.slots.len() == self.free.len()
    }
    pub fn will_reuse(&self) -> bool {
        !self.free.is_empty()
    }
    pub fn keys(&self) -> impl Iterator<Item = &WordKey> {
        self.slots.iter().flatten()
    }
    pub fn key(&self, id: u32) -> Option<&WordKey> {
        if id & USER_WORD_TAG != 0 || id & DELTA_USER_TAG == 0 {
            return None;
        }
        self.slots.get((id & !DELTA_USER_TAG) as usize)?.as_ref()
    }
    pub fn insert(&mut self, key: WordKey) -> Option<u32> {
        let first = *key.syllables.first()?;
        let slot = match self.free.pop() {
            Some(slot) => slot,
            None => {
                let slot = u32::try_from(self.slots.len())
                    .ok()
                    .filter(|&s| s < DELTA_USER_TAG)?;
                self.slots.push(None);
                slot
            }
        };
        self.buckets
            .entry((key.syllables.len(), first))
            .or_default()
            .push(slot);
        *self.slots.get_mut(slot as usize)? = Some(key);
        Some(DELTA_USER_TAG | slot)
    }
    pub fn remove(&mut self, id: u32) {
        let slot = id & !DELTA_USER_TAG;
        let Some(key) = self.slots.get_mut(slot as usize).and_then(Option::take) else {
            return;
        };
        let bucket_key = (key.syllables.len(), key.syllables[0]);
        if let Some(bucket) = self.buckets.get_mut(&bucket_key) {
            bucket.retain(|&s| s != slot);
            if bucket.is_empty() {
                self.buckets.remove(&bucket_key);
            }
        }
        self.free.push(slot);
    }
    pub fn lookup(&self, specs: &[SyllableSpec], interner: &Interner) -> Vec<u32> {
        let Some(first) = specs.first() else {
            return Vec::new();
        };
        if specs.len() > MAX_SYLLABLES {
            return Vec::new();
        }
        let mut result = Vec::new();
        for syllable in first.lo..=first.hi {
            let Some(bucket) = self.buckets.get(&(specs.len(), syllable)) else {
                continue;
            };
            for &slot in bucket {
                let id = DELTA_USER_TAG | slot;
                if self.key(id).is_some_and(|key| {
                    interner.text(key.text).is_some()
                        && specs
                            .iter()
                            .zip(key.syllables.iter())
                            .all(|(s, &k)| s.contains(k))
                }) {
                    result.push(id);
                }
            }
        }
        result.sort_unstable();
        result
    }
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        for key in self.slots.iter_mut().flatten() {
            if let Some(&text) = map.get(&key.text) {
                key.text = text;
            }
        }
    }
}
