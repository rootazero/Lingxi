use std::cmp::Ordering;
use std::collections::HashSet;

use dict::WordId;

use crate::types::{Candidate, CandidateKind};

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
    pub(crate) prefix: bool,
    pub(crate) partial: bool,
    pub(crate) complete: bool,
    /// The reading is the standard segmentation of the input keys. A confirmed expression may
    /// have been typed with another split of the same keys; it must not outrank the standard
    /// reading of the very same keys.
    pub(crate) standard_reading: bool,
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
            prefix,
            partial,
            complete,
            standard_reading: true,
        }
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
    pub(crate) model: f32,
    pub(crate) learner: f32,
    pub(crate) personal: f32,
    pub(crate) uses: u32,
}

impl ScoreEvidence {
    pub(crate) fn new(model: f32, learner: f32, personal: f32, uses: u32) -> Self {
        Self {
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
            resource_anchor: None,
        }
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
        .then_with(|| source_cmp(&a.source, &b.source))
        .then_with(|| score_cmp(&a.score, &b.score))
        .then_with(|| a.stable.word_id.cmp(&b.stable.word_id))
        .then_with(|| a.stable.text.cmp(&b.stable.text))
        .then_with(|| a.stable.generation.cmp(&b.stable.generation))
}

pub(crate) fn sort_and_dedupe(mut entries: Vec<CandidateEvidence>) -> Vec<CandidateEvidence> {
    entries.sort_by(compare_evidence);
    let mut seen = HashSet::with_capacity(entries.len());
    entries
        .into_iter()
        .filter(|entry| seen.insert(entry.text().to_owned()))
        .collect()
}

pub(crate) fn sort_and_place_resources(
    entries: Vec<CandidateEvidence>,
    policy: ResourcePolicy,
) -> Vec<CandidateEvidence> {
    let mut raw = Vec::new();
    let mut english = Vec::new();
    let mut emoji = Vec::new();
    let mut core = Vec::new();
    for entry in entries {
        match entry.candidate.kind {
            CandidateKind::Raw => raw.push(entry),
            CandidateKind::English => english.push(entry),
            CandidateKind::Emoji => emoji.push(entry),
            _ => core.push(entry),
        }
    }

    let mut output = sort_and_dedupe(core);
    for entry in raw.into_iter().rev() {
        output.insert(0, entry);
    }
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
        let Some(index) = output.iter().rposition(|candidate| {
            candidate.stable.text == anchor
                || (candidate.candidate.kind == CandidateKind::English
                    && candidate.stable.text.eq_ignore_ascii_case(anchor))
        }) else {
            continue;
        };
        output.insert(index + 1, entry);
    }
    output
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
    state_rank(b.state())
        .cmp(&state_rank(a.state()))
        .then_with(|| b.full.cmp(&a.full))
        .then_with(|| b.exact_reading.cmp(&a.exact_reading))
        .then_with(|| b.key_span.cmp(&a.key_span))
        .then_with(|| b.complete.cmp(&a.complete))
        .then_with(|| a.partial.cmp(&b.partial))
        .then_with(|| b.standard_reading.cmp(&a.standard_reading))
}

fn source_cmp(a: &SourceEvidence, b: &SourceEvidence) -> Ordering {
    b.learned
        .cmp(&a.learned)
        .then_with(|| source_rank(b.tier).cmp(&source_rank(a.tier)))
        .then_with(|| kind_rank(b.kind).cmp(&kind_rank(a.kind)))
}

fn score_cmp(a: &ScoreEvidence, b: &ScoreEvidence) -> Ordering {
    finite_or_floor(b.model)
        .total_cmp(&finite_or_floor(a.model))
        .then_with(|| finite_or_floor(b.learner).total_cmp(&finite_or_floor(a.learner)))
        .then_with(|| finite_or_floor(b.personal).total_cmp(&finite_or_floor(a.personal)))
        .then_with(|| b.uses.cmp(&a.uses))
}

fn state_rank(state: CoverageState) -> u8 {
    match state {
        CoverageState::Invalid => 0,
        CoverageState::Partial => 1,
        CoverageState::Completion => 2,
        CoverageState::Complete => 3,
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
        CandidateKind::PersonalExpression { .. } => 7,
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
    fn primary_source_beats_secondary_or_domain_source() {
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
        assert_eq!(compare_evidence(&primary, &domain), Ordering::Less);
        assert_eq!(compare_evidence(&primary, &secondary), Ordering::Less);
    }

    #[test]
    fn learned_user_source_beats_unlearned_primary_source() {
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

        assert_eq!(compare_evidence(&user, &primary), Ordering::Less);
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
        let mut mutated = ScoreEvidence::new(-1.0, -1.0, -1.0, 0);
        mutated.model = f32::NAN;
        mutated.learner = f32::INFINITY;
        mutated.personal = f32::NEG_INFINITY;

        assert_eq!(score_cmp(&finite, &mutated), Ordering::Less);
        assert_eq!(score_cmp(&mutated, &finite), Ordering::Greater);

        let mut model = ScoreEvidence::new(-1.0, 0.0, 0.0, 0);
        model.model = f32::NAN;
        let mut learner = ScoreEvidence::new(0.0, -1.0, 0.0, 0);
        learner.learner = f32::INFINITY;
        let mut personal = ScoreEvidence::new(0.0, 0.0, -1.0, 0);
        personal.personal = f32::NAN;
        assert_eq!(score_cmp(&finite, &model), Ordering::Less);
        assert_eq!(score_cmp(&finite, &learner), Ordering::Less);
        assert_eq!(score_cmp(&finite, &personal), Ordering::Less);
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
