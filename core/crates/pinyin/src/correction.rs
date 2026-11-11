//! Bounded one-edit full-pinyin spans, expressed in original key coordinates.
use crate::keyboard::physical_neighbors;
use crate::quanpin::MAX_SYLLABLE_LEN;
use crate::syllable::syllable_id;

pub const MAX_CORRECTION_PROBES: usize = 512;
pub const MAX_CORRECTION_SPANS: usize = 32;
const MAX_READING_BYTES: usize = MAX_SYLLABLE_LEN * 2;
const MAX_INPUT_BYTES: usize = MAX_READING_BYTES + 1;

/// Selects edit operations without replenishing the shared endpoint budget.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CorrectionPass {
    All,
    PreserveLength,
    ChangeLength,
}

/// Shared across all roots considered for one lattice endpoint.
#[derive(Clone, Debug)]
pub struct CorrectionBudget {
    probes_remaining: usize,
    spans_remaining: usize,
    max_syllables: usize,
    pass: CorrectionPass,
    cache: Vec<CachedSpans>,
}

#[derive(Clone, Debug)]
struct CachedSpans {
    start: usize,
    end: usize,
    raw: Vec<u8>,
    max_syllables: usize,
    pass: CorrectionPass,
    spans: Vec<CorrectionSpan>,
}

impl Default for CorrectionBudget {
    fn default() -> Self {
        Self {
            probes_remaining: MAX_CORRECTION_PROBES,
            spans_remaining: MAX_CORRECTION_SPANS,
            max_syllables: 2,
            pass: CorrectionPass::All,
            cache: Vec::new(),
        }
    }
}

impl CorrectionBudget {
    pub fn set_pass(&mut self, pass: CorrectionPass) -> CorrectionPass {
        std::mem::replace(&mut self.pass, pass)
    }

    pub fn is_exhausted(&self) -> bool {
        self.probes_remaining == 0 || self.spans_remaining == 0
    }
}

/// A validated one/two-syllable proof. Both syllables of a swap remain atomic.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CorrectionSpan {
    syllables: [u16; 2],
    bounds: [usize; 2],
    len: usize,
}

impl CorrectionSpan {
    pub fn syllables(&self) -> &[u16] {
        &self.syllables[..self.len]
    }

    pub fn bounds(&self) -> &[usize] {
        &self.bounds[..self.len]
    }
}

/// Enumerate one-edit proofs ending at `end`, never reading keys beyond it.
/// A trailing apostrophe is folded into the last bound; an interior one blocks edits.
pub fn correction_spans(
    keys: &[u8],
    start: usize,
    end: usize,
    budget: &mut CorrectionBudget,
) -> Vec<CorrectionSpan> {
    let Some(input) = keys.get(start..end) else {
        return Vec::new();
    };
    let raw = input.strip_suffix(b"'").unwrap_or(input);
    if raw.is_empty() || raw.len() > MAX_INPUT_BYTES || !raw.iter().all(u8::is_ascii_lowercase) {
        return Vec::new();
    }
    if let Some(cached) = budget.cache.iter().find(|cached| {
        cached.start == start
            && cached.end == end
            && cached.raw == input
            && cached.max_syllables == budget.max_syllables
            && cached.pass == budget.pass
    }) {
        return cached.spans.clone();
    }
    if budget.is_exhausted() {
        return Vec::new();
    }
    let probes = budget.probes_remaining;
    let spans = collect_spans(raw, start, end, budget);
    if budget.probes_remaining < probes {
        budget.cache.push(CachedSpans {
            start,
            end,
            raw: input.to_vec(),
            max_syllables: budget.max_syllables,
            pass: budget.pass,
            spans: spans.clone(),
        });
    }
    spans
}

