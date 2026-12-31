//! Capture active choice facts at the proven selection boundary, not from segment.selected.
use super::Engine;
use crate::commit::confirmed_expression;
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
        let entry = self.candidate_evidence().1.into_iter().next()?;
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
                    || self.learner.as_ref().is_some_and(|l| {
                        l.personal_expressions(&p.target.syllables)
                            .iter()
                            .any(|e| e.text == p.target.text && e.syllables == p.target.syllables)
                    })
            })
            .map(|p| p.target.clone())
            .collect();
        eligible.push(selected.clone());
        selection_context(readings, &stored, &eligible)
    }

    pub(super) fn prepare_active_selection(
        &self,
        intent: SelectionIntent,
        segments: &[CommittedSegment],
        span: usize,
        normalized_only: bool,
    ) -> Option<ActiveSelection> {
        if intent == SelectionIntent::Passive || !self.learning {
            return None;
        }
        self.learner.as_ref()?;
        // Reuse the canonical Chinese confirmation boundary (1..=16, Han, valid reading).
        let confirmed = confirmed_expression(segments)?;
        let target = SelectionTarget {
            text: confirmed.text,
            syllables: confirmed.syllables,
        };
        if self.draft_destination {
            return None;
        }
        let mut readings = if normalized_only {
            Vec::new()
        } else {
            self.exact_selection_readings(self.keys().get(..span)?)
        };
        // Completion/correction chooses the normalized final word, not the raw prefix/misspelling.
        let exact = readings.contains(&target.syllables);
        if !exact {
            readings = vec![target.syllables.clone()];
        }
        let context = self.selection_context_for_readings(
            readings,
            &target,
            exact && span == self.keys().len(),
        );
        ActiveSelection::for_intent(
            intent,
            target,
            context,
            self.composition
                .selection_threshold
                .unwrap_or(self.selection_threshold),
        )
    }
}
