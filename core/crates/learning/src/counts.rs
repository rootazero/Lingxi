//! 计数表（spec §8.2，裁决 R7）：按文本（驻留 id）记 (heat, last_tick)，base 词与用户词都记，热度
//! 只存一份。读时按半衰期折算到当前 tick；写时先折算再累加份数。超限淘汰热度最低者。
use foldhash::HashMap;

use crate::calendar::DatedMass;
use crate::constants::EVICT_BATCH_DIVISOR;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Heat {
    pub heat: f32,
    pub last_tick: u32,
}

/// `heat · 2^(−(tick − last_tick) / H)`；tick 早于 last_tick 按年龄 0 算，H 非正或非有限时不衰减。
pub fn decay(heat: f32, last_tick: u32, tick: u32, half_life: f32) -> f32 {
    if half_life.is_nan() || half_life.is_infinite() || half_life <= 0.0 {
        return heat;
    }
    let age = tick.saturating_sub(last_tick) as f32;
    heat * (-age / half_life).exp2()
}

/// 把最低的 `n` 条移到前面并按热度、键升序排列，保证后续释放与槽复用顺序稳定。
pub fn lowest_first<K: Ord>(ranked: &mut [(f32, K)], n: usize) {
    let n = n.min(ranked.len());
    if n == 0 {
        return;
    }
    let compare = |a: &(f32, K), b: &(f32, K)| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1));
    if n < ranked.len() {
        ranked.select_nth_unstable_by(n - 1, compare);
    }
    ranked[..n].sort_unstable_by(compare);
}

#[derive(Debug, Default)]
pub struct Counts {
    day: Option<u32>,
    dated: HashMap<u32, DatedMass>,
    map: HashMap<u32, Heat>,
}

impl Counts {
    pub fn set_day(&mut self, day: u32, tick: u32, legacy_half_life: f32) {
        let next = self.day.map_or(day, |old| old.max(day));
        if self.day.is_none() {
            for (&id, heat) in &self.map {
                let baseline = decay(heat.heat, heat.last_tick, tick, legacy_half_life) as f64;
                if let Some(mass) = DatedMass::new(baseline, Some(next)) {
                    self.dated.insert(id, mass);
                }
            }
        }
        self.day = Some(next);
    }

    pub fn heat_now_dated(&self, id: u32, half_life: f32) -> f32 {
        self.dated
            .get(&id)
            .map_or(0.0, |mass| mass.value(self.day) as f32)
    }

    pub fn add_dated(&mut self, id: u32, amount: f32, half_life: f32) {
        let entry = self.dated.entry(id).or_default();
        entry.add(amount as f64, self.day);
        self.map.insert(
            id,
            Heat {
                heat: entry.value(self.day) as f32,
                last_tick: self.day.unwrap_or(0),
            },
        );
    }

    pub fn len(&self) -> usize {
        self.map.len()
    }

    pub fn is_empty(&self) -> bool {
        self.map.is_empty()
    }

    pub fn get(&self, id: u32) -> Option<Heat> {
        self.map.get(&id).copied()
    }

    /// 当前热度；没记过为 0。
    pub fn heat_now(&self, id: u32, tick: u32, half_life: f32) -> f32 {
        self.map
            .get(&id)
            .map_or(0.0, |h| decay(h.heat, h.last_tick, tick, half_life))
    }

    /// 先把热度折算到 `tick`，再累加 `amount` 份，`last_tick = tick`。
    pub fn add(&mut self, id: u32, amount: f32, tick: u32, half_life: f32) {
        let now = self.heat_now(id, tick, half_life);
        self.map.insert(
            id,
            Heat {
                heat: now + amount,
                last_tick: tick,
            },
        );
    }

    /// 加载路径：原样放入（同 id 后写的覆盖先写的）。
    pub fn insert(&mut self, id: u32, heat: Heat) {
        self.map.insert(id, heat);
    }

