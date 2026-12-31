//! Canonical storage in first-admission order. Reused slots never inherit their former position.
use std::collections::BTreeSet;

use engine::{PersonalExpression, SyllableSpec, syllable};
use foldhash::HashMap;

use crate::calendar::DatedMass;
use crate::constants::{MAX_PERSONAL_EXPRESSIONS, PERSONAL_EXPRESSION_RESULTS};

// A separate range within local delta user IDs; legacy delta slots remain untouched.
const DERIVED_TAG: u32 = 0x6000_0000;
type Admission = (u64, u32); // sequence, slot

#[derive(Default)]
pub struct Expressions {
    slots: Vec<Option<PersonalExpression>>,
    masses: Vec<Option<DatedMass>>,
    free: Vec<u32>,
    identities: HashMap<(Vec<u16>, String), Admission>,
    buckets: HashMap<Vec<u16>, Vec<Admission>>,
    // Derived short-word ranges visit only indexed keys of the requested length/first syllable.
    short_keys: HashMap<(usize, u16), BTreeSet<Vec<u16>>>,
    admissions: BTreeSet<Admission>,
    epoch: u32,
    day: Option<u32>,
}

pub fn valid(text: &str, syllables: &[u16]) -> bool {
    (2..=16).contains(&syllables.len())
        && text.len() <= 64
        && text.chars().count() == syllables.len()
        && text.chars().all(format::ai_contract::is_han)
        && syllables.iter().all(|&id| syllable(id).is_some())
}

impl Expressions {
    pub fn set_day(&mut self, day: u32, _tick: u32) {
        let next = self.day.map_or(day, |old| old.max(day));
        if self.day.is_none() {
            for (slot, row) in self.slots.iter().enumerate() {
                let Some(row) = row else { continue };
                let baseline = self.masses[slot].unwrap_or_else(|| {
                    DatedMass::new(f64::from(row.uses), None).unwrap_or_default()
                });
                self.masses[slot] = DatedMass::new(baseline.value(None), Some(next));
            }
        }
        self.day = Some(next);
    }

