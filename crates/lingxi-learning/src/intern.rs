//! 字符串驻留（spec §8.2）：文本 → u32 id，一张 foldhash 表。学习数据一律以文本为键，内存表存 id。
//! 每个文本只分配一次：查找表与按 id 取文本的数组共享同一个 `Rc<str>`。驻留只增不减；被淘汰的
//! 文本由 `compacted` 在落盘后回收（`tables` 负责调用）。
use std::rc::Rc;

use foldhash::HashMap;

#[derive(Debug, Default)]
pub struct Interner {
    ids: HashMap<Rc<str>, u32>,
    texts: Vec<Rc<str>>,
}

impl Interner {
    /// 已有返回原 id，否则分配下一个；id 用尽（超过 u32）时返回 None，调用方丢弃该文本。
    pub fn intern(&mut self, text: &str) -> Option<u32> {
        if let Some(&id) = self.ids.get(text) {
            return Some(id);
        }
        let id = u32::try_from(self.texts.len()).ok()?;
        let shared: Rc<str> = Rc::from(text);
        self.texts.push(Rc::clone(&shared));
        self.ids.insert(shared, id);
        Some(id)
    }

    /// 只查不建（打分路径用，不让查询撑大驻留表）。
    pub fn get(&self, text: &str) -> Option<u32> {
        self.ids.get(text).copied()
    }

    pub fn text(&self, id: u32) -> Option<&str> {
        self.texts.get(id as usize).map(|text| &**text)
    }

    pub fn len(&self) -> usize {
        self.texts.len()
    }

    pub fn is_empty(&self) -> bool {
        self.texts.is_empty()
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
}
