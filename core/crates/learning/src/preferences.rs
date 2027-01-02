//! Bounded active-choice preferences. Passive usage and dictionary ownership do not vote.
use std::collections::BTreeMap;

use engine::constants::MAX_SELECTION_THRESHOLD;
use engine::{ActiveSelection, SelectionPreference, SelectionTarget};

use crate::constants::{
    MAX_SELECTION_CHALLENGERS, MAX_SELECTION_HISTORY, MAX_SELECTION_OVERFLOW,
    MAX_SELECTION_PREFERENCE_KEYS, MAX_SELECTION_SYLLABLES, MAX_SELECTION_TEXT_BYTES,
};

pub(crate) const MAX_ROWS: usize = MAX_SELECTION_PREFERENCE_KEYS
    * (1 + MAX_SELECTION_HISTORY + MAX_SELECTION_CHALLENGERS)
    + MAX_SELECTION_OVERFLOW * MAX_SELECTION_CHALLENGERS;

pub(crate) fn valid_target(syllables: &[u16], text: &str) -> bool {
    (1..=MAX_SELECTION_SYLLABLES).contains(&syllables.len())
        && text.len() <= MAX_SELECTION_TEXT_BYTES
        && text.chars().count() == syllables.len()
        && text.chars().all(format::ai_contract::is_han)
        && syllables.iter().all(|&id| engine::syllable(id).is_some())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PreferenceRole {
    Established,
    History,
    Pending,
    Overflow,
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
    history: Vec<SelectionPreference>,
    pending: BTreeMap<String, Vote>,
    last_tick: u32,
}

impl Bucket {
    fn trim_challengers(&mut self) {
        while self.pending.len() > MAX_SELECTION_CHALLENGERS {
            let victim = self
                .pending
                .iter()
                .min_by_key(|(text, vote)| (vote.count, vote.last_tick, *text))
                .map(|(text, _)| text.clone());
            if let Some(text) = victim {
                self.pending.remove(&text);
            }
        }
    }

    fn observe(&mut self, selection: &ActiveSelection, tick: u32, required: u8) -> bool {
        self.last_tick = tick;
        let vote = self
            .pending
            .entry(selection.target.text.clone())
            .or_insert(Vote {
                count: 0,
                round_tick: selection.context.round_tick,
                last_tick: tick,
            });
        vote.count = vote.count.saturating_add(1).min(MAX_SELECTION_THRESHOLD);
        vote.last_tick = tick;
        if vote.count < required {
            self.trim_challengers();
            return false;
        }
        let winner = SelectionPreference {
            target: selection.target.clone(),
            established_tick: tick,
        };
        self.history.retain(|p| p.target != selection.target);
        if let Some(old) = self.preferred.replace(winner)
            && old.target != selection.target
        {
            self.history.insert(0, old);
            self.history.truncate(MAX_SELECTION_HISTORY);
        }
        self.pending.clear();
        true
    }

    fn append_rows(
        &self,
        key: &[u16],
        pending_role: PreferenceRole,
        rows: &mut Vec<PreferenceRow>,
    ) {
        for (role, preferred) in self
            .preferred
            .iter()
            .map(|p| (PreferenceRole::Established, p))
            .chain(self.history.iter().map(|p| (PreferenceRole::History, p)))
        {
            rows.push(PreferenceRow {
                syllables: key.to_vec(),
                text: preferred.target.text.clone(),
                role,
                count: 0,
                round_tick: 0,
                established_tick: preferred.established_tick,
                last_explicit_tick: self.last_tick,
            });
        }
        rows.extend(self.pending.iter().map(|(text, vote)| PreferenceRow {
            syllables: key.to_vec(),
            text: text.clone(),
            role: pending_role,
            count: vote.count,
            round_tick: vote.round_tick,
            established_tick: 0,
            last_explicit_tick: vote.last_tick,
        }));
    }

    fn load(&mut self, row: PreferenceRow) {
        if row.role != PreferenceRole::History {
            self.last_tick = self.last_tick.max(row.last_explicit_tick);
        }
        match row.role {
            PreferenceRole::Established | PreferenceRole::History => {
                let incoming = SelectionPreference {
                    target: SelectionTarget {
                        syllables: row.syllables,
                        text: row.text,
                    },
                    established_tick: row.established_tick,
                };
                if row.role == PreferenceRole::History {
                    self.history.push(incoming);
                } else if self
                    .preferred
                    .as_ref()
                    .is_none_or(|old| incoming.compare_rank(old).is_lt())
                {
                    self.preferred = Some(incoming);
                }
            }
            PreferenceRole::Pending | PreferenceRole::Overflow => {
                let incoming = Vote {
                    count: row.count,
                    round_tick: row.round_tick,
                    last_tick: row.last_explicit_tick,
                };
                if self.pending.get(&row.text).is_none_or(|old| {
                    (incoming.round_tick, incoming.count, incoming.last_tick)
                        > (old.round_tick, old.count, old.last_tick)
                }) {
                    self.pending.insert(row.text, incoming);
                }
            }
        }
    }

    fn finish_load(&mut self) {
        self.trim_challengers();
        // A missing or damaged P row must not turn an H row into a new winner.
        let Some(head) = self.preferred.as_mut() else {
            self.history.clear();
            return;
        };
        // Old ties use the same canonical winner in storage and in the candidate list.
        self.history
            .retain(|p| p.established_tick <= head.established_tick);
        if let Some(best) = self.history.iter_mut().min_by(|a, b| a.compare_rank(b))
            && best.compare_rank(head).is_lt()
        {
            std::mem::swap(head, best);
        }
        self.history.retain(|p| p.target != head.target);
        self.history.sort_by(SelectionPreference::compare_rank);
        let mut unique = Vec::new();
        for row in self.history.drain(..) {
            if !unique
                .iter()
                .any(|p: &SelectionPreference| p.target == row.target)
            {
                unique.push(row);
                if unique.len() == MAX_SELECTION_HISTORY {
                    break;
                }
            }
        }
        self.history = unique;
    }
}

#[derive(Default)]
pub struct SelectionPreferences {
    buckets: BTreeMap<Vec<u16>, Bucket>,
    overflow: BTreeMap<Vec<u16>, Bucket>,
}

impl SelectionPreferences {
    pub(crate) fn promoted(&self, row: &engine::PersonalExpression) -> bool {
        self.buckets.get(&row.syllables).is_some_and(|bucket| {
            bucket
                .preferred
                .iter()
                .chain(&bucket.history)
                .any(|p| p.target.text == row.text)
        })
    }

    pub(crate) fn references(&self, row: &engine::PersonalExpression) -> bool {
        self.promoted(row)
            || [&self.buckets, &self.overflow].iter().any(|table| {
                table
                    .get(&row.syllables)
                    .is_some_and(|b| b.pending.contains_key(&row.text))
            })
    }

    pub(crate) fn forget(&mut self, row: &engine::PersonalExpression) {
        for table in [&mut self.buckets, &mut self.overflow] {
            let Some(bucket) = table.get_mut(&row.syllables) else {
                continue;
            };
            bucket.pending.remove(&row.text);
            bucket.history.retain(|p| p.target.text != row.text);
            if bucket
                .preferred
                .as_ref()
                .is_some_and(|p| p.target.text == row.text)
            {
                bucket.preferred = (!bucket.history.is_empty()).then(|| bucket.history.remove(0));
            }
            if bucket.preferred.is_none() && bucket.pending.is_empty() {
                table.remove(&row.syllables);
            }
        }
    }

    pub fn query(&self, readings: &[Vec<u16>]) -> Vec<SelectionPreference> {
        let mut rows: Vec<_> = readings
            .iter()
            .filter_map(|key| self.buckets.get(key))
            .flat_map(|bucket| bucket.preferred.iter().chain(&bucket.history))
            .cloned()
            .collect();
        rows.sort_by(SelectionPreference::compare_rank);
        rows.dedup();
        rows
    }

    pub fn observe(&mut self, selection: &ActiveSelection, tick: u32) {
        let Some(required) = selection.threshold.required_votes() else {
            return;
        };
        let key = &selection.target.syllables;
        if !valid_target(key, &selection.target.text) {
            return;
        }
        if selection
            .context
            .winner
            .as_ref()
            .is_some_and(|p| p.target == selection.target)
        {
            if let Some(bucket) = self.buckets.get_mut(key) {
                bucket.last_tick = tick;
            }
            return;
        }
        let won = if let Some(bucket) = self.buckets.get_mut(key) {
            bucket.observe(selection, tick, required.get())
        } else {
            // Keep a surviving overflow vote even if another bucket was lost on load.
            let mut bucket = self.overflow.remove(key).unwrap_or_default();
            let won = bucket.observe(selection, tick, required.get());
            if self.buckets.len() >= MAX_SELECTION_PREFERENCE_KEYS
                && let Some((victim, has_head)) = self.coldest()
            {
                if !won && has_head {
                    self.overflow.insert(key.clone(), bucket);
                    self.trim_overflow();
                    return;
                }
                self.buckets.remove(&victim);
            }
            self.buckets.insert(key.clone(), bucket);
            won
        };
        if won {
            if tick == u32::MAX {
                self.make_room_for_saturated_promotion(&selection.target);
            }
            self.reset_round(&selection.context.readings);
        }
    }

    // Only the promotion order needs space when the shared commit counter saturates.
    // Move the contiguous newest ranks down to the first gap, leaving usage ticks intact.
    fn make_room_for_saturated_promotion(&mut self, winner: &SelectionTarget) {
        let mut older: Vec<_> = self
            .buckets
            .values_mut()
            .flat_map(|bucket| bucket.preferred.iter_mut().chain(&mut bucket.history))
            .filter(|p| &p.target != winner)
            .collect();
        older.sort_unstable_by(|a, b| a.compare_rank(b));
        let mut upper = u32::MAX;
        for p in older {
            if p.established_tick < upper {
                break;
            }
            upper -= 1;
            p.established_tick = upper;
        }
    }

    fn reset_round(&mut self, readings: &[Vec<u16>]) {
        for key in readings {
            self.overflow.remove(key);
            let remove = self.buckets.get_mut(key).is_some_and(|bucket| {
                bucket.pending.clear();
                bucket.preferred.is_none()
            });
            if remove {
                self.buckets.remove(key);
            }
        }
    }

    fn coldest(&self) -> Option<(Vec<u16>, bool)> {
        self.buckets
            .iter()
            .min_by_key(|(key, bucket)| (bucket.preferred.is_some(), bucket.last_tick, *key))
            .map(|(key, bucket)| (key.clone(), bucket.preferred.is_some()))
    }

    fn trim_overflow(&mut self) {
        while self.overflow.len() > MAX_SELECTION_OVERFLOW {
            let victim = self
                .overflow
                .iter()
                .min_by_key(|(key, bucket)| {
                    let best = bucket
                        .pending
                        .values()
                        .map(|vote| vote.count)
                        .max()
                        .unwrap_or(0);
                    (best, bucket.last_tick, *key)
                })
                .map(|(key, _)| key.clone());
            if let Some(key) = victim {
                self.overflow.remove(&key);
            }
        }
    }

    pub fn is_empty(&self) -> bool {
        self.buckets.is_empty() && self.overflow.is_empty()
    }

    pub fn clear(&mut self) -> bool {
        let changed = !self.is_empty();
        self.buckets.clear();
        self.overflow.clear();
        changed
    }

    pub fn rows(&self) -> Vec<PreferenceRow> {
        let mut rows = Vec::new();
        for (key, bucket) in &self.buckets {
            bucket.append_rows(key, PreferenceRole::Pending, &mut rows);
        }
        for (key, bucket) in &self.overflow {
            bucket.append_rows(key, PreferenceRole::Overflow, &mut rows);
        }
        rows
    }

    /// Rows have already passed the owning TSV boundary's structural validation.
    pub fn load(&mut self, row: PreferenceRow) {
        let buckets = if row.role == PreferenceRole::Overflow {
            &mut self.overflow
        } else {
            &mut self.buckets
        };
        buckets.entry(row.syllables.clone()).or_default().load(row);
    }

    pub fn finish_load(&mut self) -> u32 {
        let before = self.row_count();
        for bucket in self.buckets.values_mut().chain(self.overflow.values_mut()) {
            bucket.finish_load();
        }
        self.buckets
            .retain(|_, bucket| bucket.preferred.is_some() || !bucket.pending.is_empty());
        while self.buckets.len() > MAX_SELECTION_PREFERENCE_KEYS {
            let Some((victim, _)) = self.coldest() else {
                break;
            };
            self.buckets.remove(&victim);
        }
        self.overflow
            .retain(|key, _| !self.buckets.contains_key(key));
        self.trim_overflow();
        u32::try_from(before.saturating_sub(self.row_count())).unwrap_or(u32::MAX)
    }

    fn row_count(&self) -> usize {
        self.buckets
            .values()
            .chain(self.overflow.values())
            .map(|bucket| {
                bucket.pending.len()
                    + usize::from(bucket.preferred.is_some())
                    + bucket.history.len()
            })
            .sum()
    }
}
