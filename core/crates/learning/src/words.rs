//! 用户词源表、只读快照与有界增量。上屏只应用受影响词的可见性；显式维护才打包快照。
use std::cmp::Ordering;
use std::hash::{Hash, Hasher};
use std::ops::Deref;

use engine::lexicon::DELTA_USER_TAG;
use engine::{
    Dictionary, Entry, MAX_SYLLABLES, MAX_TEXT_BYTES, SyllableSpec, UserLexicon, syllable,
};
use foldhash::{HashMap, HashSet};

use crate::config::LearnerConfig;
use crate::constants::EVICT_BATCH_DIVISOR;
use crate::counts::{Counts, lowest_first};
use crate::intern::Interner;

mod delta;
use delta::Delta;
mod tombstones;
use tombstones::Tombstones;
#[cfg(test)]
mod tests;

/// 用户词的键：文本（驻留 id）与规范音节。同字不同音是两个词。
#[derive(Clone, Copy, Debug)]
pub struct SyllableKey {
    values: [u16; MAX_SYLLABLES],
    len: u8,
}

impl SyllableKey {
    pub fn try_from_slice(values: &[u16]) -> Option<Self> {
        if values.len() > MAX_SYLLABLES {
            return None;
        }
        let mut stored = [0; MAX_SYLLABLES];
        stored[..values.len()].copy_from_slice(values);
        Some(Self {
            values: stored,
            len: values.len() as u8,
        })
    }

    pub fn as_slice(&self) -> &[u16] {
        &self.values[..usize::from(self.len)]
    }
}

impl Deref for SyllableKey {
    type Target = [u16];

    fn deref(&self) -> &Self::Target {
        self.as_slice()
    }
}

impl PartialEq for SyllableKey {
    fn eq(&self, other: &Self) -> bool {
        self.as_slice() == other.as_slice()
    }
}

impl Eq for SyllableKey {}

impl Hash for SyllableKey {
    fn hash<H: Hasher>(&self, state: &mut H) {
        self.as_slice().hash(state);
    }
}

