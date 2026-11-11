//! Count evidence with legacy logical-tick decay and optional calendar decay.
use foldhash::HashMap;

use crate::calendar::DatedMass;
use crate::constants::EVICT_BATCH_DIVISOR;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Heat {
    pub heat: f32,
    pub last_tick: u32,
}

/// `heat · 2^(−(tick − last_tick) / H)`; tick early than last_tick has age 0,
/// and a non-positive or non-finite H disables decay.
pub fn decay(heat: f32, last_tick: u32, tick: u32, half_life: f32) -> f32 {
    if half_life.is_nan() || half_life.is_infinite() || half_life <= 0.0 {
        return heat;
    }
    let age = tick.saturating_sub(last_tick) as f32;
    heat * (-age / half_life).exp2()
}

/// Put the lowest `n` entries first, ordered by heat then key.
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

#[derive(Clone, Copy, Debug, PartialEq)]
struct Count {
    mass: DatedMass,
    last_tick: u32,
}

#[derive(Debug, Default)]
pub struct Counts {
    day: Option<u32>,
    tick: u32,
    counts: HashMap<u32, Count>,
}

impl Counts {
    /// Move legacy tick evidence to the first supplied calendar day. Later days
    /// are lazy: each mass is folded only when it is read or receives evidence.
    pub fn set_day(&mut self, day: u32, tick: u32, legacy_half_life: f32) {
        let next = self.day.map_or(day, |old| old.max(day));
        if self.day.is_none() {
            for count in self.counts.values_mut() {
                let baseline = decay(
                    count.mass.value(None) as f32,
                    count.last_tick,
                    tick,
                    legacy_half_life,
                ) as f64;
                count.mass = DatedMass::new(baseline, Some(next)).unwrap_or_default();
                count.last_tick = tick;
            }
        }
        self.day = Some(next);
        self.tick = tick;
    }

