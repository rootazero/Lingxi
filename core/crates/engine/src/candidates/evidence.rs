use std::cmp::Ordering;
use std::collections::HashMap;

use dict::WordId;

use crate::types::{Candidate, CandidateKind};

mod sort;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum CoverageState {
    Invalid,
    Partial,
    Completion,
    Complete,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SourceTier {
    Raw,
    Secondary,
    Domain,
    Personal,
    User,
    Primary,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct CoverageEvidence {
    pub(crate) key_span: u16,
    pub(crate) full: bool,
    pub(crate) exact_reading: bool,
    pub(crate) correction: u8,
    pub(crate) prefix: bool,
    pub(crate) partial: bool,
    pub(crate) complete: bool,
    /// The reading is the standard segmentation of the input keys. A confirmed expression may
    /// have been typed with another split of the same keys; it must not outrank the standard
    /// reading of the very same keys.
    pub(crate) standard_reading: bool,
    pub(crate) added_syllables: usize,
}

impl CoverageEvidence {
    pub(crate) fn new(
        key_span: u16,
        full: bool,
        exact_reading: bool,
        prefix: bool,
        partial: bool,
        complete: bool,
    ) -> Self {
        Self {
            key_span,
            full,
            exact_reading,
            correction: 0,
            prefix,
            partial,
            complete,
            standard_reading: true,
            added_syllables: 0,
        }
    }

    pub(crate) fn with_correction(mut self, correction: u8) -> Self {
        self.correction = correction;
        self.exact_reading &= correction == 0;
        self
    }

    pub(crate) fn with_added_syllables(mut self, added: usize) -> Self {
        self.added_syllables = added;
        self
    }

    pub(crate) fn with_standard_reading(mut self, standard: bool) -> Self {
        self.standard_reading = standard;
        self
    }

    fn state(&self) -> CoverageState {
        if !self.complete && !self.prefix && !self.partial && !self.full {
            return CoverageState::Invalid;
        }
        if self.complete && self.full {
            return CoverageState::Complete;
        }
        if self.prefix {
            return CoverageState::Completion;
        }
        CoverageState::Partial
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SourceEvidence {
    pub(crate) kind: CandidateKind,
    pub(crate) tier: SourceTier,
    pub(crate) learned: bool,
}

impl SourceEvidence {
    pub(crate) fn new(kind: CandidateKind, tier: SourceTier, learned: bool) -> Self {
        Self {
            kind,
            tier,
            learned,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct ScoreEvidence {
    pub(crate) effective: f32,
    pub(crate) model: f32,
    pub(crate) learner: f32,
    pub(crate) personal: f32,
    pub(crate) uses: u32,
}

impl ScoreEvidence {
    pub(crate) fn new(model: f32, learner: f32, personal: f32, uses: u32) -> Self {
        Self {
            effective: finite_or_floor(model),
            model: finite_or_floor(model),
            learner: finite_or_floor(learner),
            personal: finite_or_floor(personal),
            uses,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct StableEvidence {
    pub(crate) word_id: Option<WordId>,
    pub(crate) text: String,
    pub(crate) generation: usize,
}

impl StableEvidence {
    pub(crate) fn new(word_id: Option<WordId>, text: impl Into<String>, generation: usize) -> Self {
        Self {
            word_id,
            text: text.into(),
            generation,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ResourcePolicy {
    Normal,
    ShuangpinFallback,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct CandidateEvidence {
    pub(crate) candidate: Candidate,
    pub(crate) coverage: CoverageEvidence,
    pub(crate) source: SourceEvidence,
    pub(crate) score: ScoreEvidence,
    pub(crate) stable: StableEvidence,
    pub(crate) canonical_reading: Vec<u16>,
    pub(crate) established_tick: Option<u32>,
    resource_anchor: Option<String>,
}

impl CandidateEvidence {
    pub(crate) fn new(
        candidate: Candidate,
        coverage: CoverageEvidence,
        source: SourceEvidence,
        score: ScoreEvidence,
        stable: StableEvidence,
    ) -> Self {
        Self {
            candidate,
            coverage,
            source,
            score,
            stable,
            canonical_reading: Vec::new(),
            established_tick: None,
            resource_anchor: None,
        }
    }

    pub(crate) fn with_reading(mut self, reading: Vec<u16>) -> Self {
        self.canonical_reading = reading;
        self
    }

    pub(crate) fn with_resource_anchor(mut self, anchor: impl Into<String>) -> Self {
        self.resource_anchor = Some(anchor.into());
        self
    }

    fn text(&self) -> &str {
        &self.stable.text
    }
}

pub(crate) fn compare_evidence(a: &CandidateEvidence, b: &CandidateEvidence) -> Ordering {
    coverage_cmp(&a.coverage, &b.coverage)
        .then_with(|| {
            b.coverage
                .standard_reading
                .cmp(&a.coverage.standard_reading)
        })
        .then_with(|| {
            if a.candidate.kind == CandidateKind::Completion
                && b.candidate.kind == CandidateKind::Completion
            {
                a.coverage.added_syllables.cmp(&b.coverage.added_syllables)
            } else {
                Ordering::Equal
            }
        })
        .then_with(|| score_cmp(&a.score, &b.score))
        .then_with(|| source_cmp(&a.source, &b.source))
        .then_with(|| a.canonical_reading.cmp(&b.canonical_reading))
        .then_with(|| a.stable.text.cmp(&b.stable.text))
        .then_with(|| a.stable.word_id.cmp(&b.stable.word_id))
}

/// Merge comparable facts before sorting; submission ownership does not discard a stronger score.
pub(crate) fn merge_evidence(mut entries: Vec<CandidateEvidence>) -> Vec<CandidateEvidence> {
    // Preference annotation changes scores, not identities. Reuse its already merged table.
    // Strict ordering matters: equal identities must still fold their score/owner evidence.
    if entries.is_sorted_by(|a, b| compare_identity(a, b).is_lt()) {
        return entries;
    }
    // Stable identity ordering matches the former tree key and preserves first-owner ties.
    // Fold adjacent identities in this allocation, without moving every unique row to a new table.
    sort::by_reference(&mut entries, compare_identity);
    entries.dedup_by(|entry, old| {
        if !compare_identity(old, entry).is_eq() {
            return false;
        }
        let effective = old.score.effective.max(entry.score.effective);
        let preferred = old.established_tick.max(entry.established_tick);
        let owner = entry
            .stable
            .word_id
            .is_some()
            .cmp(&old.stable.word_id.is_some())
            .then_with(|| source_cmp(&old.source, &entry.source))
            .then_with(|| old.stable.word_id.cmp(&entry.stable.word_id));
        if owner.is_gt() {
            std::mem::swap(old, entry);
        }
        old.score.effective = effective;
        old.established_tick = preferred;
        true
    });
    entries
}

fn compare_identity(a: &CandidateEvidence, b: &CandidateEvidence) -> Ordering {
    a.canonical_reading
        .cmp(&b.canonical_reading)
        .then_with(|| a.stable.text.cmp(&b.stable.text))
        .then_with(|| a.coverage.key_span.cmp(&b.coverage.key_span))
        .then_with(|| a.coverage.full.cmp(&b.coverage.full))
        .then_with(|| a.coverage.exact_reading.cmp(&b.coverage.exact_reading))
        .then_with(|| a.coverage.correction.cmp(&b.coverage.correction))
        .then_with(|| a.coverage.prefix.cmp(&b.coverage.prefix))
        .then_with(|| a.coverage.partial.cmp(&b.coverage.partial))
        .then_with(|| a.coverage.complete.cmp(&b.coverage.complete))
        .then_with(|| {
            a.coverage
                .standard_reading
                .cmp(&b.coverage.standard_reading)
        })
}

pub(crate) fn sort_evidence(entries: &mut [CandidateEvidence]) {
    sort::by_reference(entries, compare_evidence);
}

/// librime's reliable-phrase rule: a sentence composed on the fly does not lead when the main or
/// user dictionary has an exact word over every syllable (化妆盒, not 化妆+和). Domain words keep
/// competing by score, and an established selection preference still leads.
fn prefer_reliable_phrase(entries: &mut [CandidateEvidence]) {
    let Some(head) = entries.first() else {
        return;
    };
    if head.candidate.kind != CandidateKind::Sentence {
        return;
    }
    let phrase = entries.iter().position(|entry| {
        entry.candidate.kind == CandidateKind::Word
            && entry.stable.word_id.is_some()
            && matches!(entry.source.tier, SourceTier::Primary | SourceTier::User)
            && coverage_cmp(&entry.coverage, &head.coverage).is_eq()
            && entry.coverage.exact_reading
            && entry.coverage.standard_reading == head.coverage.standard_reading
    });
    if let Some(index) = phrase {
        entries[..=index].rotate_right(1);
    }
}

fn wins_same_text(entry: &CandidateEvidence, previous: &CandidateEvidence) -> bool {
    previous
        .established_tick
        .cmp(&entry.established_tick)
        .then_with(|| compare_evidence(entry, previous))
        .is_lt()
}

pub(crate) fn sort_and_dedupe(entries: Vec<CandidateEvidence>) -> Vec<CandidateEvidence> {
    let mut entries = merge_evidence(entries);
    let mut best = HashMap::<&str, usize>::with_capacity(entries.len());
    for (index, entry) in entries.iter().enumerate() {
        best.entry(entry.text())
            .and_modify(|old| {
                if wins_same_text(entry, &entries[*old]) {
                    *old = index;
                }
            })
            .or_insert(index);
    }
    // Keep the first merged identity on equal evidence, as the stable full sort did.
    let mut keep = vec![false; entries.len()];
    best.values().for_each(|&index| keep[index] = true);
    drop(best);
    let mut keep = keep.into_iter();
    entries.retain(|_| keep.next() == Some(true));
    sort_evidence(&mut entries);
    prefer_reliable_phrase(&mut entries);
    expose_leading_prefix(&mut entries);
    entries
}

fn expose_leading_prefix(entries: &mut [CandidateEvidence]) {
    // An exact whole-word leader exposes the longest exact word prefix for partial selection.
    // Sentence leaders keep their N-best paths first; shorter prefixes/chars keep their order.
    let Some(leader) = entries.first() else {
        return;
    };
    let exact_word_leader = leader.candidate.kind == CandidateKind::Word
        && leader.coverage.full
        && leader.coverage.complete
        && leader.coverage.exact_reading;
    if !exact_word_leader {
        return;
    }
    if let Some(index) = entries.iter().position(|entry| {
        entry.candidate.kind == CandidateKind::Word
            && entry.canonical_reading.len() >= 2
            && !entry.coverage.full
            && entry.coverage.exact_reading
            && entry.coverage.partial
            && entry.coverage.complete
            && is_leading_prefix(entry, leader)
    }) {
        entries[1..=index].rotate_right(1);
    }
}

/// A promoted partial word must cover a strictly shorter span whose text is a leading prefix of
/// the full-span leader. This prevents an unrelated partial word (e.g. a suffix sharing the same
/// input keys) from jumping ahead of full-span alternatives.
fn is_leading_prefix(prefix: &CandidateEvidence, leader: &CandidateEvidence) -> bool {
    prefix.coverage.key_span < leader.coverage.key_span
        && leader.stable.text.starts_with(prefix.stable.text.as_str())
}

pub(crate) fn sort_and_place_resources(
    mut entries: Vec<CandidateEvidence>,
    policy: ResourcePolicy,
) -> Vec<CandidateEvidence> {
    let mut raw = Vec::new();
    let mut english = Vec::new();
    let mut emoji = Vec::new();
    let mut personal = Vec::new();
    for entry in entries.extract_if(.., |entry| match entry.candidate.kind {
        CandidateKind::Raw | CandidateKind::English | CandidateKind::Emoji => true,
        CandidateKind::PersonalExpression { .. } => {
            entry.coverage.full && entry.coverage.exact_reading
        }
        _ => false,
    }) {
        match entry.candidate.kind {
            CandidateKind::Raw => raw.push(entry),
            CandidateKind::English => english.push(entry),
            CandidateKind::Emoji => emoji.push(entry),
            _ => personal.push(entry),
        }
    }

    let mut output = sort_and_dedupe(entries);
    let converted = output
        .iter()
        .any(|entry| entry.coverage.full && entry.coverage.complete);
    for entry in raw.into_iter().rev() {
        if entry.coverage.full && !converted {
            output.insert(0, entry);
        } else {
            output.push(entry);
        }
    }
    // Canonical merging may enumerate identities lexically; EnglishIndex's frequency order
    // remains authoritative for English completions, independent of the Han comparator.
    english.sort_by_key(|entry| entry.stable.generation);
    if !english.is_empty() {
        let at = output
            .iter()
            .rposition(|entry| full_span_chinese(entry, policy))
            .map_or(0, |index| index + 1);
        output.splice(at..at, english);
    }
    for entry in emoji {
        let Some(anchor) = entry.resource_anchor.as_deref() else {
            continue;
        };
        let Some(_) = output.iter().find(|candidate| {
            candidate.stable.text == anchor
                || (candidate.candidate.kind == CandidateKind::English
                    && candidate.stable.text.eq_ignore_ascii_case(anchor))
        }) else {
            continue;
        };
        output.insert(usize::min(2, output.len()), entry);
    }
    if !personal.is_empty() {
        insert_personal_expressions(&mut output, personal);
    }
    // Stable sorting the promoted prefix is equivalent to replaying each move to front.
    if output.iter().any(|entry| entry.established_tick.is_some()) {
        output.sort_by(|a, b| match (a.established_tick, b.established_tick) {
            (Some(left), Some(right)) => right
                .cmp(&left)
                .then_with(|| a.canonical_reading.cmp(&b.canonical_reading))
                .then_with(|| a.stable.text.cmp(&b.stable.text)),
            (left, right) => right.cmp(&left),
        });
    }
    output
}

fn insert_personal_expressions(
    output: &mut Vec<CandidateEvidence>,
    personal: Vec<CandidateEvidence>,
) {
    let mut additions = sort_and_dedupe(personal);
    // Identity merging may reorder rows. Restore first admission before replaying promotions.
    additions.sort_by_key(|entry| entry.stable.generation);
    additions.retain(|entry| {
        let Some(index) = output.iter().position(|base| base.text() == entry.text()) else {
            return true;
        };
        let base = &output[index];
        // A prefix or spelling correction can display the same text but commit a different reading.
        let same_identity = base.coverage.full
            && base.coverage.complete
            && base.coverage.exact_reading
            && base.coverage.key_span == entry.coverage.key_span
            && base.canonical_reading == entry.canonical_reading;
        if same_identity || !wins_same_text(entry, base) {
            return false;
        }
        output.remove(index);
        true
    });
    let at = usize::from(!output.is_empty());
    output.splice(at..at, additions);
}

fn full_span_chinese(entry: &CandidateEvidence, policy: ResourcePolicy) -> bool {
    if !entry.coverage.full || !entry.coverage.complete {
        return false;
    }
    if !entry.stable.text.chars().any(format::ai_contract::is_han) {
        return false;
    }
    if matches!(policy, ResourcePolicy::ShuangpinFallback) {
        return true;
    }
    // Normal policy: require exact_reading AND word_id to match insert_english anchor logic
    entry.coverage.exact_reading && entry.stable.word_id.is_some()
}

fn coverage_cmp(a: &CoverageEvidence, b: &CoverageEvidence) -> Ordering {
    coverage_rank(b)
        .cmp(&coverage_rank(a))
        .then_with(|| b.full.cmp(&a.full))
        .then_with(|| b.exact_reading.cmp(&a.exact_reading))
        .then_with(|| b.key_span.cmp(&a.key_span))
        .then_with(|| a.correction.cmp(&b.correction))
        .then_with(|| b.complete.cmp(&a.complete))
        .then_with(|| a.partial.cmp(&b.partial))
}

fn source_cmp(a: &SourceEvidence, b: &SourceEvidence) -> Ordering {
    source_rank(b.tier)
        .cmp(&source_rank(a.tier))
        .then_with(|| kind_rank(b.kind).cmp(&kind_rank(a.kind)))
}

fn score_cmp(a: &ScoreEvidence, b: &ScoreEvidence) -> Ordering {
    finite_or_floor(b.effective).total_cmp(&finite_or_floor(a.effective))
}

fn coverage_rank(coverage: &CoverageEvidence) -> u8 {
    // A completion proven against every typed key may outrank a spelling edit,
    // but it must not displace a complete conversion that requires no edit.
    match coverage.state() {
        CoverageState::Invalid => 0,
        CoverageState::Partial => 1,
        CoverageState::Completion if coverage.full && coverage.exact_reading => 4,
        CoverageState::Completion => 2,
        CoverageState::Complete if coverage.correction != 0 => 3,
        CoverageState::Complete => 5,
    }
}

fn source_rank(tier: SourceTier) -> u8 {
    match tier {
        SourceTier::Raw => 0,
        SourceTier::Secondary => 1,
        SourceTier::Domain => 2,
        SourceTier::Personal => 3,
        SourceTier::User => 4,
        SourceTier::Primary => 5,
    }
}

fn kind_rank(kind: CandidateKind) -> u8 {
    match kind {
        CandidateKind::Raw => 0,
        CandidateKind::Completion => 1,
        CandidateKind::Sentence => 2,
        CandidateKind::Char => 3,
        CandidateKind::Word => 4,
        CandidateKind::English => 5,
        CandidateKind::Emoji => 6,
        CandidateKind::Utility { .. } => 8,
        CandidateKind::PersonalExpression { .. } => 7,
        CandidateKind::Wubi86 => 9,
    }
}

fn finite_or_floor(value: f32) -> f32 {
    if value.is_finite() {
        value
    } else {
        f32::NEG_INFINITY
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(
        text: &str,
        kind: CandidateKind,
        coverage: CoverageEvidence,
        tier: SourceTier,
        model: f32,
        word_id: Option<WordId>,
        generation: usize,
    ) -> CandidateEvidence {
        CandidateEvidence::new(
            Candidate {
                text: crate::types::TextRef::Owned(text.to_owned()),
                key_span: coverage.key_span,
                kind,
            },
            coverage,
            SourceEvidence::new(kind, tier, tier == SourceTier::User),
            ScoreEvidence::new(model, 0.0, 0.0, 0),
            StableEvidence::new(word_id, text, generation),
        )
    }

    fn complete(span: u16) -> CoverageEvidence {
        CoverageEvidence::new(span, true, true, false, false, true)
    }

    #[test]
    fn placement_reuses_the_core_table_even_with_a_raw_resource() {
        let mut entries = Vec::with_capacity(12);
        entries.push(entry(
            "好",
            CandidateKind::Char,
            complete(3),
            SourceTier::Primary,
            0.0,
            Some(1),
            0,
        ));
        entries.push(entry(
            "hao",
            CandidateKind::Raw,
            complete(3),
            SourceTier::Raw,
            0.0,
            None,
            1,
        ));
        let table = entries.as_ptr();
        let result = sort_and_place_resources(entries, ResourcePolicy::Normal);
        assert_eq!(result.as_ptr(), table);
        assert_eq!(result[0].text(), "好");
        assert_eq!(result[1].text(), "hao");
    }

    #[test]
    fn canonical_merge_reuses_table_for_unique_evidence() {
        for reverse in [false, true] {
            let mut entries: Vec<_> = ["星", "湾", "客"]
                .into_iter()
                .enumerate()
                .map(|(index, text)| {
                    entry(
                        text,
                        CandidateKind::Char,
                        complete(3),
                        SourceTier::Primary,
                        -1.0,
                        Some(index as u32),
                        index,
                    )
                    .with_reading(vec![index as u16 + 1])
                })
                .collect();
            if reverse {
                entries.reverse();
            }
            let table_storage = entries.as_ptr();
            let result = merge_evidence(entries);
            assert_eq!(result.len(), 3);
            assert_eq!(result[0].canonical_reading, [1]);
            assert_eq!(
                result.as_ptr(),
                table_storage,
                "canonical merging must reuse the table even when sorting it; reverse={reverse}"
            );
        }
    }

    #[test]
    fn canonical_merge_moves_unique_owned_text_and_reading() {
        let evidence = entry(
            "星湾来客",
            CandidateKind::Word,
            complete(12),
            SourceTier::Domain,
            -3.0,
            Some(42),
            0,
        )
        .with_reading(vec![1, 2, 3, 4]);
        let text_storage = evidence.stable.text.as_ptr();
        let reading_storage = evidence.canonical_reading.as_ptr();
        let result = merge_evidence(vec![evidence]);
        assert_eq!(result.len(), 1);
        assert_eq!(
            result[0].stable.text.as_ptr(),
            text_storage,
            "canonical merging must move an owned unique identity, not clone its text"
        );
        assert_eq!(result[0].canonical_reading.as_ptr(), reading_storage);
    }

    #[test]
    fn identity_order_matches_all_former_tree_key_fields() {
        let base = entry(
            "星湾",
            CandidateKind::Word,
            complete(7),
            SourceTier::Primary,
            -3.0,
            Some(1),
            0,
        )
        .with_reading(vec![1, 2]);
        let mut variants = vec![base.clone()];
        for field in 0..10 {
            let mut changed = base.clone();
            match field {
                0 => changed.canonical_reading = vec![1, 3],
                1 => changed.stable.text = "星岸".into(),
                2 => changed.coverage.key_span = 8,
                3 => changed.coverage.full = false,
                4 => changed.coverage.exact_reading = false,
                5 => changed.coverage.prefix = true,
                6 => changed.coverage.partial = true,
                7 => changed.coverage.complete = false,
                8 => changed.coverage.standard_reading = false,
                _ => {
                    changed.stable.word_id = Some(2);
                    changed.coverage.added_syllables = 3;
                }
            }
            variants.push(changed);
        }
        let key = |entry: &CandidateEvidence| {
            let c = &entry.coverage;
            (
                entry.canonical_reading.clone(),
                entry.stable.text.clone(),
                c.key_span,
                (
                    c.full,
                    c.exact_reading,
                    c.prefix,
                    c.partial,
                    c.complete,
                    c.standard_reading,
                ),
            )
        };
        for a in &variants {
            for b in &variants {
                assert_eq!(compare_identity(a, b), key(a).cmp(&key(b)));
            }
        }
    }

    #[test]
    fn canonical_merge_retains_max_score_preference_and_static_owner() {
        let owner = entry(
            "星湾",
            CandidateKind::Word,
            complete(7),
            SourceTier::Primary,
            -9.0,
            Some(1),
            2,
        )
        .with_reading(vec![1, 2]);
        let mut stronger = entry(
            "星湾",
            CandidateKind::Sentence,
            complete(7),
            SourceTier::Personal,
            4.0,
            None,
            1,
        )
        .with_reading(vec![1, 2]);
        stronger.established_tick = Some(12);
        for inputs in [vec![owner.clone(), stronger.clone()], vec![stronger, owner]] {
            let result = merge_evidence(inputs);
            assert_eq!(result.len(), 1);
            assert_eq!(result[0].stable.word_id, Some(1));
            assert_eq!(result[0].candidate.kind, CandidateKind::Word);
            assert_eq!(result[0].score.effective, 4.0);
            assert_eq!(result[0].established_tick, Some(12));
        }
    }

    #[test]
    fn full_exact_word_beats_segmented_sentence() {
        let word = entry(
            "是以",
            CandidateKind::Word,
            complete(5),
            SourceTier::Primary,
            -20.0,
            Some(1),
            0,
        );
        let sentence = entry(
            "是以",
            CandidateKind::Sentence,
            CoverageEvidence::new(5, false, true, false, false, true),
            SourceTier::Primary,
            0.0,
            None,
            1,
        );
        assert_eq!(compare_evidence(&word, &sentence), Ordering::Less);
    }

    #[test]
    fn full_exact_multi_word_sentence_keeps_sentence_kind() {
        let candidate = entry(
            "组合词",
            CandidateKind::Sentence,
            complete(6),
            SourceTier::Primary,
            0.0,
            None,
            0,
        );
        assert_eq!(candidate.candidate.kind, CandidateKind::Sentence);
        assert!(candidate.coverage.full && candidate.coverage.exact_reading);
    }

    #[test]
    fn complete_candidate_beats_partial_completion() {
        let complete = entry(
            "组合",
            CandidateKind::Word,
            complete(4),
            SourceTier::Primary,
            -10.0,
            Some(1),
            0,
        );
        let completion = entry(
            "组合词",
            CandidateKind::Completion,
            CoverageEvidence::new(4, false, true, true, false, false),
            SourceTier::Primary,
            100.0,
            Some(2),
            1,
        );
        assert_eq!(compare_evidence(&complete, &completion), Ordering::Less);
    }

    #[test]
    fn exact_full_span_completion_stays_behind_exact_words_but_beats_correction() {
        let exact_word = entry(
            "输入法",
            CandidateKind::Word,
            complete(8),
            SourceTier::Primary,
            -10.0,
            Some(0),
            0,
        );
        let exact_completion = entry(
            "输入法设置",
            CandidateKind::Completion,
            CoverageEvidence::new(8, true, true, true, false, false).with_added_syllables(2),
            SourceTier::Primary,
            -20.0,
            Some(1),
            1,
        );
        let correction = entry(
            "输入码",
            CandidateKind::Sentence,
            complete(8).with_correction(1),
            SourceTier::Primary,
            0.0,
            None,
            2,
        );
        let partial_completion = entry(
            "输入模式",
            CandidateKind::Completion,
            CoverageEvidence::new(7, false, true, true, false, false).with_added_syllables(2),
            SourceTier::Primary,
            100.0,
            Some(3),
            3,
        );
        let entries = sort_and_dedupe(vec![
            correction,
            partial_completion,
            exact_completion,
            exact_word,
        ]);
        assert_eq!(
            entries.iter().map(|entry| entry.text()).collect::<Vec<_>>(),
            ["输入法", "输入法设置", "输入码", "输入模式"]
        );
    }

    #[test]
    fn longest_exact_word_prefix_follows_full_span_leader() {
        let leader = entry(
            "想去字节上班",
            CandidateKind::Word,
            complete(20),
            SourceTier::Primary,
            100.0,
            Some(0),
            0,
        );
        let alternate = entry(
            "想去字节商办",
            CandidateKind::Word,
            complete(20),
            SourceTier::Primary,
            50.0,
            Some(1),
            1,
        );
        let prefix = entry(
            "想去字节",
            CandidateKind::Word,
            CoverageEvidence::new(12, false, true, false, true, true),
            SourceTier::Primary,
            -100.0,
            Some(2),
            2,
        )
        .with_reading(vec![1, 2, 3, 4]);
        let entries = sort_and_dedupe(vec![alternate, prefix, leader]);

        assert_eq!(
            entries
                .iter()
                .map(|entry| entry.stable.text.as_str())
                .collect::<Vec<_>>(),
            ["想去字节上班", "想去字节", "想去字节商办"]
        );
    }

    #[test]
    fn unrelated_partial_word_stays_behind_full_span_alternatives() {
        let leader = entry(
            "横向候选词",
            CandidateKind::Word,
            complete(17),
            SourceTier::Primary,
            100.0,
            Some(0),
            0,
        );
        let alternate = entry(
            "横向后选词",
            CandidateKind::Word,
            complete(17),
            SourceTier::Primary,
            50.0,
            Some(1),
            1,
        );
        let suffix = entry(
            "候选词",
            CandidateKind::Word,
            CoverageEvidence::new(10, false, true, false, true, true),
            SourceTier::Primary,
            -100.0,
            Some(2),
            2,
        )
        .with_reading(vec![1, 2, 3]);
        let entries = sort_and_dedupe(vec![suffix, alternate, leader]);

        assert_eq!(
            entries
                .iter()
                .map(|entry| entry.stable.text.as_str())
                .collect::<Vec<_>>(),
            ["横向候选词", "横向后选词", "候选词"]
        );
    }

    #[test]
    fn exact_word_over_every_syllable_outranks_a_higher_scored_sentence() {
        // 化妆盒 must not lose to the composed 化妆+和, even when the static
        // sentence score is higher (librime's reliable-phrase rule).
        let reading = vec![1, 2, 3];
        let sentence = entry(
            "化妆和",
            CandidateKind::Sentence,
            complete(11),
            SourceTier::Primary,
            -14.0,
            None,
            0,
        )
        .with_reading(reading.clone());
        let word = entry(
            "化妆盒",
            CandidateKind::Word,
            complete(11),
            SourceTier::Primary,
            -15.0,
            Some(1),
            1,
        )
        .with_reading(reading);
        let entries = sort_and_dedupe(vec![sentence, word]);

        assert_eq!(
            entries.iter().map(|entry| entry.text()).collect::<Vec<_>>(),
            ["化妆盒", "化妆和"]
        );
    }

    #[test]
    fn sentence_leader_keeps_its_nbest_paths_first() {
        let leader = entry(
            "想去字节上班",
            CandidateKind::Sentence,
            complete(20),
            SourceTier::Primary,
            100.0,
            None,
            0,
        );
        let alternate = entry(
            "想去字节商办",
            CandidateKind::Sentence,
            complete(20),
            SourceTier::Primary,
            50.0,
            Some(1),
            1,
        );
        let prefix = entry(
            "想去字节",
            CandidateKind::Word,
            CoverageEvidence::new(12, false, true, false, true, true),
            SourceTier::Primary,
            -100.0,
            Some(2),
            2,
        )
        .with_reading(vec![1, 2, 3, 4]);
        let entries = sort_and_dedupe(vec![prefix, alternate, leader]);

        assert_eq!(
            entries
                .iter()
                .map(|entry| entry.stable.text.as_str())
                .collect::<Vec<_>>(),
            ["想去字节上班", "想去字节商办", "想去字节"]
        );
    }

    #[test]
    fn effective_score_precedes_primary_source_tie_break() {
        let primary = entry(
            "词",
            CandidateKind::Word,
            complete(2),
            SourceTier::Primary,
            -10.0,
            Some(1),
            0,
        );
        let domain = entry(
            "词",
            CandidateKind::Word,
            complete(2),
            SourceTier::Domain,
            100.0,
            Some(2),
            1,
        );
        let secondary = entry(
            "词二",
            CandidateKind::Word,
            complete(2),
            SourceTier::Secondary,
            100.0,
            Some(3),
            2,
        );
        assert_eq!(compare_evidence(&primary, &domain), Ordering::Greater);
        assert_eq!(compare_evidence(&primary, &secondary), Ordering::Greater);
    }

    #[test]
    fn old_learned_flag_does_not_replace_an_active_preference() {
        let user = entry(
            "豪的",
            CandidateKind::Word,
            complete(5),
            SourceTier::User,
            -100.0,
            Some(2),
            1,
        );
        let primary = entry(
            "好的",
            CandidateKind::Word,
            complete(5),
            SourceTier::Primary,
            100.0,
            Some(1),
            0,
        );

        assert_eq!(compare_evidence(&user, &primary), Ordering::Greater);
    }

    #[test]
    fn non_finite_scores_use_a_deterministic_fallback() {
        let finite = entry(
            "甲",
            CandidateKind::Word,
            complete(1),
            SourceTier::Primary,
            -1.0,
            Some(1),
            0,
        );
        let nan = entry(
            "乙",
            CandidateKind::Word,
            complete(1),
            SourceTier::Primary,
            f32::NAN,
            Some(2),
            1,
        );
        assert_eq!(nan.score.model, f32::NEG_INFINITY);
        assert_eq!(compare_evidence(&finite, &nan), Ordering::Less);
    }

    #[test]
    fn mutated_non_finite_scores_use_a_deterministic_fallback() {
        let finite = ScoreEvidence::new(0.0, 0.0, 0.0, 0);
        for invalid in [f32::NAN, f32::INFINITY, f32::NEG_INFINITY] {
            let mut mutated = finite;
            mutated.effective = invalid;
            assert_eq!(score_cmp(&finite, &mutated), Ordering::Less);
            assert_eq!(score_cmp(&mutated, &finite), Ordering::Greater);
        }
        let mut diagnostics = finite;
        diagnostics.model = -100.0;
        diagnostics.learner = 200.0;
        diagnostics.personal = -300.0;
        diagnostics.uses = u32::MAX;
        assert_eq!(
            score_cmp(&finite, &diagnostics),
            Ordering::Equal,
            "only the joint score decides ranking"
        );
    }

    #[test]
    fn text_dedupe_preserves_merged_identity_ties() {
        let mut first = entry(
            "同",
            CandidateKind::Word,
            complete(1),
            SourceTier::Primary,
            0.0,
            None,
            0,
        );
        first.canonical_reading = vec![1];
        let mut second = first.clone();
        second.canonical_reading = vec![2];
        for input in [vec![first.clone(), second.clone()], vec![second, first]] {
            let result = sort_and_dedupe(input);
            assert_eq!(result.len(), 1);
            assert_eq!(result[0].canonical_reading, vec![1]);
        }
    }

    #[test]
    fn equal_evidence_uses_stable_tie_order_and_deduplicates_after_sorting() {
        let later = entry(
            "同",
            CandidateKind::Word,
            complete(1),
            SourceTier::Primary,
            0.0,
            Some(2),
            9,
        );
        let earlier = entry(
            "同",
            CandidateKind::Word,
            complete(1),
            SourceTier::Primary,
            0.0,
            Some(1),
            1,
        );
        let other = entry(
            "別",
            CandidateKind::Word,
            complete(1),
            SourceTier::Primary,
            0.0,
            Some(3),
            2,
        );
        let result = sort_and_dedupe(vec![later, other, earlier]);
        assert_eq!(result.len(), 2);
        let same = result
            .iter()
            .find(|entry| entry.stable.text == "同")
            .unwrap();
        assert_eq!(same.stable.word_id, Some(1));
        assert!(result.iter().any(|entry| entry.stable.text == "別"));
    }
}