impl PartialOrd for SyllableKey {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for SyllableKey {
    fn cmp(&self, other: &Self) -> Ordering {
        self.as_slice().cmp(other.as_slice())
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct WordKey {
    pub text: u32,
    pub syllables: SyllableKey,
}

pub fn valid_word(syllables: &[u16], text: &str) -> bool {
    !syllables.is_empty()
        && syllables.len() <= MAX_SYLLABLES
        && syllables.iter().all(|&s| syllable(s).is_some())
        && !text.is_empty()
        && text.len() <= MAX_TEXT_BYTES
}

#[derive(Clone, Copy, Debug)]
struct WordState {
    tick: u32,
    visible: Option<u32>,
}

#[derive(Default)]
pub struct UserWords {
    words: HashMap<WordKey, WordState>,
    dict: Option<Dictionary>,
    delta: Delta,
    tombstones: Tombstones,
    dirty: HashSet<WordKey>,
    retired: Vec<u32>,
    visible_len: usize,
    epoch: u32,
}

impl UserWords {
    /// 单测观测增量有效项、已分配槽和快照墓碑的瞬时数量。
    #[cfg(test)]
    pub(crate) fn index_stats(&self) -> (usize, usize, usize) {
        (
            self.delta.keys().count(),
            self.delta.slots.len(),
            self.tombstones.len(),
        )
    }

    pub fn len(&self) -> usize {
        self.words.len()
    }
    pub fn is_empty(&self) -> bool {
        self.words.is_empty()
    }
    pub fn has_visible(&self) -> bool {
        self.visible_len != 0
    }

    /// 已有同音同字词不改建词 tick，但重新检查它的热度（手动复活）。
    pub fn insert(&mut self, key: WordKey, tick: u32) -> bool {
        self.dirty.insert(key.clone());
        if self.words.contains_key(&key) {
            return false;
        }
        self.words.insert(
            key,
            WordState {
                tick,
                visible: None,
            },
        );
        true
    }

    pub fn iter(&self) -> impl Iterator<Item = (&WordKey, u32)> + '_ {
        self.words.iter().map(|(key, state)| (key, state.tick))
    }
    pub fn dict(&self) -> Option<&Dictionary> {
        self.dict.as_ref()
    }
    pub fn epoch(&self) -> u32 {
        self.epoch
    }
    pub fn is_pending(&self) -> bool {
        !self.dirty.is_empty() || !self.retired.is_empty()
    }

    /// 压缩驻留表时，快照与尚待隐藏的增量词也必须保留。
    pub fn book_keys(&self, interner: &Interner) -> Vec<WordKey> {
        let mut keys: Vec<_> = self
            .dict
            .iter()
            .flat_map(|d| {
                d.entries().filter_map(|e| {
                    Some(WordKey {
                        text: interner.get(e.text)?,
                        syllables: SyllableKey::try_from_slice(&d.key_of(e.id)?)?,
                    })
                })
            })
            .chain(self.delta.keys().cloned())
            .collect();
        keys.sort();
        keys.dedup();
        keys
    }

    /// 仅热度越限时扫描一次源表，将失去热度的文本的全部读音排队隐藏。
    pub fn mark_evicted_counts(&mut self, ids: &mut [u32]) {
        if ids.is_empty() {
            return;
        }
        ids.sort_unstable();
        for key in self.words.keys() {
            if ids.binary_search(&key.text).is_ok() {
                self.dirty.insert(key.clone());
            }
        }
    }

    /// persist 可以扫描源表，但只记录变化；当前合成持有的 id 仍可解析。
    pub fn mark_if_changed(&mut self, heat: impl Fn(u32) -> f32, hide: f32, interner: &Interner) {
        for (key, state) in &self.words {
            let wanted = heat(key.text) >= hide
                && interner
                    .text(key.text)
                    .is_some_and(|text| valid_word(&key.syllables, text));
            if wanted != state.visible.is_some() {
                self.dirty.insert(key.clone());
            }
        }
    }

    /// 仅能在合成为空时调用。删除先推进 epoch，再释放槽；复用曾发布的槽也推进 epoch。
    /// 新增未复用槽不影响已有 id。返回是否有旧 id 失效（含曾发布槽的复用）。
    pub fn apply_visibility(
        &mut self,
        counts: &Counts,
        tick: u32,
        config: &LearnerConfig,
        interner: &mut Interner,
    ) -> bool {
        let mut invalidated = false;
        // 隐藏顺序决定 delta 空闲槽顺序，不能继承哈希表遍历顺序。
        self.retired.sort_unstable();
        for id in std::mem::take(&mut self.retired) {
            self.hide(id, interner);
            invalidated = true;
        }
        let mut dirty: Vec<_> = self.dirty.drain().collect();
        dirty.sort(); // 同一批次槽分配保持确定性。
        for key in dirty {
            let Some(state) = self.words.get(&key) else {
                continue;
            };
            let old = state.visible;
            let wanted = counts.heat_now(key.text, tick, config.heat_half_life)
                >= config.user_word_hide_heat
                && interner
                    .text(key.text)
                    .is_some_and(|text| valid_word(&key.syllables, text));
            let visible = match (old, wanted) {
                (Some(id), false) => {
                    self.hide(id, interner);
                    invalidated = true;
                    None
                }
                (None, true) => {
                    if self.delta.will_reuse() {
                        self.bump_epoch();
                        invalidated = true;
                    }
                    let id = self.delta.insert(key.clone());
                    if id.is_some() {
                        interner.retain(key.text);
                    }
                    self.visible_len += usize::from(id.is_some());
                    id
                }
                _ => old,
            };
            if let Some(state) = self.words.get_mut(&key) {
                state.visible = visible;
            }
        }
        self.delta.trim_full_slots(config.max_user_words);
        invalidated
    }

    fn bump_epoch(&mut self) {
        self.epoch = self.epoch.wrapping_add(1);
    }

    /// 学习统计被清除后调用：源表（词、读音、建词 tick）与墓碑都未变，但热度视图已失效，
    /// 引擎缓存的用户词解析必须重读，所以推进 epoch。可见性与词 id 都不动。
    /// （trait 本阶段不加新方法；用现有 `user_words_epoch` 语义表达失效。）
    pub(crate) fn invalidate_for_statistics_clear(&mut self) {
        self.bump_epoch();
    }

    fn hide(&mut self, id: u32, interner: &mut Interner) {
        self.bump_epoch();
        if id & DELTA_USER_TAG != 0 {
            if let Some(key) = self.delta.key(id) {
                interner.release(key.text);
            }
            self.delta.remove(id);
        } else {
            self.tombstones.insert(id);
        }
        self.visible_len = self.visible_len.saturating_sub(1);
    }

    pub fn lookup_delta(&self, specs: &[SyllableSpec], interner: &Interner) -> Vec<u32> {
        self.delta.lookup(specs, interner)
    }

    pub fn snapshot_visible(&self, id: u32) -> bool {
        id < DELTA_USER_TAG && !self.tombstones.contains(&id)
    }

    pub fn delta_key(&self, id: u32) -> Option<&WordKey> {
        self.delta.key(id)
    }

    /// 调用者必须保证合成为空，才可替换用户词 id。
    /// 不读时钟、不做 I/O。构建失败保留快照、增量、墓碑及 epoch，可再次维护。
    pub fn maintain_snapshot(
        &mut self,
        interner: &mut Interner,
        heat: impl Fn(u32) -> f32,
        hide: f32,
    ) -> Result<bool, dict::Error> {
        self.maintain_with(interner, heat, hide, Dictionary::from_entries)
    }

    fn maintain_with(
        &mut self,
        interner: &mut Interner,
        heat: impl Fn(u32) -> f32,
        hide: f32,
        build: impl FnOnce(Vec<Entry>) -> Result<Dictionary, dict::Error>,
    ) -> Result<bool, dict::Error> {
        if self.delta.is_empty() && self.tombstones.is_empty() && !self.is_pending() {
            return Ok(false);
        }
        // 只计算目标集合；待隐藏/复活和旧槽在构建成功之前都不变。
        if self.delta.is_empty()
            && self.tombstones.is_empty()
            && self.retired.is_empty()
            && self.words.iter().all(|(key, state)| {
                self.visible_after_pending(key, state, &heat, hide, interner)
                    == state.visible.is_some()
            })
        {
            self.dirty.clear();
            return Ok(false);
        }
        let entries: Vec<_> = self
            .words
            .iter()
            .filter(|(key, state)| self.visible_after_pending(key, state, &heat, hide, interner))
            .filter_map(|(key, _)| {
                Some(Entry {
                    syllables: key.syllables.to_vec(),
                    text: interner.text(key.text)?.to_owned(),
                    weight: 1,
                })
            })
            .collect();
        let visible_len = entries.len();
        let dict = if entries.is_empty() {
            None
        } else {
            Some(build(entries)?)
        };
        self.publish_snapshot(dict, visible_len, interner);
        Ok(true)
    }

    fn visible_after_pending(
        &self,
        key: &WordKey,
        state: &WordState,
        heat: &impl Fn(u32) -> f32,
        hide: f32,
        interner: &Interner,
    ) -> bool {
        if !self.dirty.contains(key) {
            return state.visible.is_some();
        }
        heat(key.text) >= hide
            && interner
                .text(key.text)
                .is_some_and(|text| valid_word(&key.syllables, text))
    }

    fn publish_snapshot(
        &mut self,
        dict: Option<Dictionary>,
        visible_len: usize,
        interner: &mut Interner,
    ) {
        let mut changed = !self.retired.is_empty();
        for (key, state) in &mut self.words {
            let new = dict
                .as_ref()
                .and_then(|d| d.find(&key.syllables, interner.text(key.text)?));
            changed |= new != state.visible;
            state.visible = new;
        }
        for key in self.delta.keys() {
            interner.release(key.text);
        }
        let snapshot_len = dict.as_ref().map_or(0, Dictionary::len);
        self.dict = dict;
        self.delta = Delta::default();
        self.tombstones = Tombstones::with_capacity(snapshot_len);
        self.dirty = HashSet::default();
        self.retired.clear();
        self.visible_len = visible_len;
        if changed {
            self.bump_epoch();
        }
    }

    /// 淘汰只排队隐藏；调用者必须在合成为空时应用，不能在合成中复用槽。
    pub fn evict_over(&mut self, cap: usize, heat: impl Fn(u32) -> f32) -> usize {
        self.evict_over_with(cap, heat, |_| {})
    }

    pub fn evict_over_with(
        &mut self,
        cap: usize,
        heat: impl Fn(u32) -> f32,
        mut release: impl FnMut(u32),
    ) -> usize {
        if self.words.len() <= cap {
            return 0;
        }
        let target = cap - cap / EVICT_BATCH_DIVISOR;
        let excess = self.words.len() - target;
        let mut ranked: Vec<_> = self
            .words
            .keys()
            .map(|key| (heat(key.text), key.clone()))
            .collect();
        lowest_first(&mut ranked, excess);
        for (_, key) in ranked.into_iter().take(excess) {
            if let Some(state) = self.words.remove(&key) {
                self.retired.extend(state.visible);
                release(key.text);
            }
            self.dirty.remove(&key);
        }
        // 长时间无空闲回调时，反复插入/删除会使哈希表因墓碑扩容；批量淘汰后只在
        // 容量超过当前词数两倍时清理，避免每次普通上屏重哈希。
        if self.words.capacity() > self.words.len().saturating_mul(2) {
            self.words.shrink_to_fit();
        }
        excess
    }

    pub fn text_ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.words.keys().map(|key| key.text)
    }

    /// 词 id 与驻留 id 分离，压缩不会改变可见 id 或 epoch。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        self.words = std::mem::take(&mut self.words)
            .into_iter()
            .filter_map(|(mut key, state)| {
                key.text = *map.get(&key.text)?;
                Some((key, state))
            })
            .collect();
        self.dirty = self
            .dirty
            .drain()
            .filter_map(|mut key| {
                key.text = *map.get(&key.text)?;
                Some(key)
            })
            .collect();
        self.delta.remap(map);
    }
}
