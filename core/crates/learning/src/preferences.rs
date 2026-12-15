//! Bounded active-choice preferences. Passive usage and dictionary ownership do not vote.
use std::collections::BTreeMap;

use engine::constants::MAX_SELECTION_THRESHOLD;
use engine::{ActiveSelection, SelectionPreference, SelectionTarget};

use crate::constants::{MAX_SELECTION_CHALLENGERS, MAX_SELECTION_PREFERENCE_KEYS};

const PREFERENCE_EXPIRY_DAYS: u32 = 30;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PreferenceRole {
    Established,
    Pending,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PreferenceRow {
    pub syllables: Vec<u16>,
    pub text: String,
    pub role: PreferenceRole,
    pub count: u8,
    pub round_tick: u32,
    pub established_tick: u32,
    pub last_explicit_tick: u32,
}

#[derive(Clone, Debug)]
struct Vote {
    count: u8,
    round_tick: u32,
    last_tick: u32,
}

#[derive(Default)]
struct Bucket {
    preferred: Option<SelectionPreference>,
    pending: BTreeMap<String, Vote>,
    last_tick: u32,
    last_day: Option<u32>,
}

impl Bucket {
    fn trim_challenger(&mut self) {
        let victim = self
            .pending
            .iter()
            .min_by(|(a_text, a), (b_text, b)| {
                a.count
                    .cmp(&b.count)
                    .then(a.last_tick.cmp(&b.last_tick))
                    .then(a_text.cmp(b_text))
            })
            .map(|(text, _)| text.clone());
        if let Some(text) = victim {
            self.pending.remove(&text);
        }
    }
}

#[derive(Default)]
pub struct SelectionPreferences {
    buckets: BTreeMap<Vec<u16>, Bucket>,
    day: Option<u32>,
}

impl SelectionPreferences {
    pub fn set_day(&mut self, day: u32) {
        let next = self.day.map_or(day, |old| old.max(day));
        if self.day.is_none() {
            for bucket in self.buckets.values_mut() {
                bucket.last_day = Some(next);
            }
        }
        self.day = Some(next);
    }

    fn preference_active(&self, bucket: &Bucket) -> bool {
        match (self.day, bucket.last_day) {
            (Some(day), Some(last_day)) => day.saturating_sub(last_day) < PREFERENCE_EXPIRY_DAYS,
            _ => true,
        }
    }

    pub fn query(&self, readings: &[Vec<u16>]) -> Vec<SelectionPreference> {
        readings
            .iter()
            .filter_map(|key| {
                let bucket = self.buckets.get(key)?;
                bucket
                    .preferred
                    .as_ref()
                    .filter(|_| self.preference_active(bucket))
                    .cloned()
            })
            .collect()
    }

    pub fn refresh_passive(&mut self, syllables: &[u16], text: &str, tick: u32) {
        let Some(bucket) = self.buckets.get_mut(syllables) else {
            return;
        };
        let active = match (self.day, bucket.last_day) {
            (Some(day), Some(last_day)) => day.saturating_sub(last_day) < PREFERENCE_EXPIRY_DAYS,
            _ => true,
        };
        if active
            && bucket
                .preferred
                .as_ref()
                .is_some_and(|preferred| preferred.target.text == text)
        {
            bucket.last_tick = tick;
            bucket.last_day = self.day;
        }
    }
    pub fn observe(&mut self, selection: &ActiveSelection, tick: u32) {
        let Some(required) = selection.threshold.required_votes() else {
            return;
        };
        let key = &selection.target.syllables;
        if selection
            .context
            .winner
            .as_ref()
            .is_some_and(|p| p.target == selection.target)
        {
            if let Some(bucket) = self.buckets.get_mut(key) {
                bucket.last_tick = tick;
                bucket.last_day = self.day;
            }
            return;
        }
        if !self.buckets.contains_key(key) && self.buckets.len() >= MAX_SELECTION_PREFERENCE_KEYS {
            self.evict_coldest();
        }
        let bucket = self.buckets.entry(key.clone()).or_default();
        bucket.last_tick = tick;
        bucket
            .pending
            .retain(|_, vote| vote.round_tick == selection.context.round_tick);
        let vote = bucket
            .pending
            .entry(selection.target.text.clone())
            .or_insert(Vote {
                count: 0,
                round_tick: selection.context.round_tick,
                last_tick: tick,
            });
        vote.count = vote.count.saturating_add(1).min(MAX_SELECTION_THRESHOLD);
        vote.last_tick = tick;
        if vote.count < required.get() {
            if bucket.pending.len() > MAX_SELECTION_CHALLENGERS {
                bucket.trim_challenger();
            }
            return;
        }
        bucket.preferred = Some(SelectionPreference {
            target: selection.target.clone(),
            established_tick: tick,
        });
        bucket.last_day = self.day;
        self.reset_round(&selection.context.readings);
    }

    fn reset_round(&mut self, readings: &[Vec<u16>]) {
        for key in readings {
            let remove = self.buckets.get_mut(key).is_some_and(|bucket| {
                bucket.pending.clear();
                bucket.preferred.is_none()
            });
            if remove {
                self.buckets.remove(key);
            }
        }
    }

    fn evict_coldest(&mut self) {
        let victim = self
            .buckets
            .iter()
            .min_by(|(a_key, a), (b_key, b)| a.last_tick.cmp(&b.last_tick).then(a_key.cmp(b_key)))
            .map(|(key, _)| key.clone());
        if let Some(key) = victim {
            self.buckets.remove(&key);
        }
    }

    pub fn is_empty(&self) -> bool {
        self.buckets.is_empty()
    }

    pub fn clear(&mut self) -> bool {
        let changed = !self.buckets.is_empty();
        self.buckets.clear();
        changed
    }

    pub fn rows(&self) -> Vec<PreferenceRow> {
        let mut rows = Vec::new();
        for (key, bucket) in &self.buckets {
            if let Some(preferred) = &bucket.preferred {
                rows.push(PreferenceRow {
                    syllables: key.clone(),
                    text: preferred.target.text.clone(),
                    role: PreferenceRole::Established,
                    count: 0,
                    round_tick: 0,
                    established_tick: preferred.established_tick,
                    last_explicit_tick: bucket.last_tick,
                });
            }
            rows.extend(bucket.pending.iter().map(|(text, vote)| PreferenceRow {
                syllables: key.clone(),
                text: text.clone(),
                role: PreferenceRole::Pending,
                count: vote.count,
                round_tick: vote.round_tick,
                established_tick: 0,
                last_explicit_tick: vote.last_tick,
            }));
        }
        rows
    }

    /// Rows have already passed the owning TSV boundary's structural validation.
    pub(crate) fn dated_rows(&self) -> Vec<crate::tsv::DatedPreferenceRow> {
        self.rows()
            .into_iter()
            .map(|row| {
                let last_day = self
                    .buckets
                    .get(&row.syllables)
                    .and_then(|bucket| bucket.last_day);
                crate::tsv::DatedPreferenceRow { row, last_day }
            })
            .collect()
    }

    pub(crate) fn load_dated(&mut self, dated: crate::tsv::DatedPreferenceRow) {
        let key = dated.row.syllables.clone();
        let preferred = dated.row.role == PreferenceRole::Established;
        self.load(dated.row);
        if preferred && let Some(bucket) = self.buckets.get_mut(&key) {
            bucket.last_day = dated.last_day;
        }
    }

    pub fn load(&mut self, row: PreferenceRow) {
        let bucket = self.buckets.entry(row.syllables.clone()).or_default();
        bucket.last_tick = bucket.last_tick.max(row.last_explicit_tick);
        match row.role {
            PreferenceRole::Established => {
                let incoming = SelectionPreference {
                    target: SelectionTarget {
                        syllables: row.syllables,
                        text: row.text,
                    },
                    established_tick: row.established_tick,
                };
                let replace = bucket.preferred.as_ref().is_none_or(|old| {
                    incoming.established_tick > old.established_tick
                        || incoming.established_tick == old.established_tick
                            && incoming.target < old.target
                });
                if replace {
                    bucket.preferred = Some(incoming);
                }
            }
            PreferenceRole::Pending => {
                let incoming = Vote {
                    count: row.count,
                    round_tick: row.round_tick,
                    last_tick: row.last_explicit_tick,
                };
                let replace = bucket.pending.get(&row.text).is_none_or(|old| {
                    (incoming.round_tick, incoming.count, incoming.last_tick)
                        > (old.round_tick, old.count, old.last_tick)
                });
                if replace {
                    bucket.pending.insert(row.text, incoming);
                }
            }
        }
    }

    pub fn finish_load(&mut self) -> u32 {
        let before = self.row_count();
        for bucket in self.buckets.values_mut() {
            while bucket.pending.len() > MAX_SELECTION_CHALLENGERS {
                bucket.trim_challenger();
            }
        }
        while self.buckets.len() > MAX_SELECTION_PREFERENCE_KEYS {
            self.evict_coldest();
        }
        u32::try_from(before.saturating_sub(self.row_count())).unwrap_or(u32::MAX)
    }

    fn row_count(&self) -> usize {
        self.buckets
            .values()
            .map(|bucket| bucket.pending.len() + usize::from(bucket.preferred.is_some()))
            .sum()
    }
}
