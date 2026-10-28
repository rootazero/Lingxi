use crate::{LevelTable, VocabularyLevel};
use std::collections::BTreeMap;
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
    pub fn add_assign(&mut self, o: Usage) {
        self.hanzi = self.hanzi.saturating_add(o.hanzi);
        self.chinese_words = self.chinese_words.saturating_add(o.chinese_words);
        self.english_words = self.english_words.saturating_add(o.english_words);
        self.commits = self.commits.saturating_add(o.commits)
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
fn words(s: &str) -> Vec<String> {
    s.split(|c: char| !c.is_ascii_alphabetic() && c != '\'' && c != '-')
        .filter(|w| w.bytes().any(|b| b.is_ascii_alphabetic()))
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
#[derive(Clone, Debug, Default)]
pub struct StatisticsStore {
    usage: BTreeMap<DayKey, Usage>,
    vocabulary: BTreeMap<String, VocabularyEntry>,
    levels: Option<LevelTable>,
    enabled: bool,
}
impl StatisticsStore {
    pub fn in_memory(levels: Option<LevelTable>) -> Self {
        Self {
            levels,
            enabled: true,
            ..Default::default()
        }
    }
    pub fn set_enabled(&mut self, e: bool) {
        self.enabled = e
    }
    pub fn record_usage(&mut self, day: DayKey, d: UsageDelta) {
        if !self.enabled {
            return;
        }
        self.usage.entry(day).or_default().add_assign(d.usage);
        for x in d.english {
            let v = self.vocabulary.entry(x.word).or_insert(VocabularyEntry {
                first_seen_day: day,
                ..Default::default()
            });
            v.seen += 1;
            if x.kind == EnglishCommitKind::Candidate {
                v.committed += 1
            } else {
                v.used += 1
            }
        }
    }
    pub fn record_exposure(&mut self, day: DayKey, w: &str) {
        if !self.enabled {
            return;
        }
        if let Some(w) = words(w).into_iter().next() {
            let v = self.vocabulary.entry(w).or_insert(VocabularyEntry {
                first_seen_day: day,
                ..Default::default()
            });
            v.seen += 1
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
            if u.first_day.is_none() {
                u.first_day = Some(day)
            }
        }
        let mut v = VocabularySummary {
            levels_available: self.levels.is_some(),
            ..Default::default()
        };
        for e in self.vocabulary.values() {
            v.seen += u64::from(e.seen > 0);
            v.familiar += u64::from(e.seen >= 3);
            v.committed += u64::from(e.committed > 0);
            v.used += u64::from(e.used > 0);
            v.new_this_week +=
                u64::from(e.first_seen_day >= d.current_week_start && e.first_seen_day <= d.today)
        }
        if let Some(t) = &self.levels {
            v.levels = t.summarize(&self.vocabulary)
        }
        StatisticsSummary {
            usage: u,
            vocabulary: v,
        }
    }
}