    pub fn len(&self) -> usize {
        self.identities.len()
    }
    pub fn is_empty(&self) -> bool {
        self.identities.is_empty()
    }
    pub fn epoch(&self) -> u32 {
        self.epoch
    }
    pub(crate) fn dated_rows(&self) -> impl Iterator<Item = crate::tsv::DatedExpressionRow> + '_ {
        self.admissions.iter().filter_map(|&(_, id)| {
            let slot = id as usize;
            let row = &self.slots[slot];
            Some(crate::tsv::DatedExpressionRow {
                expression: row.as_ref()?.clone(),
                mass: self.masses[slot]?.value(self.day),
                day: self.day,
            })
        })
    }

    pub(crate) fn insert_dated(&mut self, row: crate::tsv::DatedExpressionRow) -> bool {
        let Some(mass) = DatedMass::new(row.mass, row.day) else {
            return false;
        };
        let identity = (
            row.expression.syllables.clone(),
            row.expression.text.clone(),
        );
        if !self.insert(row.expression) {
            return false;
        }
        if let Some(&(_, slot)) = self.identities.get(&identity) {
            self.masses[slot as usize] = Some(mass);
        }
        true
    }

    pub fn rows(&self) -> impl Iterator<Item = &PersonalExpression> {
        self.admissions
            .iter()
            .filter_map(|&(_, slot)| self.slots[slot as usize].as_ref())
    }
    pub fn has_statistics(&self) -> bool {
        self.rows().any(|r| r.uses != 0 || r.last_tick != 0)
    }

    pub fn find(&self, syllables: &[u16], text: &str) -> Option<PersonalExpression> {
        let (_, slot) = self
            .identities
            .get(&(syllables.to_vec(), text.to_string()))?;
        self.slots.get(*slot as usize)?.clone()
    }

    pub(crate) fn ordered(
        &self,
        syllables: &[u16],
    ) -> impl Iterator<Item = (u64, PersonalExpression)> + '_ {
        self.buckets
            .get(syllables)
            .into_iter()
            .flatten()
            .filter_map(|&(order, slot)| Some((order, self.slots[slot as usize].clone()?)))
    }

    pub fn query(&self, syllables: &[u16]) -> Vec<PersonalExpression> {
        self.ordered(syllables)
            .take(PERSONAL_EXPRESSION_RESULTS)
            .map(|(_, row)| row)
            .collect()
    }

    pub(crate) fn confirm(
        &mut self,
        text: &str,
        syllables: &[u16],
        tick: u32,
        day: Option<u32>,
        preferences: &crate::preferences::SelectionPreferences,
    ) -> Option<PersonalExpression> {
        if !valid(text, syllables) {
            return None;
        }
        let identity = (syllables.to_vec(), text.to_string());
        if let Some(&(_, slot)) = self.identities.get(&identity) {
            let row = self.slots[slot as usize].as_mut()?;
            if self.masses[slot as usize].as_mut()?.add(1.0, day) {
                row.uses = row.uses.saturating_add(1);
                row.last_tick = tick;
                self.epoch = self.epoch.wrapping_add(1);
            }
            return None;
        }
        let evicted = if self.len() >= MAX_PERSONAL_EXPRESSIONS {
            self.evict_oldest(preferences)
        } else {
            None
        };
        self.insert(PersonalExpression {
            text: text.into(),
            syllables: syllables.into(),
            uses: 1,
            last_tick: tick,
        });
        evicted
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
            self.masses.push(None);
            slot
        });
        let order = (
            self.admissions
                .last()
                .map_or(0, |entry| entry.0.saturating_add(1)),
            slot,
        );
        if row.syllables.len() <= engine::MAX_SYLLABLES {
            self.short_keys
                .entry((row.syllables.len(), row.syllables[0]))
                .or_default()
                .insert(row.syllables.clone());
        }
        self.buckets
            .entry(row.syllables.clone())
            .or_default()
            .push(order);
        self.admissions.insert(order);
        self.identities.insert(identity, order);
        let uses = row.uses;
        self.slots[slot as usize] = Some(row);
        self.masses[slot as usize] = DatedMass::new(f64::from(uses), self.day);
        self.epoch = self.epoch.wrapping_add(1);
        true
    }

    fn evict_oldest(
        &mut self,
        preferences: &crate::preferences::SelectionPreferences,
    ) -> Option<PersonalExpression> {
        let &order = self
            .admissions
            .iter()
            .find(|&&(_, slot)| {
                self.slots[slot as usize]
                    .as_ref()
                    .is_some_and(|row| !preferences.promoted(row))
            })
            .or_else(|| self.admissions.first())?;
        self.admissions.remove(&order);
        let row = self.slots[order.1 as usize].take()?;
        self.identities
            .remove(&(row.syllables.clone(), row.text.clone()));
        if let Some(bucket) = self.buckets.get_mut(&row.syllables) {
            if let Ok(at) = bucket.binary_search(&order) {
                bucket.remove(at);
            }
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
        self.masses[order.1 as usize] = None;
        self.free.push(order.1);
        Some(row)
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
        for (slot, row) in self.slots.iter_mut().enumerate() {
            let Some(row) = row else {
                continue;
            };
            row.uses = 0;
            row.last_tick = 0;
            self.masses[slot] = DatedMass::new(0.0, self.day);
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
                                .map(|entry| entry.1)
                                .take(PERSONAL_EXPRESSION_RESULTS)
                                .map(|slot| DERIVED_TAG | slot),
                        );
                    }
                }
            }
            return result;
        }
        let key: Vec<_> = specs.iter().map(|s| s.lo).collect();
        self.buckets.get(&key).map_or_else(Vec::new, |bucket| {
            bucket
                .iter()
                .map(|entry| entry.1)
                .take(PERSONAL_EXPRESSION_RESULTS)
                .map(|slot| DERIVED_TAG | slot)
                .collect()
        })
    }

    pub fn get(&self, id: u32) -> Option<&PersonalExpression> {
        if id & DERIVED_TAG != DERIVED_TAG {
            return None;
        }
        self.slots.get((id & !DERIVED_TAG) as usize)?.as_ref()
    }
}

impl engine::PersonalExpressionIndex for Expressions {
    fn count(&self, reading: &[u16]) -> usize {
        self.buckets.get(reading).map_or(0, Vec::len)
    }

    fn position(&self, reading: &[u16], text: &str) -> Option<usize> {
        let order = self.identities.get(&(reading.to_vec(), text.to_owned()))?;
        self.buckets.get(reading)?.binary_search(order).ok()
    }

    fn entry(&self, reading: &[u16], position: usize) -> Option<(u64, &PersonalExpression)> {
        let &(order, slot) = self.buckets.get(reading)?.get(position)?;
        let row = self.slots.get(slot as usize)?.as_ref()?;
        #[cfg(feature = "testkit")]
        crate::testkit::EXPRESSION_ROWS.with(|c| c.set(c.get() + 1));
        Some((order, row))
    }
}