    pub fn iter(&self) -> impl Iterator<Item = (u32, Heat)> + '_ {
        self.map.iter().map(|(&id, &heat)| (id, heat))
    }

    /// 超过 `cap` 时淘汰当前热度最低者，一次淘汰到 `cap − cap / EVICT_BATCH_DIVISOR`；返回被淘汰的 id。
    pub fn evict_over(&mut self, cap: usize, tick: u32, half_life: f32) -> Vec<u32> {
        if self.map.len() <= cap {
            self.trim_if_bloated();
            return Vec::new();
        }
        let target = cap - cap / EVICT_BATCH_DIVISOR;
        let excess = self.map.len() - target;
        let mut ranked: Vec<(f32, u32)> = self
            .map
            .iter()
            .map(|(&id, h)| (decay(h.heat, h.last_tick, tick, half_life), id))
            .collect();
        lowest_first(&mut ranked, excess);
        let evicted: Vec<u32> = ranked.into_iter().take(excess).map(|(_, id)| id).collect();
        for id in &evicted {
            self.map.remove(id);
            self.dated.remove(id);
        }
        self.trim_if_bloated();
        evicted
    }

    fn trim_if_bloated(&mut self) {
        // 墓碑也会让未越条目上限的表翻倍；只在超过两倍时重建。
        if self.map.capacity() > self.map.len().saturating_mul(2) {
            self.map.shrink_to_fit();
        }
    }

    /// 驻留表压缩后的 id 重映射；映射里没有的条目丢弃。
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let old = std::mem::take(&mut self.map);
        self.map = old
            .into_iter()
            .filter_map(|(id, heat)| Some((*map.get(&id)?, heat)))
            .collect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn heat_halves_every_half_life_and_never_grows() {
        assert!((decay(4.0, 0, 200, 200.0) - 2.0).abs() < 1e-6);
        assert!((decay(4.0, 0, 400, 200.0) - 1.0).abs() < 1e-6);
        // tick 早于 last_tick：按年龄 0
        assert_eq!(decay(4.0, 100, 50, 200.0), 4.0);
        // 坏半衰期：不衰减、不出 NaN
        for bad in [0.0, -1.0, f32::NAN, f32::INFINITY] {
            assert_eq!(decay(1.0, 0, 1000, bad), 1.0);
        }
    }

    #[test]
    fn add_folds_the_decay_before_accumulating() {
        let mut counts = Counts::default();
        counts.add(7, 2.0, 0, 200.0);
        counts.add(7, 2.0, 200, 200.0);
        let heat = counts.get(7).unwrap();
        assert!((heat.heat - 3.0).abs() < 1e-6);
        assert_eq!(heat.last_tick, 200);
        assert!((counts.heat_now(7, 400, 200.0) - 1.5).abs() < 1e-6);
        assert_eq!(counts.heat_now(8, 400, 200.0), 0.0);
    }

    #[test]
    fn evicts_the_coldest_down_to_the_cap() {
        let mut counts = Counts::default();
        for (id, heat) in [(0, 5.0), (1, 1.0), (2, 4.0), (3, 2.0), (4, 3.0)] {
            counts.insert(
                id,
                Heat {
                    heat,
                    last_tick: 10,
                },
            );
        }
        let mut evicted = counts.evict_over(3, 10, 200.0);
        evicted.sort_unstable();
        assert_eq!(evicted, [1, 3]);
        assert_eq!(counts.len(), 3);
        assert!(counts.evict_over(3, 10, 200.0).is_empty());
    }

    #[test]
    fn below_cap_reclaims_a_doubled_hash_table() {
        let mut counts = Counts::default();
        counts.map.reserve(100_000);
        for id in 0..50_000 {
            counts.insert(
                id,
                Heat {
                    heat: 1.0,
                    last_tick: 0,
                },
            );
        }
        assert!(counts.map.capacity() > counts.len() * 2);
        assert!(counts.evict_over(50_000, 0, 200.0).is_empty());
        assert!(counts.map.capacity() <= counts.len() * 2);
        assert_eq!(counts.len(), 50_000);
    }

    #[test]
    fn eviction_uses_decayed_heat_and_breaks_ties_by_id() {
        let mut counts = Counts::default();
        // tick 1000、H 100：id 5 与 2 折算后都是 2^−10，id 9 是 8·2^−10，id 1 是 1.0
        counts.insert(
            5,
            Heat {
                heat: 1.0,
                last_tick: 0,
            },
        );
        counts.insert(
            2,
            Heat {
                heat: 1.0,
                last_tick: 0,
            },
        );
        counts.insert(
            9,
            Heat {
                heat: 8.0,
                last_tick: 0,
            },
        );
        counts.insert(
            1,
            Heat {
                heat: 1.0,
                last_tick: 1000,
            },
        );
        let evicted = counts.evict_over(3, 1000, 100.0);
        // 超出 1 条：最冷的 2 与 5 并列，按 id 升序先淘汰 2
        assert_eq!(evicted, [2]);
        assert!(counts.get(5).is_some() && counts.get(9).is_some() && counts.get(1).is_some());
    }

    #[test]
    fn remap_renames_keys_and_drops_unmapped() {
        let mut counts = Counts::default();
        counts.insert(
            1,
            Heat {
                heat: 1.0,
                last_tick: 0,
            },
        );
        counts.insert(
            2,
            Heat {
                heat: 2.0,
                last_tick: 0,
            },
        );
        let map: HashMap<u32, u32> = [(2, 0)].into_iter().collect();
        counts.remap(&map);
        assert_eq!(counts.len(), 1);
        assert_eq!(counts.get(0).map(|h| h.heat), Some(2.0));
    }
}
