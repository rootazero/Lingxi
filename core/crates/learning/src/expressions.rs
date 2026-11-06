//! Canonical source and bounded exact-key indexes. Saturated confirmation replaces one coldest slot.
use std::cmp::Reverse;
use std::collections::BTreeSet;

use engine::{PersonalExpression, SyllableSpec, syllable};
use foldhash::HashMap;

use crate::constants::{MAX_PERSONAL_EXPRESSIONS, PERSONAL_EXPRESSION_RESULTS};

// A separate range within local delta user IDs; legacy delta slots remain untouched.
const DERIVED_TAG: u32 = 0x6000_0000;
type Rank = (Reverse<u32>, Reverse<u32>, String, Vec<u16>, u32);

#[derive(Default)]
pub struct Expressions {
    slots: Vec<Option<PersonalExpression>>,
    free: Vec<u32>,
    identities: HashMap<(Vec<u16>, String), u32>,
    buckets: HashMap<Vec<u16>, BTreeSet<Rank>>,
    // Derived short-word ranges visit only indexed keys of the requested length/first syllable.
    short_keys: HashMap<(usize, u16), BTreeSet<Vec<u16>>>,
    ranked: BTreeSet<Rank>,
    full: bool,
    epoch: u32,
}

pub fn valid(text: &str, syllables: &[u16]) -> bool {
    (2..=16).contains(&syllables.len())
        && text.len() <= 64
        && text.chars().count() == syllables.len()
        && text.chars().all(format::ai_contract::is_han)
        && syllables.iter().all(|&id| syllable(id).is_some())
}

fn rank(row: &PersonalExpression, slot: u32) -> Rank {
    (
        Reverse(row.uses),
        Reverse(row.last_tick),
        row.text.clone(),
        row.syllables.clone(),
        slot,
    )
}

impl Expressions {
    pub fn len(&self) -> usize {
        self.identities.len()
    }
    pub fn is_empty(&self) -> bool {
        self.identities.is_empty()
    }
    pub fn epoch(&self) -> u32 {
        self.epoch
    }
    pub fn rows(&self) -> impl Iterator<Item = &PersonalExpression> {
        self.slots.iter().flatten()
    }
    pub fn has_statistics(&self) -> bool {
        self.rows().any(|r| r.uses != 0 || r.last_tick != 0)
    }

    pub fn find(&self, syllables: &[u16], text: &str) -> Option<PersonalExpression> {
        let slot = self
            .identities
            .get(&(syllables.to_vec(), text.to_string()))?;
        self.slots.get(*slot as usize)?.clone()
    }

    pub fn query(&self, syllables: &[u16]) -> Vec<PersonalExpression> {
        self.buckets
            .get(syllables)
            .into_iter()
            .flatten()
            .take(PERSONAL_EXPRESSION_RESULTS)
            .filter_map(|r| self.slots[r.4 as usize].clone())
            .collect()
    }

    pub fn confirm(&mut self, text: &str, syllables: &[u16], tick: u32) {
        if !valid(text, syllables) {
            return;
        }
        let identity = (syllables.to_vec(), text.to_string());
        if let Some(&slot) = self.identities.get(&identity) {
            let Some(row) = self.slots[slot as usize].as_mut() else {
                return;
            };
            let Some(bucket) = self.buckets.get_mut(syllables) else {
                return;
            };
            let old = rank(row, slot);
            self.ranked.remove(&old);
            bucket.remove(&old);
            row.uses = row.uses.saturating_add(1);
            row.last_tick = tick;
            let new = rank(row, slot);
            bucket.insert(new.clone());
            self.ranked.insert(new);
            self.epoch = self.epoch.wrapping_add(1);
            return;
        }
        if self.len() >= MAX_PERSONAL_EXPRESSIONS {
            // Eligibility was checked before touching the source; the rank index avoids a scan.
            self.evict_coldest();
            self.full = true;
        }
        self.insert(PersonalExpression {
            text: text.into(),
            syllables: syllables.into(),
            uses: 1,
            last_tick: tick,
        });
    }

