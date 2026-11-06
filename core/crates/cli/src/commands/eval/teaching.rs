//! 最长文本分段保持固定，再按规范输入选择静态读音；后备选择可审计。
use super::readings::{CanonicalReading, encode};
use engine::lexicon::domain_id;
use engine::{
    CommittedSegment, Dictionary, InputScheme, Lexicon, MAX_SYLLABLES, SegmentSource, WordId,
};
use serde::Serialize;
use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum TeachingCategory {
    Aligned,
    Raw,
    Unmatched,
    Ambiguous,
}

#[derive(Clone, Debug, Serialize)]
pub(super) struct SegmentTeaching {
    pub text: String,
    pub syllables: Vec<String>,
    pub source: &'static str,
    pub reason: Option<TeachingCategory>,
}

pub(super) struct TeachingOutcome {
    pub segments: Vec<CommittedSegment>,
    pub category: TeachingCategory,
    pub details: Vec<SegmentTeaching>,
}

struct Piece<'a> {
    text: &'a str,
    slots: Vec<WordId>,
}

pub(super) struct Teacher<'a> {
    dict: Lexicon<'a>,
    index: BTreeMap<&'a str, Vec<WordId>>,
}

impl<'a> Teacher<'a> {
    pub fn new(base: &'a Dictionary, domain: Option<&'a Dictionary>) -> Self {
        let dict = Lexicon::with_domain(base, domain, None);
        let mut index: BTreeMap<&str, Vec<WordId>> = BTreeMap::new();
        for entry in base.entries() {
            index.entry(entry.text).or_default().push(entry.id);
        }
        if let Some(domain) = domain {
            for entry in domain.entries() {
                index
                    .entry(entry.text)
                    .or_default()
                    .push(domain_id(entry.id));
            }
        }
        for ids in index.values_mut() {
            ids.sort_by(|a, b| {
                dict.logp(*b)
                    .unwrap_or(f32::NEG_INFINITY)
                    .total_cmp(&dict.logp(*a).unwrap_or(f32::NEG_INFINITY))
                    .then(a.cmp(b))
            });
            let mut readings = Vec::new();
            ids.retain(|id| {
                let key = dict.key_of(*id).unwrap_or_default();
                if readings.contains(&key) {
                    false
                } else {
                    readings.push(key);
                    true
                }
            });
        }
        Self { dict, index }
    }

    pub fn resolve(
        &self,
        sentence: &str,
        typed_keys: &str,
        canonical: Option<&CanonicalReading>,
        scheme: InputScheme,
    ) -> TeachingOutcome {
        let pieces = self.segment(sentence);
        let (selected, category) = if pieces.iter().any(|p| p.slots.is_empty()) {
            (None, TeachingCategory::Raw)
        } else if let Some(reading) = canonical {
            // attach 已校验；此处消费规范键，避免把 typed 按键误当教学来源。
            let encoded = encode(&reading.syllables);
            let canonical_valid = encoded
                .as_ref()
                .is_some_and(|(q, x)| q == &reading.quanpin && x == &reading.xiaohe);
            if !canonical_valid {
                return self.outcome(pieces, None, TeachingCategory::Unmatched, true);
            }
            self.annotation_path(sentence, &pieces, reading)
                .map(|ids| (Some(ids), TeachingCategory::Aligned))
                .unwrap_or((None, TeachingCategory::Unmatched))
        } else {
            let paths = self.input_paths(&pieces, typed_keys, &scheme);
            match paths.len() {
                1 => (paths.into_iter().next(), TeachingCategory::Aligned),
                0 => (None, TeachingCategory::Unmatched),
                _ => (None, TeachingCategory::Ambiguous),
            }
        };
        self.outcome(pieces, selected, category, canonical.is_some())
    }

