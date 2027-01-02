//! Exact personal rows form one admission-ordered run after the base head. Promotions and
//! same-text conflicts must reach the regular comparator even outside the requested page.
use super::{Candidate, CandidateEvidence, CandidateKind, Engine, PersonalExpression, Recalled};
use crate::{PersonalExpressionIndex, SyllableSpec};
use std::collections::BTreeSet;

pub(in crate::engine) struct Window {
    offset: usize,
    limit: usize,
    pending: Vec<PersonalExpression>,
}

struct Bucket {
    key: Vec<u16>,
    len: usize,
    // Positions excluded from ordinary admission order, including already-owned rows.
    excluded: BTreeSet<usize>,
    required: BTreeSet<usize>,
}

impl Bucket {
    fn exclude_base(&mut self, index: &dyn PersonalExpressionIndex, base: &[CandidateEvidence]) {
        for entry in base {
            let Some(at) = index.position(&self.key, &entry.stable.text) else {
                continue;
            };
            // An exact base owner receives preference evidence directly. It takes priority
            // over partial or alternate-reading matches regardless of enumeration order.
            if entry.coverage.full
                && entry.coverage.exact_reading
                && entry.canonical_reading == self.key
            {
                self.excluded.insert(at);
                self.required.remove(&at);
            } else {
                self.reserve(at);
            }
        }
    }

    fn reserve(&mut self, at: usize) {
        if self.excluded.insert(at) {
            self.required.insert(at);
        }
    }

    fn reserve_text(&mut self, index: &dyn PersonalExpressionIndex, text: &str) {
        if let Some(at) = index.position(&self.key, text) {
            self.reserve(at);
        }
    }

    /// Seek past ordinary rows only. Required rows are merged independently.
    fn start(&self, skip: usize) -> usize {
        let mut start = skip;
        for &at in &self.excluded {
            if at >= start {
                break;
            }
            start += 1;
        }
        start
    }
}

impl Window {
    pub(in crate::engine) fn new(offset: usize, limit: usize) -> Self {
        Self {
            offset,
            limit,
            pending: Vec::new(),
        }
    }

    // Provisional indices are private to this assembly. Publish tokens only after filtering.
    pub(super) fn defer(&mut self, expression: PersonalExpression) -> u64 {
        let index = self.pending.len();
        self.pending.push(expression);
        index as u64
    }

    pub(in crate::engine) fn finish(
        self,
        engine: &Engine,
        candidates: Vec<Candidate>,
    ) -> Vec<Candidate> {
        let Some(at) = crate::engine::checked_index(self.offset, candidates.len()) else {
            return Vec::new();
        };
        candidates
            .into_iter()
            .skip(at)
            .take(self.limit)
            .filter_map(|mut candidate| {
                if let CandidateKind::PersonalExpression { token_id } = &mut candidate.kind {
                    let expression = self.pending.get(*token_id as usize)?;
                    *token_id =
                        engine.register_expression(expression.clone(), candidate.key_span)?;
                }
                Some(candidate)
            })
            .collect()
    }

    pub(super) fn recall(
        &mut self,
        engine: &Engine,
        index: &dyn PersonalExpressionIndex,
        keys: Vec<Vec<u16>>,
        base: &[CandidateEvidence],
        recalled: &mut Vec<Recalled>,
        standard: Option<usize>,
    ) {
        let mut buckets: Vec<_> = keys
            .iter()
            .filter_map(|key| {
                let len = index.count(key);
                (len > 0).then(|| Bucket {
                    key: key.clone(),
                    len,
                    excluded: BTreeSet::new(),
                    required: BTreeSet::new(),
                })
            })
            .collect();
        if buckets.is_empty() {
            return;
        }
        let promotions =
            Self::reserve_conflicts(engine, index, &keys, &mut buckets, base, recalled);
        // Count conservatively how many entries can precede the ordinary admission run.
        let before = 1 + engine.utility_candidates.len() + promotions + recalled.len();
        let skip = self.offset.saturating_sub(before);
        if let [bucket] = buckets.as_slice()
            && engine.auxiliary.code().is_empty()
        {
            let skipped = skip.min(bucket.len.saturating_sub(bucket.excluded.len() + 1));
            self.offset -= skipped;
            let rows =
                ordinary(index, bucket, skipped).take(self.offset.saturating_add(self.limit));
            recalled.extend(rows.map(|entry| exact(entry, engine.keys().len() as u16)));
        } else {
            // The standard reading wins equal-text ties, then the canonical key.
            buckets.sort_by_key(|b| standard.is_some_and(|n| b.key.len() > n));
            self.merge_readings(engine, index, &buckets, skip, recalled);
        }
    }

