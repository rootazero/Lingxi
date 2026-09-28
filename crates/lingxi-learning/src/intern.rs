//! 字符串驻留（spec §8.2）：文本 → u32 id，一张 foldhash 表。学习数据一律以文本为键，内存表存 id。
//! 每个文本只分配一次：查找表与按 id 取文本的数组共享同一个 `Rc<str>`。
//! 表项释放后在本次上屏末尾回收，槽可供后续文本复用。
use std::rc::Rc;

use foldhash::HashMap;

use crate::constants::INTERN_PENDING_CAPACITY;

#[derive(Debug, Default)]
pub struct Interner {
    ids: HashMap<Rc<str>, u32>,
    texts: Vec<Option<Rc<str>>>,
    references: Vec<u32>,
    free: Vec<u32>,
    pending: Vec<u32>,
}

impl Interner {
    /// 已有返回原 id，否则分配下一个；id 用尽（超过 u32）时返回 None，调用方丢弃该文本。
    pub fn intern(&mut self, text: &str) -> Option<u32> {
        if let Some(&id) = self.ids.get(text) {
            return Some(id);
        }
        let id = if let Some(id) = self.free.pop() {
            id
        } else {
            u32::try_from(self.texts.len()).ok()?
        };
        let shared: Rc<str> = Rc::from(text);
        if let Some(slot) = self.texts.get_mut(id as usize) {
            *slot = Some(Rc::clone(&shared));
        } else {
            // 满容量长跑会继续增加活跃文本；大数组按 1K 槽增长，避免 Vec 翻倍后
            // 为尚未出现的数万个文本预留槽与引用计数。
            if self.texts.len() >= 65_536 && self.texts.len() == self.texts.capacity() {
                self.texts.reserve_exact(1_024);
            }
            if self.references.len() >= 65_536
                && self.references.len() == self.references.capacity()
            {
                self.references.reserve_exact(1_024);
            }
            self.texts.push(Some(Rc::clone(&shared)));
            self.references.push(0);
        }
        self.ids.insert(shared, id);
        self.pending.push(id);
        Some(id)
    }

    /// 给一处活跃表引用计数；无效或空槽返回 false。
    pub fn retain(&mut self, id: u32) -> bool {
        let Some(references) = self.references.get_mut(id as usize) else {
            return false;
        };
        if self.texts[id as usize].is_none() || *references == u32::MAX {
            return false;
        }
        *references += 1;
        true
    }

    /// 释放一处表引用；零引用槽在上屏末尾回收。
    pub fn release(&mut self, id: u32) -> bool {
        let Some(references) = self.references.get_mut(id as usize) else {
            return false;
        };
        if self.texts[id as usize].is_none() || *references == 0 {
            return false;
        }
        *references -= 1;
        if *references == 0 {
            self.pending.push(id);
        }
        true
    }

    /// 临时 id 已处理完后调用；不扫描活跃表。
    pub fn reclaim(&mut self) {
        // 各表可能以哈希遍历顺序释放，回收前排序使后续 LIFO 槽复用确定。
        self.pending.sort_unstable();
        for id in self.pending.drain(..) {
            let slot = &mut self.texts[id as usize];
            if self.references[id as usize] == 0
                && let Some(text) = slot.take()
            {
                self.ids.remove(&text);
                self.free.push(id);
            }
        }
        if self.pending.capacity() > INTERN_PENDING_CAPACITY {
            self.pending.shrink_to(INTERN_PENDING_CAPACITY);
        }
    }

    pub fn stats(&self) -> (usize, usize, usize) {
        (self.ids.len(), self.texts.len(), self.free.len())
    }

    /// 只查不建（打分路径用，不让查询撑大驻留表）。
    pub fn get(&self, text: &str) -> Option<u32> {
        self.ids.get(text).copied()
    }

    pub fn text(&self, id: u32) -> Option<&str> {
        self.texts.get(id as usize)?.as_deref()
    }

