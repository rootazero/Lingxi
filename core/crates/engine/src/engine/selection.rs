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
        self.candidate_evidence().1.into_iter().find_map(|entry| {
            Some(crate::SelectionPreference {
                established_tick: entry.established_tick?,
                target: SelectionTarget {
                    syllables: entry.canonical_reading,
                    text: entry.stable.text,
                },
            })
        })
    }

    pub(super) fn apply_selection_evidence(
        &self,
        mut entries: Vec<crate::candidates::evidence::CandidateEvidence>,
    ) -> Vec<crate::candidates::evidence::CandidateEvidence> {
        // Word prefix_score already contains learning. Only a multi-word Sentence adds its
        // whole-expression heat here; personal rows have already done that comparison.
        for entry in &mut entries {
            if entry.candidate.kind == crate::CandidateKind::Sentence {
                entry.score.effective += self
                    .learner
                    .as_ref()
                    .map(|l| l.weight(&entry.stable.text))
                    .filter(|weight| weight.is_finite())
                    .unwrap_or(0.0);
            }
        }
        let mut entries = crate::candidates::evidence::merge_evidence(entries);
        let readings = self.exact_selection_readings(self.keys());
        let eligible: Vec<_> = entries
            .iter()
            .filter(|e| {
                e.coverage.full
                    && e.coverage.complete
                    && e.coverage.exact_reading
                    && readings.contains(&e.canonical_reading)
            })
            .map(|e| SelectionTarget {
                text: e.stable.text.clone(),
                syllables: e.canonical_reading.clone(),
            })
            .collect();
        let promotion_off = self
            .composition
            .selection_threshold
            .unwrap_or(self.selection_threshold)
            .is_off();
        let stored = match self.learner.as_ref() {
            Some(learner) if !promotion_off => learner.selection_preferences(&readings),
            _ => Vec::new(),
        };
        let context = selection_context(readings, &stored, &eligible);
        let scorer = self.scorer();
        let context_word = self.context();
        for entry in &mut entries {
            if entry
                .stable
                .word_id
                .is_some_and(|id| !crate::lexicon::is_user(id))
                && entry.canonical_reading.len() > 1
            {
                entry.score.effective += self.config.whole_word_bonus;
            }
            if let Some(preferred) = &context.winner
                && entry.coverage.full
                && entry.coverage.complete
                && entry.coverage.exact_reading
                && entry.stable.text == preferred.target.text
                && entry.canonical_reading == preferred.target.syllables
            {
                entry.established_tick = Some(preferred.established_tick);
            }
            let complete =
                entry.coverage.full && entry.coverage.complete && entry.coverage.exact_reading;
            entry.unlearned = if complete {
                self.unlearned_score(entry, &scorer, context_word)
            } else {
                None
            };
        }
        entries
    }

    /// The score this candidate would have without personal learning, when it can be known.
    /// Learned expressions have no static score: only an established preference ranks them first.
    fn unlearned_score(
        &self,
        entry: &crate::candidates::evidence::CandidateEvidence,
        scorer: &crate::scorer::Scorer<'_>,
        context: crate::scorer::Context,
    ) -> Option<f32> {
        let effective = entry.score.effective;
        match entry.candidate.kind {
            crate::CandidateKind::Word | crate::CandidateKind::Char => entry
                .stable
                .word_id
                .map(|word| effective - scorer.learning_lift(context, word)),
            crate::CandidateKind::Sentence => Some(
                effective
                    - self
                        .learner
                        .as_ref()
                        .map(|l| l.weight(&entry.stable.text))
                        .filter(|weight| weight.is_finite())
                        .unwrap_or(0.0),
            ),
            crate::CandidateKind::PersonalExpression { .. } => Some(f32::NEG_INFINITY),
            _ => None,
        }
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
    ) -> SelectionContext {
        let stored = self
            .learner
            .as_ref()
            .map_or_else(Vec::new, |l| l.selection_preferences(&readings));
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
        if !readings.contains(&target.syllables) {
            readings = vec![target.syllables.clone()];
        }
        let context = self.selection_context_for_readings(readings, &target);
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