    pub fn insert(&mut self, row: PersonalExpression) -> bool {
        if !valid(&row.text, &row.syllables) {
            return false;
        }
        let identity = (row.syllables.clone(), row.text.clone());
        if self.identities.contains_key(&identity) {
            return false;
        }
        if self.len() >= MAX_PERSONAL_EXPRESSIONS {
            return false;
        }
        let slot = self.free.pop().unwrap_or_else(|| {
            let slot = self.slots.len() as u32;
            self.slots.push(None);
            slot
        });
        let order = rank(&row, slot);
        if row.syllables.len() <= engine::MAX_SYLLABLES {
            self.short_keys
                .entry((row.syllables.len(), row.syllables[0]))
                .or_default()
                .insert(row.syllables.clone());
        }
        self.buckets
            .entry(row.syllables.clone())
            .or_default()
            .insert(order.clone());
        self.ranked.insert(order);
        self.identities.insert(identity, slot);
        self.slots[slot as usize] = Some(row);
        self.epoch = self.epoch.wrapping_add(1);
        true
    }

    /// Leave bounded headroom after saturated admission, at an explicit maintenance boundary.
    pub fn maintain(&mut self) -> bool {
        if !self.full {
            return false;
        }
        for _ in 0..(MAX_PERSONAL_EXPRESSIONS / 100).max(1) {
            self.evict_coldest();
        }
        self.full = false;
        self.epoch = self.epoch.wrapping_add(1);
        true
    }

    fn evict_coldest(&mut self) {
        let Some(order) = self.ranked.pop_last() else {
            return;
        };
        let Some(row) = self.slots[order.4 as usize].take() else {
            return;
        };
        self.identities.remove(&(row.syllables.clone(), row.text));
        if let Some(bucket) = self.buckets.get_mut(&row.syllables) {
            bucket.remove(&order);
            if bucket.is_empty() {
                self.buckets.remove(&row.syllables);
                let key = (row.syllables.len(), row.syllables[0]);
                if let Some(keys) = self.short_keys.get_mut(&key) {
                    keys.remove(&row.syllables);
                    if keys.is_empty() {
                        self.short_keys.remove(&key);
                    }
                }
            }
        }
        self.free.push(order.4);
    }

    pub fn clear(&mut self) {
        let epoch = self.epoch.wrapping_add(1);
        *self = Self {
            epoch,
            ..Self::default()
        };
    }

    pub fn clear_statistics(&mut self) {
        if self.is_empty() {
            return;
        }
        self.ranked.clear();
        self.buckets.clear();
        for (slot, row) in self.slots.iter_mut().enumerate() {
            let Some(row) = row else {
                continue;
            };
            row.uses = 0;
            row.last_tick = 0;
            let order = rank(row, slot as u32);
            self.buckets
                .entry(row.syllables.clone())
                .or_default()
                .insert(order.clone());
            self.ranked.insert(order);
        }
        self.epoch = self.epoch.wrapping_add(1);
    }

    pub fn lookup(&self, specs: &[SyllableSpec]) -> Vec<u32> {
        let Some(first) = specs.first() else {
            return Vec::new();
        };
        if specs.len() > engine::MAX_SYLLABLES {
            return Vec::new();
        }
        if specs.iter().any(|s| s.lo != s.hi) {
            let mut result = Vec::new();
            for syllable in first.lo..=first.hi {
                let Some(keys) = self.short_keys.get(&(specs.len(), syllable)) else {
                    continue;
                };
                for key in keys {
                    if !specs.iter().zip(key).all(|(spec, &id)| spec.contains(id)) {
                        continue;
                    }
                    if let Some(bucket) = self.buckets.get(key) {
                        result.extend(
                            bucket
                                .iter()
                                .take(PERSONAL_EXPRESSION_RESULTS)
                                .map(|r| DERIVED_TAG | r.4),
                        );
                    }
                }
            }
            return result;
        }
        let key: Vec<_> = specs.iter().map(|s| s.lo).collect();
        self.buckets
            .get(&key)
            .into_iter()
            .flatten()
            .take(PERSONAL_EXPRESSION_RESULTS)
            .map(|r| DERIVED_TAG | r.4)
            .collect()
    }

    pub fn get(&self, id: u32) -> Option<&PersonalExpression> {
        if id & DERIVED_TAG != DERIVED_TAG {
            return None;
        }
        self.slots.get((id & !DERIVED_TAG) as usize)?.as_ref()
    }
}