    fn reserve_conflicts(
        engine: &Engine,
        index: &dyn PersonalExpressionIndex,
        keys: &[Vec<u16>],
        buckets: &mut [Bucket],
        base: &[CandidateEvidence],
        recalled: &mut Vec<Recalled>,
    ) -> usize {
        let preferred = engine
            .learner
            .as_ref()
            .map_or_else(Vec::new, |l| l.selection_preferences(keys));
        for bucket in buckets.iter_mut() {
            bucket.exclude_base(index, base);
            for row in &preferred {
                bucket.reserve_text(index, &row.target.text);
            }
            for row in recalled.iter() {
                bucket.reserve_text(index, &row.expression.text);
            }
            reserve_missing_owners(engine, index, bucket);
        }
        // Protected identities are resolved by the regular comparator, including history.
        let span = engine.keys().len() as u16;
        for bucket in buckets.iter() {
            recalled.extend(
                bucket
                    .required
                    .iter()
                    .filter_map(|&at| index.entry(&bucket.key, at))
                    .map(|entry| exact(entry, span)),
            );
        }
        preferred.len()
    }

    // Auxiliary filtering and different splits can omit an arbitrary number of rows.
    // Keep one borrowed head per stream, materializing only the visible range.
    fn merge_readings(
        &mut self,
        engine: &Engine,
        index: &dyn PersonalExpressionIndex,
        buckets: &[Bucket],
        mut skip: usize,
        recalled: &mut Vec<Recalled>,
    ) {
        let code = engine.auxiliary.code();
        let mut streams = buckets
            .iter()
            .enumerate()
            .map(|(i, bucket)| {
                ordinary(index, bucket, 0)
                    .filter(move |(_, row)| {
                        code.is_empty()
                            || engine
                                .auxiliary_index
                                .as_ref()
                                .is_none_or(|aux| aux.any_code_starts_with(&row.text, code))
                    })
                    .filter(move |(_, row)| {
                        !buckets[..i]
                            .iter()
                            .any(|b| index.position(&b.key, &row.text).is_some())
                    })
                    .peekable()
            })
            .collect::<Vec<_>>();
        for _ in 0..self.offset.saturating_add(self.limit) {
            let next = streams
                .iter_mut()
                .enumerate()
                .filter_map(|(i, stream)| Some((stream.peek()?.0, i)))
                .min();
            let Some((_, i)) = next else {
                break;
            };
            let Some(entry) = streams[i].next() else {
                break;
            };
            if skip > 0 {
                skip -= 1;
                self.offset -= 1;
            } else {
                recalled.push(exact(entry, engine.keys().len() as u16));
            }
        }
    }
}

fn ordinary<'a>(
    index: &'a dyn PersonalExpressionIndex,
    bucket: &'a Bucket,
    skip: usize,
) -> impl Iterator<Item = (u64, &'a PersonalExpression)> {
    (bucket.start(skip)..bucket.len)
        .filter(|at| !bucket.excluded.contains(at))
        .filter_map(|at| index.entry(&bucket.key, at))
}

fn exact((admission, row): (u64, &PersonalExpression), span: u16) -> Recalled {
    Recalled {
        expression: row.clone(),
        span,
        exact: true,
        admission,
    }
}

fn reserve_missing_owners(
    engine: &Engine,
    index: &dyn PersonalExpressionIndex,
    bucket: &mut Bucket,
) {
    if bucket.key.len() > crate::MAX_SYLLABLES {
        return;
    }
    let specs: Vec<_> = bucket
        .key
        .iter()
        .copied()
        .map(SyllableSpec::exact)
        .collect();
    let lexicon = engine.lexicon();
    for id in lexicon.lookup(&specs, usize::MAX) {
        if !lexicon.is_personal_expression(id)
            && let Some(text) = lexicon.text(id)
        {
            bucket.reserve_text(index, text);
        }
    }
}
