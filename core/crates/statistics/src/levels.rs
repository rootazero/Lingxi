use crate::types::VocabularyEntry;
use std::collections::BTreeMap;
use thiserror::Error;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd)]
enum CefrLevel {
    A1,
    A2,
    B1,
    B2,
    C1,
    C2,
}
impl CefrLevel {
    const ALL: [Self; 6] = [Self::A1, Self::A2, Self::B1, Self::B2, Self::C1, Self::C2];
    fn label(self) -> &'static str {
        match self {
            Self::A1 => "A1",
            Self::A2 => "A2",
            Self::B1 => "B1",
            Self::B2 => "B2",
            Self::C1 => "C1",
            Self::C2 => "C2",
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
    words: BTreeMap<String, CefrLevel>,
}
#[derive(Debug, Error, Eq, PartialEq)]
pub enum StatisticsError {
    #[error("invalid CEFR row: {0}")]
    InvalidRow(String),
    #[error("invalid CEFR level: {0}")]
    InvalidLevel(String),
}
impl LevelTable {
    pub fn parse(input: &str) -> Result<Self, StatisticsError> {
        let mut words = BTreeMap::new();
        for line in input
            .lines()
            .filter(|l| !l.trim().is_empty() && !l.trim_start().starts_with('#'))
        {
            let mut p = line.split('\t');
            let level = p
                .next()
                .ok_or_else(|| StatisticsError::InvalidRow(line.into()))?;
            let word = p
                .next()
                .ok_or_else(|| StatisticsError::InvalidRow(line.into()))?;
            if p.next().is_some()
                || word.is_empty()
                || !word.is_ascii()
                || !word
                    .chars()
                    .all(|c| c.is_ascii_alphabetic() || c == '\'' || c == '-')
            {
                return Err(StatisticsError::InvalidRow(line.into()));
            }
            let l = match level {
                "A1" => CefrLevel::A1,
                "A2" => CefrLevel::A2,
                "B1" => CefrLevel::B1,
                "B2" => CefrLevel::B2,
                "C1" => CefrLevel::C1,
                "C2" => CefrLevel::C2,
                _ => return Err(StatisticsError::InvalidLevel(level.into())),
            };
            let w = word.to_ascii_lowercase();
            words
                .entry(w)
                .and_modify(|old| {
                    if l < *old {
                        *old = l
                    }
                })
                .or_insert(l);
        }
        Ok(Self { words })
    }
    pub fn level(&self, word: &str) -> Option<String> {
        self.words
            .get(&word.to_ascii_lowercase())
            .map(|l| l.label().into())
    }
    pub(crate) fn summarize(
        &self,
        entries: &BTreeMap<String, VocabularyEntry>,
    ) -> Vec<VocabularyLevel> {
        CefrLevel::ALL
            .into_iter()
            .map(|l| {
                let mut row = VocabularyLevel {
                    level: l.label().into(),
                    ..Default::default()
                };
                for (word, e) in entries {
                    if self.words.get(word) == Some(&l) {
                        row.total += 1;
                        row.seen += u64::from(e.seen > 0);
                        row.familiar += u64::from(e.seen >= 3);
                        row.committed += u64::from(e.committed > 0)
                    }
                }
                row
            })
            .collect()
    }
}