    pub fn len(&self) -> usize {
        self.texts.len()
    }

    pub fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }

    /// 只保留 `live` 里的 id（去重、按旧 id 升序重新编号）；返回新表与 旧 id → 新 id 映射。
    /// 不存在的旧 id 被忽略。
    pub fn compacted(&self, live: &[u32]) -> (Interner, HashMap<u32, u32>) {
        let mut sorted = live.to_vec();
        sorted.sort_unstable();
        sorted.dedup();
        let mut fresh = Interner::default();
        let mut map = HashMap::default();
        for old in sorted {
            let Some(text) = self.text(old) else {
                continue;
            };
            if let Some(new) = fresh.intern(text) {
                fresh.references[new as usize] = self.references[old as usize];
                map.insert(old, new);
            }
        }
        (fresh, map)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bulk_reclaim_releases_pending_scratch_without_changing_live_ids() {
        let mut interner = Interner::default();
        for i in 0..50_000 {
            let id = interner.intern(&format!("词{i}")).unwrap();
            assert!(interner.retain(id));
        }
        interner.reclaim();
        println!(
            "pending scratch: len={} capacity={} bytes={}",
            interner.pending.len(),
            interner.pending.capacity(),
            interner.pending.capacity() * std::mem::size_of::<u32>()
        );
        assert!(interner.pending.capacity() <= 1_024);
        assert_eq!(interner.stats(), (50_000, 50_000, 0));
        assert_eq!(interner.get("词49999"), Some(49_999));
        assert!(interner.release(49_999));
        interner.reclaim();
        assert_eq!(interner.intern("替换"), Some(49_999));
        assert_eq!(interner.text(0), Some("词0"));
    }

    #[test]
    fn intern_is_idempotent_and_dense() {
        let mut interner = Interner::default();
        assert!(interner.is_empty());
        assert_eq!(interner.intern("我"), Some(0));
        assert_eq!(interner.intern("爱"), Some(1));
        assert_eq!(interner.intern("我"), Some(0));
        assert_eq!(interner.len(), 2);
        assert_eq!(interner.text(1), Some("爱"));
        assert_eq!(interner.text(2), None);
    }

    #[test]
    fn get_never_allocates() {
        let mut interner = Interner::default();
        interner.intern("我");
        assert_eq!(interner.get("我"), Some(0));
        assert_eq!(interner.get("你"), None);
        assert_eq!(interner.len(), 1);
    }

    #[test]
    fn compacted_keeps_only_live_texts_in_old_id_order() {
        let mut interner = Interner::default();
        for text in ["甲", "乙", "丙", "丁"] {
            interner.intern(text);
        }
        let (fresh, map) = interner.compacted(&[3, 1, 3, 9]);
        assert_eq!(fresh.len(), 2);
        assert_eq!(fresh.text(0), Some("乙"));
        assert_eq!(fresh.text(1), Some("丁"));
        assert_eq!(
            (map.get(&1), map.get(&3), map.get(&0)),
            (Some(&0), Some(&1), None)
        );
        assert!(!map.contains_key(&9));
    }

    #[test]
    fn references_delay_reuse_until_every_key_position_is_released() {
        let mut interner = Interner::default();
        let id = interner.intern("前词").unwrap();
        assert!(interner.retain(id));
        assert!(interner.retain(id)); // 同一三元键中重复出现两次。
        assert!(interner.release(id));
        interner.reclaim();
        assert_eq!(interner.text(id), Some("前词"));
        assert_eq!(interner.intern("后词"), Some(id + 1));
        assert!(interner.retain(id + 1));
        assert!(interner.release(id));
        interner.reclaim();
        assert_eq!(interner.get("前词"), None);
        assert_eq!(interner.intern("新词"), Some(id));
        assert_eq!(interner.text(id), Some("新词"));
        assert!(!interner.release(id));
        assert!(!interner.retain(u32::MAX));
        assert!(!interner.release(u32::MAX));
    }
}
