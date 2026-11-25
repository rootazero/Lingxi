use crate::{LevelTable, VocabularyLevel};
use std::collections::{BTreeMap, BTreeSet};
use std::path::PathBuf;
pub type DayKey = u32;
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct StatisticsDate {
    pub today: DayKey,
    pub rolling_week_start: DayKey,
    pub current_week_start: DayKey,
}
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct Usage {
    pub hanzi: u64,
    pub chinese_words: u64,
    pub english_words: u64,
    pub commits: u64,
}
impl Usage {
    pub fn add_assign(&mut self, x: Usage) {
        self.hanzi = self.hanzi.saturating_add(x.hanzi);
        self.chinese_words = self.chinese_words.saturating_add(x.chinese_words);
        self.english_words = self.english_words.saturating_add(x.english_words);
        self.commits = self.commits.saturating_add(x.commits)
    }
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum EnglishCommitKind {
    Candidate,
    Direct,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct EnglishCommit {
    pub word: String,
    pub kind: EnglishCommitKind,
}
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct UsageDelta {
    pub usage: Usage,
    pub english: Vec<EnglishCommit>,
}
impl UsageDelta {
    pub fn from_text(s: &str, k: EnglishCommitKind) -> Self {
        let mut d = Self::default();
        if s.is_empty() {
            return d;
        }
        d.usage.commits = 1;
        let mut h = false;
        for c in s.chars() {
            if (c as u32) >= 0x3400 && (c as u32) <= 0x9fff {
                d.usage.hanzi += 1;
                if !h {
                    d.usage.chinese_words += 1
                }
                h = true
            } else {
                h = false
            }
        }
        for w in words(s) {
            d.usage.english_words += 1;
            d.english.push(EnglishCommit { word: w, kind: k })
        }
        d
    }
}
pub(crate) fn valid_word(s: &str) -> Option<String> {
    let normalized = s.to_ascii_lowercase();
    if normalized.is_empty() || !s.is_ascii() || words(s).as_slice() != [normalized.clone()] {
        None
    } else {
        Some(normalized)
    }
}

fn words(s: &str) -> Vec<String> {
    s.split(|c: char| !c.is_ascii_alphabetic() && c != '\'' && c != '-')
        .filter(|x| x.bytes().any(|b| b.is_ascii_alphabetic()))
        .map(str::to_ascii_lowercase)
        .collect()
}
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct UsageSummary {
    pub today: Usage,
    pub recent_7_days: Usage,
    pub total: Usage,
    pub active_days: u64,
    pub first_day: Option<DayKey>,
}
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct VocabularySummary {
    pub seen: u64,
    pub familiar: u64,
    pub committed: u64,
    pub used: u64,
    pub new_this_week: u64,
    pub levels: Vec<VocabularyLevel>,
    pub levels_available: bool,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct StatisticsSummary {
    pub usage: UsageSummary,
    pub vocabulary: VocabularySummary,
}
#[derive(Clone, Debug, Default)]
pub(crate) struct VocabularyEntry {
    pub(crate) seen: u64,
    pub(crate) committed: u64,
    pub(crate) used: u64,
    pub(crate) first_seen_day: DayKey,
}
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct StatisticsAvailability {
    pub usage: bool,
    pub vocabulary: bool,
}
#[derive(Clone, Debug, Default)]
pub struct StatisticsStore {
    pub(crate) usage: BTreeMap<DayKey, Usage>,
    pub(crate) vocabulary: BTreeMap<String, VocabularyEntry>,
    levels: Option<LevelTable>,
    pub(crate) availability: StatisticsAvailability,
    pub(crate) enabled: bool,
    pub(crate) directory: Option<PathBuf>,
    pub(crate) pending_usage: BTreeMap<DayKey, Usage>,
    pub(crate) dirty_words: BTreeSet<String>,
}
impl StatisticsStore {
    /// Replaces only the CEFR lookup, keeping accumulated statistics intact.
    pub fn set_levels_path(&mut self, path: Option<&std::path::Path>) {
        self.levels = path
            .filter(|_| self.persistence_available())
            .and_then(|path| std::fs::read_to_string(path).ok())
            .and_then(|text| LevelTable::parse(&text).ok());
    }

    pub fn in_memory(levels: Option<LevelTable>) -> Self {
        Self {
            levels,
            enabled: true,
            ..Default::default()
        }
    }
    pub fn set_enabled(&mut self, x: bool) {
        self.enabled = x
    }
    pub fn record_usage(&mut self, d: DayKey, x: UsageDelta) {
        if !self.enabled {
            return;
        }
        if x.usage == Usage::default() && x.english.is_empty() {
            return;
        }
        self.usage.entry(d).or_default().add_assign(x.usage);
        self.pending_usage.entry(d).or_default().add_assign(x.usage);
        for c in x.english {
            let normalized = c.word.to_ascii_lowercase();
            if !normalized.is_ascii() || words(&normalized).as_slice() != [normalized.clone()] {
                continue;
            }
            let v = self
                .vocabulary
                .entry(normalized.clone())
                .or_insert(VocabularyEntry {
                    first_seen_day: d,
                    ..Default::default()
                });
            v.seen = v.seen.saturating_add(1);
            if c.kind == EnglishCommitKind::Candidate {
                v.committed = v.committed.saturating_add(1)
            } else {
                v.used = v.used.saturating_add(1)
            }
            self.dirty_words.insert(normalized);
        }
    }
    pub fn record_exposure(&mut self, d: DayKey, w: &str) {
        if !self.enabled {
            return;
        }
        let parsed = words(w);
        if parsed.len() == 1 && parsed[0] == w.to_ascii_lowercase() {
            let w = parsed.into_iter().next().unwrap_or_default();
            let v = self.vocabulary.entry(w.clone()).or_insert(VocabularyEntry {
                first_seen_day: d,
                ..Default::default()
            });
            v.seen = v.seen.saturating_add(1);
            self.dirty_words.insert(w);
        }
    }
    pub fn summary(&self, d: StatisticsDate) -> StatisticsSummary {
        let mut u = UsageSummary::default();
        for (&day, x) in &self.usage {
            u.total.add_assign(*x);
            if day == d.today {
                u.today.add_assign(*x)
            }
            if day >= d.rolling_week_start && day <= d.today {
                u.recent_7_days.add_assign(*x)
            }
            if x.commits > 0 {
                u.active_days += 1
            }
            if *x != Usage::default() && u.first_day.is_none() {
                u.first_day = Some(day)
            }
        }
        let mut v = VocabularySummary {
            levels_available: self.levels.is_some(),
            levels: self.levels.as_ref().map_or_else(Vec::new, LevelTable::rows),
            ..Default::default()
        };
        for (word, x) in &self.vocabulary {
            v.seen = v.seen.saturating_add(u64::from(x.seen > 0));
            v.familiar = v.familiar.saturating_add(u64::from(x.seen >= 3));
            v.committed = v.committed.saturating_add(u64::from(x.committed > 0));
            v.used = v.used.saturating_add(u64::from(x.used > 0));
            v.new_this_week = v.new_this_week.saturating_add(u64::from(
                x.first_seen_day >= d.current_week_start && x.first_seen_day <= d.today,
            ));
            if let Some(table) = &self.levels {
                table.accumulate(word, x, &mut v.levels);
            }
        }
        StatisticsSummary {
            usage: u,
            vocabulary: v,
        }
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn aggregation_counts_text_and_windows() {
        let d = UsageDelta::from_text(
            "你好 world don't state-of-the-art 123中A",
            EnglishCommitKind::Direct,
        );
        assert_eq!(d.usage.hanzi, 3);
        assert_eq!(d.usage.chinese_words, 2);
        assert_eq!(d.usage.english_words, 4);
        assert_eq!(d.usage.commits, 1);
        let mut s = StatisticsStore::in_memory(None);
        s.record_usage(20261028, d);
        s.record_usage(
            20261027,
            UsageDelta::from_text("再见", EnglishCommitKind::Candidate),
        );
        let x = s.summary(StatisticsDate {
            today: 20261028,
            rolling_week_start: 20261022,
            current_week_start: 20261027,
        });
        assert_eq!(x.usage.recent_7_days.commits, 2);
        assert_eq!(x.usage.active_days, 2);
        assert_eq!(x.usage.first_day, Some(20261027));
    }
    #[test]
    fn thresholds_and_saturation() {
        let mut u = Usage {
            hanzi: u64::MAX,
            ..Default::default()
        };
        u.add_assign(Usage {
            hanzi: 1,
            ..Default::default()
        });
        assert_eq!(u.hanzi, u64::MAX);
        let mut s = StatisticsStore::in_memory(None);
        for _ in 0..3 {
            s.record_exposure(20261028, "Hello")
        }
        let x = s.summary(StatisticsDate {
            today: 20261028,
            rolling_week_start: 0,
            current_week_start: 20261027,
        });
        assert_eq!((x.vocabulary.seen, x.vocabulary.familiar), (1, 1));
    }
}

#[cfg(test)]
mod remediation_tests {
    use super::*;
    #[test]
    fn empty_and_uppercase_and_saturation() {
        let mut s = StatisticsStore::in_memory(None);
        s.record_usage(1, UsageDelta::default());
        assert_eq!(
            s.summary(StatisticsDate {
                today: 1,
                rolling_week_start: 0,
                current_week_start: 0
            })
            .usage
            .first_day,
            None
        );
        let mut d = UsageDelta::default();
        d.usage.commits = 1;
        d.english.push(EnglishCommit {
            word: "HELLO".into(),
            kind: EnglishCommitKind::Candidate,
        });
        s.record_usage(2, d);
        assert!(s.vocabulary.contains_key("hello"));
        s.vocabulary.get_mut("hello").unwrap().seen = u64::MAX;
        s.record_exposure(2, "hello");
        assert_eq!(s.vocabulary["hello"].seen, u64::MAX);
        s.record_exposure(2, "two words");
        assert!(!s.vocabulary.contains_key("two"));
    }
}

#[cfg(test)]
mod required_coverage_round2 {
    use super::*;
    #[test]
    fn direct_candidate_week_boundary_and_all_summary_fields() {
        let mut s = StatisticsStore::in_memory(None);
        s.record_usage(
            20261026,
            UsageDelta::from_text("direct", EnglishCommitKind::Direct),
        );
        s.record_usage(
            20261027,
            UsageDelta::from_text("candidate", EnglishCommitKind::Candidate),
        );
        let x = s.summary(StatisticsDate {
            today: 20261028,
            rolling_week_start: 20261022,
            current_week_start: 20261027,
        });
        assert_eq!(x.vocabulary.used, 1);
        assert_eq!(x.vocabulary.committed, 1);
        assert_eq!(x.vocabulary.seen, 2);
        assert_eq!(x.vocabulary.familiar, 0);
        assert_eq!(x.vocabulary.new_this_week, 1);
    }
    #[test]
    fn every_vocabulary_counter_saturates() {
        let mut s = StatisticsStore::in_memory(None);
        s.vocabulary.insert(
            "x".into(),
            VocabularyEntry {
                seen: u64::MAX,
                committed: u64::MAX,
                used: u64::MAX,
                first_seen_day: 1,
            },
        );
        let d = UsageDelta {
            usage: Usage {
                english_words: 2,
                commits: 1,
                ..Default::default()
            },
            english: vec![
                EnglishCommit {
                    word: "x".into(),
                    kind: EnglishCommitKind::Candidate,
                },
                EnglishCommit {
                    word: "x".into(),
                    kind: EnglishCommitKind::Direct,
                },
            ],
        };
        s.record_usage(2, d);
        let e = &s.vocabulary["x"];
        assert_eq!(
            (e.seen, e.committed, e.used),
            (u64::MAX, u64::MAX, u64::MAX)
        );
    }
}