fn collect_spans(
    raw: &[u8],
    start: usize,
    end: usize,
    budget: &mut CorrectionBudget,
) -> Vec<CorrectionSpan> {
    let mut out = Vec::new();
    let mut buf = [0; MAX_INPUT_BYTES];
    buf[..raw.len()].copy_from_slice(raw);

    if budget.pass != CorrectionPass::ChangeLength {
        // Swaps first: these have the fewest variants and preserve every original key.
        for at in 0..raw.len().saturating_sub(1) {
            if raw[at] == raw[at + 1] {
                continue;
            }
            buf.swap(at, at + 1);
            let keep_going = record(
                &mut out,
                &buf[..raw.len()],
                start,
                end,
                raw.len(),
                Edit::Same,
                budget,
            );
            buf.swap(at, at + 1);
            if !keep_going {
                return out;
            }
        }
        for (at, &key) in raw.iter().enumerate() {
            for &neighbor in physical_neighbors(key) {
                buf[at] = neighbor;
                let keep_going = record(
                    &mut out,
                    &buf[..raw.len()],
                    start,
                    end,
                    raw.len(),
                    Edit::Same,
                    budget,
                );
                buf[at] = key;
                if !keep_going {
                    return out;
                }
            }
        }
    }
    if budget.pass == CorrectionPass::PreserveLength {
        return out;
    }
    // The user typed one extra key: delete it in the normative reading only.
    for at in 0..raw.len() {
        buf[..at].copy_from_slice(&raw[..at]);
        buf[at..raw.len() - 1].copy_from_slice(&raw[at + 1..]);
        if !record(
            &mut out,
            &buf[..raw.len() - 1],
            start,
            end,
            raw.len(),
            Edit::Remove(at),
            budget,
        ) {
            return out;
        }
    }
    if raw.len() >= MAX_SYLLABLE_LEN * budget.max_syllables {
        return out;
    }
    // The user omitted one key. Do not invent an entirely unconsumed syllable.
    for at in 0..=raw.len() {
        buf[..at].copy_from_slice(&raw[..at]);
        buf[at + 1..raw.len() + 1].copy_from_slice(&raw[at..]);
        for key in b'a'..=b'z' {
            buf[at] = key;
            if !record(
                &mut out,
                &buf[..raw.len() + 1],
                start,
                end,
                raw.len(),
                Edit::Insert(at),
                budget,
            ) {
                return out;
            }
        }
    }
    out
}

/// One-syllable view of the same generator and shared endpoint budget.
pub fn single_syllable_spans(
    keys: &[u8],
    start: usize,
    end: usize,
    budget: &mut CorrectionBudget,
) -> Vec<CorrectionSpan> {
    let max_syllables = budget.max_syllables;
    budget.max_syllables = 1;
    let spans = correction_spans(keys, start, end, budget);
    budget.max_syllables = max_syllables;
    spans
}

#[derive(Clone, Copy)]
enum Edit {
    Same,
    Insert(usize),
    Remove(usize),
}

impl Edit {
    fn original_boundary(self, boundary: usize) -> usize {
        match self {
            Self::Insert(at) if boundary > at => boundary - 1,
            Self::Remove(at) if boundary > at => boundary + 1,
            _ => boundary,
        }
    }
}

fn record(
    out: &mut Vec<CorrectionSpan>,
    bytes: &[u8],
    start: usize,
    end: usize,
    raw_len: usize,
    edit: Edit,
    budget: &mut CorrectionBudget,
) -> bool {
    if bytes.is_empty() || bytes.len() > MAX_SYLLABLE_LEN * budget.max_syllables {
        return !budget.is_exhausted();
    }
    if budget.is_exhausted() {
        return false;
    }
    budget.probes_remaining -= 1;
    let Ok(text) = std::str::from_utf8(bytes) else {
        return !budget.is_exhausted();
    };
    if let Some(id) = syllable_id(text) {
        push(
            out,
            CorrectionSpan {
                syllables: [id, 0],
                bounds: [end, 0],
                len: 1,
            },
            budget,
        );
    }
    if budget.max_syllables == 1 {
        return !budget.is_exhausted();
    }
    for boundary in 1..bytes.len() {
        if budget.spans_remaining == 0 {
            return false;
        }
        let raw_boundary = edit.original_boundary(boundary);
        if raw_boundary == 0 || raw_boundary >= raw_len {
            continue;
        }
        let (left, right) = text.split_at(boundary);
        if let Some((left, right)) = syllable_id(left).zip(syllable_id(right)) {
            push(
                out,
                CorrectionSpan {
                    syllables: [left, right],
                    bounds: [start + raw_boundary, end],
                    len: 2,
                },
                budget,
            );
        }
    }
    !budget.is_exhausted()
}

