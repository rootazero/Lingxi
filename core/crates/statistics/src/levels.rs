use crate::types::VocabularyEntry;
use std::collections::BTreeMap;
use thiserror::Error;
#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd)]
enum L {
    A1,
    A2,
    B1,
    B2,
    C1,
    C2,
}
impl L {
    const ALL: [L; 6] = [L::A1, L::A2, L::B1, L::B2, L::C1, L::C2];
    fn s(self) -> &'static str {
        match self {
            L::A1 => "A1",
            L::A2 => "A2",
            L::B1 => "B1",
            L::B2 => "B2",
            L::C1 => "C1",
            L::C2 => "C2",
        }
    }
}
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct VocabularyLevel {
    pub level: String,
    pub total: u64,
    pub seen: u64,
    pub familiar: u64,
    pub committed: u64,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LevelTable {
    words: BTreeMap<String, L>,
}
#[derive(Debug, Error, Eq, PartialEq)]
pub enum StatisticsError {
    #[error("invalid CEFR row: {0}")]
    InvalidRow(String),
    #[error("invalid CEFR level: {0}")]
    InvalidLevel(String),
}
impl LevelTable {
    pub fn parse(s: &str) -> Result<Self, StatisticsError> {
        let mut words = BTreeMap::new();
        for line in s
            .lines()
            .filter(|x| !x.trim().is_empty() && !x.trim_start().starts_with('#'))
        {
            let mut p = line.split('\t');
            let a = p
                .next()
                .ok_or_else(|| StatisticsError::InvalidRow(line.into()))?;
            let w = p
                .next()
                .ok_or_else(|| StatisticsError::InvalidRow(line.into()))?;
            if p.next().is_some()
                || w.is_empty()
                || !w.is_ascii()
                || !w.chars().any(|c| c.is_ascii_alphabetic())
                || !w
                    .chars()
                    .all(|c| c.is_ascii_alphabetic() || c == '\'' || c == '-')
                || !w.chars().next().is_some_and(|c| c.is_ascii_alphabetic())
                || !w.chars().last().is_some_and(|c| c.is_ascii_alphabetic())
            {
                return Err(StatisticsError::InvalidRow(line.into()));
            }
            let l = match a {
                "A1" => L::A1,
                "A2" => L::A2,
                "B1" => L::B1,
                "B2" => L::B2,
                "C1" => L::C1,
                "C2" => L::C2,
                _ => return Err(StatisticsError::InvalidLevel(a.into())),
            };
            let w = w.to_ascii_lowercase();
            words
                .entry(w)
                .and_modify(|x| {
                    if l < *x {
                        *x = l
                    }
                })
                .or_insert(l);
        }
        Ok(Self { words })
    }
    pub fn level(&self, w: &str) -> Option<String> {
        self.words
            .get(&w.to_ascii_lowercase())
            .map(|x| x.s().into())
    }
    pub fn rows(&self) -> Vec<VocabularyLevel> {
        L::ALL
            .into_iter()
            .map(|l| VocabularyLevel {
                level: l.s().into(),
                ..Default::default()
            })
            .collect()
    }
    pub(crate) fn summarize(&self, e: &BTreeMap<String, VocabularyEntry>) -> Vec<VocabularyLevel> {
        L::ALL
            .into_iter()
            .map(|l| {
                let mut r = VocabularyLevel {
                    level: l.s().into(),
                    ..Default::default()
                };
                for (w, x) in e {
                    if self.words.get(w) == Some(&l) {
                        r.total = r.total.saturating_add(1);
                        r.seen = r.seen.saturating_add(u64::from(x.seen > 0));
                        r.familiar = r.familiar.saturating_add(u64::from(x.seen >= 3));
                        r.committed = r.committed.saturating_add(u64::from(x.committed > 0))
                    }
                }
                r
            })
            .collect()
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn parses_levels_and_lowest_duplicate() {
        let t = LevelTable::parse(
            "A1\tHello\nA2\tworld\nB1\tstate-of-the-art\nB2\tfoo\nC1\tbar\nC2\tbaz\nC2\thello\n",
        )
        .unwrap();
        assert_eq!(t.rows().len(), 6);
        assert_eq!(t.level("HELLO"), Some("A1".into()));
    }
    #[test]
    fn rejects_bad_rows_and_missing_levels() {
        assert!(LevelTable::parse("D1\tword\n").is_err());
        assert!(LevelTable::parse("A1\tword\textra\n").is_err());
        assert!(
            !crate::StatisticsStore::in_memory(None)
                .summary(crate::StatisticsDate {
                    today: 1,
                    rolling_week_start: 0,
                    current_week_start: 0
                })
                .vocabulary
                .levels_available
        );
    }
}

#[cfg(test)]
mod remediation_levels {
    use super::*;
    #[test]
    fn boundaries() {
        assert!(LevelTable::parse("A1\t---\n").is_err());
        assert!(LevelTable::parse("A1\two!rd\n").is_err());
        let t = LevelTable::parse("A1\ta\nA2\tb\nB1\tc\nB2\td\nC1\te\nC2\tf\n").unwrap();
        assert_eq!(t.rows().len(), 6);
    }
}

#[cfg(test)]
mod summary_coverage_round2 {
    #[test]
    fn all_six_level_rows_have_expected_counts() {
        let t = crate::LevelTable::parse("A1\ta\nA2\tb\nB1\tc\nB2\td\nC1\te\nC2\tf\n").unwrap();
        let mut s = crate::StatisticsStore::in_memory(Some(t));
        for _ in 0..3 {
            s.record_exposure(20261028, "a");
        }
        s.record_usage(
            20261028,
            crate::UsageDelta::from_text("a", crate::EnglishCommitKind::Candidate),
        );
        s.record_usage(
            20261028,
            crate::UsageDelta::from_text("b", crate::EnglishCommitKind::Direct),
        );
        let rows = s
            .summary(crate::StatisticsDate {
                today: 20261028,
                rolling_week_start: 20261022,
                current_week_start: 20261027,
            })
            .vocabulary
            .levels;
        assert_eq!(
            (
                rows[0].total,
                rows[0].seen,
                rows[0].familiar,
                rows[0].committed
            ),
            (1, 1, 1, 1)
        );
        assert_eq!(
            (
                rows[1].total,
                rows[1].seen,
                rows[1].familiar,
                rows[1].committed
            ),
            (1, 1, 0, 0)
        );
        assert_eq!(
            rows.iter().skip(2).map(|r| r.total).collect::<Vec<_>>(),
            vec![0, 0, 0, 0]
        );
    }
}
