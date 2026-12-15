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
    totals: [u64; 6],
}
#[derive(Debug, Error, Eq, PartialEq)]
pub enum StatisticsError {
    #[error("empty CEFR table")]
    EmptyTable,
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
                || !w.chars().any(char::is_alphabetic)
                || !w.chars().all(|c| {
                    c.is_alphabetic() || c.is_ascii_digit() || matches!(c, ' ' | '.' | '\'' | '-')
                })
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
        if words.is_empty() {
            return Err(StatisticsError::EmptyTable);
        }
        let mut totals = [0; 6];
        for &level in words.values() {
            totals[level as usize] += 1;
        }
        Ok(Self { words, totals })
    }
    /// Lowercased words with their level rank (0 = A1 … 5 = C2), in key order.
    pub fn ranked_words(&self) -> impl Iterator<Item = (&str, u8)> + '_ {
        self.words
            .iter()
            .map(|(word, level)| (word.as_str(), *level as u8))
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
                total: self.totals[l as usize],
                ..Default::default()
            })
            .collect()
    }
    pub(crate) fn accumulate(
        &self,
        word: &str,
        entry: &VocabularyEntry,
        rows: &mut [VocabularyLevel],
    ) {
        if let Some(&level) = self.words.get(word) {
            let row = &mut rows[level as usize];
            row.seen += u64::from(entry.seen > 0);
            row.familiar += u64::from(entry.seen >= 3);
            row.committed += u64::from(entry.committed > 0);
        }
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
        for invalid in ["wo!rd", "   ", "12.", "a\u{00a0}b", "a\u{0000}b", "a\rb"] {
            assert!(LevelTable::parse(&format!("A1\t{invalid}\n")).is_err());
        }
        let reference =
            LevelTable::parse("A1\t'm\nA2\tcafé au lait\nB1\ta.m.\nB2\twell-known\nC1\t3D\n")
                .unwrap();
        for term in ["'m", "café au lait", "a.m.", "well-known", "3D"] {
            assert!(reference.level(term).is_some());
        }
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
            vec![1, 1, 1, 1]
        );
    }
}

#[cfg(test)]
#[test]
fn reference_totals_are_deduplicated_without_exposure() {
    let table = LevelTable::parse("A1\talpha\nA1\tapple\nC2\talpha\nB2\tpear\n").unwrap();
    let mut store = crate::StatisticsStore::in_memory(Some(table));
    for _ in 0..3 {
        store.record_exposure(20261124, "alpha");
    }
    store.record_exposure(20261124, "unlisted");
    let v = store
        .summary(crate::StatisticsDate {
            today: 20261124,
            rolling_week_start: 20261118,
            current_week_start: 20261123,
        })
        .vocabulary;
    assert_eq!(
        (v.levels[0].total, v.levels[0].seen, v.levels[0].familiar),
        (2, 1, 1)
    );
    assert_eq!((v.levels[3].total, v.levels[3].seen), (1, 0));
    assert_eq!(v.levels[5].total, 0);
    assert_eq!(v.seen, 2);
}