    pub(crate) fn dated_rows(&self) -> impl Iterator<Item = (u32, f64, Option<u32>, u32)> + '_ {
        self.counts
            .iter()
            .map(|(&id, count)| (id, count.mass.value(self.day), self.day, count.last_tick))
    }

    pub(crate) fn insert_dated(&mut self, id: u32, mass: DatedMass, last_tick: u32) {
        self.counts.insert(id, Count { mass, last_tick });
    }

    pub fn is_dated(&self) -> bool {
        self.day.is_some()
    }

    fn current_heat(&self, count: Count, tick: u32, half_life: f32) -> f32 {
        match self.day {
            Some(day) => count.mass.value(Some(day)) as f32,
            None => decay(
                count.mass.value(None) as f32,
                count.last_tick,
                tick,
                half_life,
            ),
        }
    }

    pub fn len(&self) -> usize {
        self.counts.len()
    }

    pub fn is_empty(&self) -> bool {
        self.counts.is_empty()
    }

    pub fn get(&self, id: u32) -> Option<Heat> {
        self.counts.get(&id).map(|count| Heat {
            heat: self.current_heat(*count, self.tick, f32::INFINITY),
            last_tick: count.last_tick,
        })
    }

    /// Current heat; an unknown text has heat zero.
    pub fn heat_now(&self, id: u32, tick: u32, half_life: f32) -> f32 {
        self.counts
            .get(&id)
            .map_or(0.0, |count| self.current_heat(*count, tick, half_life))
    }

    /// Add legacy evidence at a logical tick.
    pub fn add(&mut self, id: u32, amount: f32, tick: u32, half_life: f32) {
        if !amount.is_finite() || amount < 0.0 {
            return;
        }
        let now = self.heat_now(id, tick, half_life);
        let Some(mass) = DatedMass::new((now + amount) as f64, None) else {
            return;
        };
        self.counts.insert(
            id,
            Count {
                mass,
                last_tick: tick,
            },
        );
        self.tick = tick;
    }

    /// Add evidence at the current injected calendar day.
    pub fn add_dated(&mut self, id: u32, amount: f32) {
        if !amount.is_finite() || amount < 0.0 {
            return;
        }
        let count = self.counts.entry(id).or_insert(Count {
            mass: DatedMass::default(),
            last_tick: self.tick,
        });
        count.mass.add(amount as f64, self.day);
        count.last_tick = self.tick;
    }

    /// Loading path. Invalid or negative masses are rejected and do not enter
    /// the authoritative table.
    pub fn insert(&mut self, id: u32, heat: Heat) -> bool {
        if !heat.heat.is_finite() || heat.heat < 0.0 {
            return false;
        }
        let day = self.day;
        let Some(mass) = DatedMass::new(heat.heat as f64, day) else {
            return false;
        };
        self.counts.insert(
            id,
            Count {
                mass,
                last_tick: heat.last_tick,
            },
        );
        true
    }

    /// Iterate the one authoritative identity. Dated rows expose their current
    /// effective mass for the legacy row projection.
    pub fn iter(&self) -> impl Iterator<Item = (u32, Heat)> + '_ {
        self.counts.iter().map(|(&id, &count)| {
            (
                id,
                Heat {
                    heat: self.current_heat(count, self.tick, f32::INFINITY),
                    last_tick: count.last_tick,
                },
            )
        })
    }

    pub fn remove(&mut self, id: u32) -> Option<Heat> {
        self.counts.remove(&id).map(|count| Heat {
            heat: self.current_heat(count, self.tick, f32::INFINITY),
            last_tick: count.last_tick,
        })
    }

    pub fn clear(&mut self) {
        self.counts.clear();
    }

    /// Evict the coldest current evidence down to the batch target.
    pub fn evict_over(&mut self, cap: usize, tick: u32, half_life: f32) -> Vec<u32> {
        if self.counts.len() <= cap {
            self.trim_if_bloated();
            return Vec::new();
        }
        let target = cap - cap / EVICT_BATCH_DIVISOR;
        let excess = self.counts.len() - target;
        let mut ranked: Vec<(f32, u32)> = self
            .counts
            .iter()
            .map(|(&id, &count)| (self.current_heat(count, tick, half_life), id))
            .collect();
        lowest_first(&mut ranked, excess);
        let evicted: Vec<u32> = ranked.into_iter().take(excess).map(|(_, id)| id).collect();
        for id in &evicted {
            self.counts.remove(id);
        }
        self.trim_if_bloated();
        evicted
    }

    fn trim_if_bloated(&mut self) {
        if self.counts.capacity() > self.len().saturating_mul(2) {
            self.counts.shrink_to_fit();
        }
    }

    /// Remap the sole identity during interner compaction.
    pub fn remap(&mut self, map: &HashMap<u32, u32>) {
        let old = std::mem::take(&mut self.counts);
        self.counts = old
            .into_iter()
            .filter_map(|(id, count)| Some((*map.get(&id)?, count)))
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
        assert_eq!(decay(4.0, 100, 50, 200.0), 4.0);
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
        counts.counts.reserve(100_000);
        for id in 0..50_000 {
            counts.insert(
                id,
                Heat {
                    heat: 1.0,
                    last_tick: 0,
                },
            );
        }
        assert!(counts.counts.capacity() > counts.len() * 2);
        assert!(counts.evict_over(50_000, 0, 200.0).is_empty());
        assert!(counts.counts.capacity() <= counts.len() * 2);
        assert_eq!(counts.len(), 50_000);
    }

    #[test]
    fn eviction_uses_decayed_heat_and_breaks_ties_by_id() {
        let mut counts = Counts::default();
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

    #[test]
    fn remap_keeps_the_authoritative_dated_mass_in_sync() {
        let mut counts = Counts::default();
        counts.set_day(0, 0, 200.0);
        counts.add_dated(1, 2.0);
        let map: HashMap<u32, u32> = [(1, 7)].into_iter().collect();
        counts.remap(&map);
        assert_eq!(counts.get(1), None);
        assert!(counts.get(7).is_some());
        assert!((counts.heat_now(7, 0, 200.0) - 2.0).abs() < 1e-6);
        assert_eq!(counts.heat_now(1, 0, 200.0), 0.0);
        assert_eq!(counts.iter().count(), 1);
        assert!(counts.remove(7).is_some());
        assert!(counts.is_empty());
        assert_eq!(counts.heat_now(7, 0, 200.0), 0.0);
    }

    #[test]
    fn dated_mass_rejects_non_finite_and_negative_values() {
        for heat in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY, -1.0] {
            assert!(!Counts::default().insert(1, Heat { heat, last_tick: 0 }));
        }
    }
}