fn push(out: &mut Vec<CorrectionSpan>, span: CorrectionSpan, budget: &mut CorrectionBudget) {
    if budget.spans_remaining != 0 && !out.contains(&span) {
        out.push(span);
        budget.spans_remaining -= 1;
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used)]
    use super::*;

    fn ids(reading: &[&str]) -> Vec<u16> {
        reading
            .iter()
            .map(|text| syllable_id(text).unwrap())
            .collect()
    }

    #[test]
    fn edit_families_preserve_original_consumption() {
        for raw in [
            b"zhognguo".as_slice(),
            b"zhobgguo",
            b"zhongguoo",
            b"zhonguo",
        ] {
            let spans = correction_spans(raw, 0, raw.len(), &mut CorrectionBudget::default());
            let span = spans
                .iter()
                .find(|span| span.syllables() == ids(&["zhong", "guo"]))
                .unwrap();
            assert_eq!(span.bounds().last(), Some(&raw.len()));
            assert!(span.bounds().windows(2).all(|pair| pair[0] < pair[1]));
        }
    }

    #[test]
    fn apostrophe_and_future_keys_are_hard_boundaries() {
        let plain = correction_spans(b"zhogn", 0, 5, &mut CorrectionBudget::default());
        assert_eq!(
            plain,
            correction_spans(b"zhogn'future", 0, 5, &mut CorrectionBudget::default())
        );
        assert!(correction_spans(b"zho'gn", 0, 6, &mut CorrectionBudget::default()).is_empty());
        let folded = correction_spans(b"zhogn'", 0, 6, &mut CorrectionBudget::default());
        assert!(
            folded
                .iter()
                .any(|span| span.syllables() == ids(&["zhong"]) && span.bounds() == [6])
        );
    }

    #[test]
    fn shared_budget_is_not_reset_by_a_new_root() {
        let mut probes = CorrectionBudget {
            probes_remaining: 1,
            ..CorrectionBudget::default()
        };
        correction_spans(b"zhogn", 0, 5, &mut probes);
        assert_eq!(probes.probes_remaining, 0);
        assert!(correction_spans(b"zhogn", 0, 5, &mut probes).is_empty());
        let mut spans = CorrectionBudget {
            spans_remaining: 1,
            ..CorrectionBudget::default()
        };
        let cached = correction_spans(b"aon", 0, 3, &mut spans);
        assert_eq!(cached.len(), 1);
        assert_eq!(spans.spans_remaining, 0);
        let probes = spans.probes_remaining;
        assert_eq!(correction_spans(b"aon", 0, 3, &mut spans), cached);
        assert_eq!(spans.probes_remaining, probes);
        assert_eq!(spans.spans_remaining, 0);
        assert!(correction_spans(b"ano", 0, 3, &mut spans).is_empty());
    }

    #[test]
    fn edit_passes_share_counters_and_keep_separate_cache_entries() {
        let mut budget = CorrectionBudget::default();
        assert_eq!(
            budget.set_pass(CorrectionPass::PreserveLength),
            CorrectionPass::All
        );
        let spans = correction_spans(b"zhogn", 0, 5, &mut budget);
        assert!(spans.iter().any(|span| span.syllables() == ids(&["zhong"])));
        let remaining = budget.probes_remaining;
        assert_eq!(correction_spans(b"zhogn", 0, 5, &mut budget), spans);
        assert_eq!(budget.probes_remaining, remaining);
        budget.set_pass(CorrectionPass::ChangeLength);
        assert_eq!(budget.probes_remaining, remaining);
        assert!(
            correction_spans(b"zhogn", 0, 5, &mut budget)
                .iter()
                .all(|span| span.syllables() != ids(&["zhong"]))
        );
        assert!(budget.probes_remaining < remaining);
    }

    #[test]
    fn no_syllable_can_consume_only_an_inserted_key_or_separator() {
        let spans = correction_spans(b"a'", 0, 2, &mut CorrectionBudget::default());
        assert!(spans.iter().all(|span| span.syllables().len() == 1));
        assert!(correction_spans(b"'", 0, 1, &mut CorrectionBudget::default()).is_empty());
    }
}
