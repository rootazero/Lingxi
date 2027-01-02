//! Capture active choice facts at the proven selection boundary, not from segment.selected.
use super::Engine;
use crate::constants::EXPRESSION_MAX_CHARS;
use crate::selection::selection_context;
use crate::{
    ActiveSelection, CommittedSegment, SelectionContext, SelectionIntent, SelectionTarget,
    SelectionThreshold,
};

impl Engine {
    /// A read-only projection of the same legal candidate evidence used by the comparator.
    /// This never calls itself from candidate construction.
    pub fn current_selection_preference(&self) -> Option<crate::SelectionPreference> {
        let entry = self
            .candidate_evidence(&mut super::personal_expressions::Window::new(0, 1))
            .1
            .into_iter()
            .next()?;
        Some(crate::SelectionPreference {
            established_tick: entry.established_tick?,
            target: SelectionTarget {
                syllables: entry.canonical_reading,
                text: entry.stable.text,
            },
        })
    }

    pub(super) fn apply_selection_evidence(
        &self,
        entries: Vec<crate::candidates::evidence::CandidateEvidence>,
    ) -> Vec<crate::candidates::evidence::CandidateEvidence> {
        let mut entries = crate::candidates::evidence::merge_evidence(entries);
        let readings = self.exact_selection_readings(self.keys());
        let promotion_off = self
            .composition
            .selection_threshold
            .unwrap_or(self.selection_threshold)
            .is_off();
        let stored = match self.learner.as_ref() {
            Some(learner) if !promotion_off => learner.selection_preferences(&readings),
            _ => Vec::new(),
        };
        for entry in &mut entries {
            if entry
                .stable
                .word_id
                .is_some_and(|id| !crate::lexicon::is_user(id))
                && entry.canonical_reading.len() > 1
            {
                entry.score.effective += self.config.whole_word_bonus;
            }
            if !stored.is_empty()
                && entry.coverage.full
                && entry.coverage.complete
                && entry.coverage.exact_reading
                && readings.contains(&entry.canonical_reading)
            {
                entry.established_tick = stored
                    .iter()
                    .filter(|preferred| {
                        entry.stable.text == preferred.target.text
                            && entry.canonical_reading == preferred.target.syllables
                    })
                    .map(|p| p.established_tick)
                    .max();
            }
        }
        entries
    }

    /// Does not change the current frame, revision or the threshold captured by an in-flight input.
    pub fn set_selection_threshold(&mut self, threshold: SelectionThreshold) {
        self.selection_threshold = threshold;
    }

    pub(super) fn exact_selection_readings(&self, keys: &[u8]) -> Vec<Vec<u16>> {
        let mut readings: Vec<_> = crate::dag::paths_from(
            self.config.scheme.clone(),
            &pinyin::EdgeOptions {
                abbrev: false,
                ..pinyin::EdgeOptions::PLAIN
            },
            keys,
            0,
            EXPRESSION_MAX_CHARS,
            self.config.max_paths_per_start,
        )
        .into_iter()
        .filter(|path| path.key_end() == keys.len() && path.spelling.is_exact())
        .map(|path| path.specs.iter().map(|spec| spec.lo).collect::<Vec<_>>())
        .collect();
        readings.sort();
        readings.dedup();
        readings
    }

    pub(super) fn selection_context_for_readings(
        &self,
        readings: Vec<Vec<u16>>,
        selected: &SelectionTarget,
        full_exact: bool,
    ) -> SelectionContext {
        let stored = self
            .learner
            .as_ref()
            .map_or_else(Vec::new, |l| l.selection_preferences(&readings));
        // A competing sentence can be the displayed winner without a dictionary or
        // personal-expression entry. Only the actual promoted head is then incumbent.
        if full_exact && stored.len() > 1 {
            let head = self.current_selection_preference().map(|p| p.target);
            return selection_context(readings, &stored, head.as_slice());
        }
        let lexicon = self.lexicon();
        let mut eligible: Vec<_> = stored
            .iter()
            .filter(|p| {
                lexicon.find(&p.target.syllables, &p.target.text).is_some()
                    || self
                        .learner
                        .as_ref()
                        .and_then(|l| l.personal_expression_index())
                        .and_then(|index| index.position(&p.target.syllables, &p.target.text))
                        .is_some()
            })
            .map(|p| p.target.clone())
            .collect();
        eligible.push(selected.clone());
        selection_context(readings, &stored, &eligible)
    }