    fn segment<'s>(&self, text: &'s str) -> Vec<Piece<'s>> {
        let starts: Vec<usize> = text
            .char_indices()
            .map(|(i, _)| i)
            .chain(std::iter::once(text.len()))
            .collect();
        let mut pieces = Vec::new();
        let mut i = 0;
        while i + 1 < starts.len() {
            let found = (1..=MAX_SYLLABLES.min(starts.len() - 1 - i))
                .rev()
                .find_map(|n| {
                    let word = text.get(starts[i]..starts[i + n])?;
                    self.index.get(word).map(|ids| {
                        (
                            n,
                            Piece {
                                text: word,
                                slots: ids.clone(),
                            },
                        )
                    })
                });
            let (width, piece) = found.unwrap_or_else(|| {
                (
                    1,
                    Piece {
                        text: text.get(starts[i]..starts[i + 1]).unwrap_or(""),
                        slots: Vec::new(),
                    },
                )
            });
            pieces.push(piece);
            i += width;
        }
        pieces
    }

    fn annotation_path(
        &self,
        sentence: &str,
        pieces: &[Piece<'_>],
        reading: &CanonicalReading,
    ) -> Option<Vec<WordId>> {
        if sentence.chars().count() != reading.syllables.len() {
            return None;
        }
        let mut offset = 0;
        let mut path = Vec::new();
        for piece in pieces {
            let end = offset + piece.text.chars().count();
            let ids = reading.syllables.get(offset..end)?;
            path.push(
                *piece
                    .slots
                    .iter()
                    .find(|&&id| self.dict.key_of(id).as_deref() == Some(ids))?,
            );
            offset = end;
        }
        Some(path)
    }

    fn input_paths(
        &self,
        pieces: &[Piece<'_>],
        keys: &str,
        scheme: &InputScheme,
    ) -> Vec<Vec<WordId>> {
        let mut states = BTreeMap::from([(0usize, vec![Vec::<WordId>::new()])]);
        for piece in pieces {
            let mut next: BTreeMap<usize, Vec<Vec<WordId>>> = BTreeMap::new();
            for (offset, paths) in states {
                for &id in &piece.slots {
                    let Some(ids) = self.dict.key_of(id) else {
                        continue;
                    };
                    let Some(end) = match_keys(keys, offset, &ids, scheme) else {
                        continue;
                    };
                    let target = next.entry(end).or_default();
                    for path in &paths {
                        if target.len() == 2 {
                            break;
                        }
                        let mut path = path.clone();
                        path.push(id);
                        target.push(path);
                    }
                }
            }
            states = next;
        }
        states
            .into_iter()
            .filter(|(offset, _)| {
                keys.as_bytes()
                    .get(*offset..)
                    .is_some_and(|rest| rest.iter().all(|&b| b == b'\''))
            })
            .flat_map(|(_, paths)| paths)
            .take(2)
            .collect()
    }

    fn outcome(
        &self,
        pieces: Vec<Piece<'_>>,
        selected: Option<Vec<WordId>>,
        category: TeachingCategory,
        annotated: bool,
    ) -> TeachingOutcome {
        let mut segments = Vec::new();
        let mut details = Vec::new();
        for (i, piece) in pieces.into_iter().enumerate() {
            let chosen = selected
                .as_ref()
                .and_then(|p| p.get(i))
                .copied()
                .or_else(|| piece.slots.first().copied());
            let syllables = chosen
                .and_then(|id| self.dict.key_of(id))
                .unwrap_or_default();
            let raw = chosen.is_none();
            details.push(SegmentTeaching {
                text: piece.text.into(),
                syllables: syllables
                    .iter()
                    .filter_map(|&id| pinyin::syllable(id).map(str::to_string))
                    .collect(),
                source: if raw {
                    "raw"
                } else if category != TeachingCategory::Aligned {
                    "unigram-fallback"
                } else if annotated {
                    "annotation"
                } else {
                    "input-exact"
                },
                reason: if raw {
                    Some(TeachingCategory::Raw)
                } else {
                    (category != TeachingCategory::Aligned).then_some(category)
                },
            });
            segments.push(CommittedSegment {
                text: piece.text.into(),
                syllables,
                source: chosen
                    .map(SegmentSource::Static)
                    .unwrap_or(SegmentSource::Raw),
                selected: true,
            });
        }
        TeachingOutcome {
            segments,
            category,
            details,
        }
    }
}

#[cfg(test)]
#[path = "teaching/tests.rs"]
mod tests;

fn match_keys(keys: &str, mut offset: usize, ids: &[u16], scheme: &InputScheme) -> Option<usize> {
    for &id in ids {
        while keys.as_bytes().get(offset) == Some(&b'\'') {
            offset += 1;
        }
        let (q, x) = encode(&[id])?;
        let spelling = if *scheme == InputScheme::QuanPin {
            q
        } else {
            x
        };
        if !keys.get(offset..)?.starts_with(&spelling) {
            return None;
        }
        offset += spelling.len();
    }
    Some(offset)
}