    /// Resolve the final selection once, while the original keys and surviving locks still exist.
    pub(super) fn commit_selection(
        &self,
        fact: &crate::ConfirmedExpression,
        segments: &[CommittedSegment],
        intent: SelectionIntent,
        normalized_only: bool,
    ) -> (bool, Option<ActiveSelection>) {
        let Some(learner) = &self.learner else {
            return (false, None);
        };
        let segmented = !self.composition.segments.is_empty();
        let personal =
            matches!(segments, [s] if s.source == crate::SegmentSource::Sentence && s.selected);
        if segmented {
            if !self.composition.has_explicit_prefix()
                || segments.len() <= self.composition.segments.len()
            {
                return (false, None);
            }
        } else if intent == SelectionIntent::Passive {
            return (personal, None);
        }
        let keys = self.composition.full_keys();
        let ai = matches!(segments, [s] if s.source == crate::SegmentSource::L2Candidate);
        let admit = if segmented || ai {
            let existing = self.base_contains(fact, &keys);
            let admit = !existing && fact.syllables.len() >= crate::constants::EXPRESSION_MIN_CHARS;
            // A new AI item consumes its first explicit confirmation on admission alone.
            if ai
                && !existing
                && learner
                    .personal_expression_index()
                    .and_then(|index| index.position(&fact.syllables, &fact.text))
                    .is_none()
            {
                return (admit, None);
            }
            admit
        } else {
            personal
        };
        let active = self.whole_selection(fact, &keys, normalized_only, segmented);
        (admit, active)
    }

    fn whole_selection(
        &self,
        fact: &crate::ConfirmedExpression,
        keys: &[u8],
        normalized_only: bool,
        segmented: bool,
    ) -> Option<ActiveSelection> {
        let threshold = self
            .composition
            .selection_threshold
            .unwrap_or(self.selection_threshold);
        if threshold.is_off() {
            return None;
        }
        let threshold = if segmented {
            SelectionThreshold::ONCE
        } else {
            threshold
        };
        let target = SelectionTarget {
            text: fact.text.clone(),
            syllables: fact.syllables.clone(),
        };
        let mut readings = if normalized_only {
            Vec::new()
        } else {
            self.exact_selection_readings(keys)
        };
        let exact = readings.contains(&target.syllables);
        if !exact {
            readings = vec![target.syllables.clone()];
        }
        let context = self.selection_context_for_readings(readings, &target, exact && !segmented);
        ActiveSelection::for_intent(SelectionIntent::Explicit, target, context, threshold)
    }

    fn base_contains(&self, fact: &crate::ConfirmedExpression, keys: &[u8]) -> bool {
        let scorer = super::engine_scorer(&self.base, &self.learner, &self.config);
        let lattice = self
            .composition
            .segments
            .is_empty()
            .then_some(&self.lattice);
        has_source(
            &scorer,
            &self.config,
            lattice,
            keys,
            &fact.syllables,
            &fact.text,
        )
    }
}

pub(super) fn has_static_source(
    base: &crate::Base,
    config: &crate::EngineConfig,
    row: &crate::PersonalExpression,
) -> bool {
    let mut config = config.clone();
    config.scheme = crate::InputScheme::QuanPin;
    let keys = row
        .syllables
        .iter()
        .filter_map(|&s| pinyin::syllable(s))
        .collect::<Vec<_>>()
        .join("'");
    let scorer = super::Scorer::for_search(base, None, &config);
    has_source(
        &scorer,
        &config,
        None,
        keys.as_bytes(),
        &row.syllables,
        &row.text,
    )
}

fn has_source(
    scorer: &super::Scorer<'_>,
    config: &crate::EngineConfig,
    lattice: Option<&super::Lattice>,
    keys: &[u8],
    syllables: &[u16],
    text: &str,
) -> bool {
    let lexicon = scorer.lexicon();
    if lexicon
        .find(syllables, text)
        .is_some_and(|id| !lexicon.is_personal_expression(id))
    {
        return true;
    }
    // The remaining lattice cannot identify a sentence covering a locked prefix.
    let mut full;
    let lattice = if let Some(lattice) = lattice {
        lattice
    } else {
        full = super::Lattice::new(super::Context::Start);
        full.rebuild(scorer, config, keys, super::Context::Start);
        &full
    };
    super::sentences(lattice, &lexicon, keys, super::SENTENCE_ALTERNATIVES)
        .iter()
        .any(|sentence| {
            sentence.text == text
                && sentence
                    .parts
                    .iter()
                    .filter_map(|part| match part {
                        crate::candidates::sentence::Part::Word(id) => lexicon.key_of(*id),
                        _ => None,
                    })
                    .flatten()
                    .eq(syllables.iter().copied())
        })
}
