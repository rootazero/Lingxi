//! Bounded canonical-key recall and engine-private selection identities for local expressions.
use std::cell::RefCell;

use super::Engine;
use crate::candidates::evidence::{
    CandidateEvidence, CoverageEvidence, ScoreEvidence, SourceEvidence, SourceTier, StableEvidence,
};
use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::{Bound, Part, Sentence};
use crate::commit::LastWord;
use crate::constants::{EXPRESSION_MAX_CHARS, EXPRESSION_RESULTS_PER_KEY};
use crate::dag::paths_from;
use crate::learner::{CommittedSegment, PersonalExpression, SENTENCE_START, SegmentSource};
use crate::lexicon::{is_domain, is_user, user_index};
use crate::scorer::mix;
use crate::{Candidate, CandidateKind, TextRef};
use pinyin::EdgeOptions;

#[derive(Default)]
pub(super) struct Registry {
    revision: u64,
    epoch: u32,
    next: u64,
    entries: Vec<Entry>,
}
#[derive(Clone)]
struct Entry {
    id: u64,
    expression: PersonalExpression,
    span: u16,
}
struct Recalled {
    expression: PersonalExpression,
    span: u16,
    exact: bool,
    score: f32,
}

/// The canonical owner's own evidence for this input. The owner may sit in the lattice under a
/// different span than the alias row, so prefer the owner's ranked entry and fall back to the
/// alias facts only when the owner is not part of the current path.
fn canonical_owner_evidence(
    row: &Recalled,
    word_id: u32,
    full_span: usize,
    owner: Option<&Ranked>,
    fallback_score: f32,
) -> CandidateEvidence {
    let span = owner.map_or(row.span, |item| item.key_span as u16);
    let exact = owner.map_or(row.exact, |item| item.exact && item.complete);
    let score = owner.map_or(fallback_score, |item| item.score);
    let full = usize::from(span) == full_span;
    let source_tier = if is_user(word_id) {
        SourceTier::User
    } else if is_domain(word_id) {
        SourceTier::Domain
    } else {
        SourceTier::Primary
    };
    CandidateEvidence::new(
        Candidate {
            text: TextRef::Static { word_id },
            key_span: span,
            kind: CandidateKind::Word,
        },
        CoverageEvidence::new(span, full, exact, false, !full, true),
        SourceEvidence::new(CandidateKind::Word, source_tier, exact && is_user(word_id)),
        ScoreEvidence::new(score, 0.0, 0.0, 0),
        StableEvidence::new(Some(word_id), row.expression.text.clone(), word_id as usize),
    )
    .with_reading(row.expression.syllables.clone())
}

impl Engine {
    pub(super) fn expression_registry() -> RefCell<Registry> {
        RefCell::default()
    }

    pub(super) fn personal_candidates(
        &self,
        mut candidates: Vec<CandidateEvidence>,
        ranked: &[Ranked],
        sentences: &[Sentence],
    ) -> Vec<CandidateEvidence> {
        let Some(learner) = self.learner.as_deref() else {
            return candidates;
        };
        let lexicon = self.lexicon();
        let mut recalled = Vec::<Recalled>::new();
        // Preserve the existing <=8 range/abbreviation view, but never expose its local WordId.
        // Assembly may already have deduplicated an alias into a sentence; use the ranked
        // canonical matches as provenance rather than depending on its surviving TextRef.
        for (word_id, span, exact) in ranked
            .iter()
            .map(|item| (item.word_id, item.key_span, item.exact && item.complete))
            .chain(
                candidates
                    .iter()
                    .filter_map(|entry| match entry.candidate.text {
                        TextRef::Static { word_id } => {
                            Some((word_id, usize::from(entry.candidate.key_span), false))
                        }
                        _ => None,
                    }),
            )
        {
            if !is_user(word_id)
                || !lexicon
                    .user
                    .is_some_and(|view| view.is_personal_expression(user_index(word_id)))
            {
                continue;
            }
            let Some(key) = lexicon.key_of(word_id) else {
                continue;
            };
            if let Some(expression) = learner
                .personal_expressions(&key)
                .into_iter()
                .find(|row| Some(row.text.as_str()) == lexicon.text(word_id))
            {
                if let Some(row) = recalled
                    .iter_mut()
                    .find(|row| row.expression == expression && usize::from(row.span) == span)
                {
                    row.exact |= exact;
                    continue;
                }
                recalled.push(Recalled {
                    expression,
                    span: span as u16,
                    exact,
                    score: 0.0,
                });
            }
        }
        // Exact paths only for long expressions. Every lookup addresses a capped canonical bucket.
        let paths = paths_from(
            self.config.scheme.clone(),
            &EdgeOptions {
                abbrev: false,
                ..EdgeOptions::PLAIN
            },
            &self.composition.keys,
            0,
            EXPRESSION_MAX_CHARS,
            self.config.max_paths_per_start,
        );
        // The standard segmentation of the input is the one a real dictionary word realizes.
        // A confirmed expression keeps the split it was confirmed with, which may be another
        // split of the same keys; such an expression must not outrank the standard reading.
        let standard_syllables = candidates
            .iter()
            .filter_map(|entry| match entry.candidate.text {
                TextRef::Static { word_id } if !is_user(word_id) => Some((word_id, entry)),
                _ => None,
            })
            .filter(|(_, entry)| {
                usize::from(entry.candidate.key_span) == self.composition.keys.len()
                    && entry.coverage.exact_reading
            })
            .filter_map(|(word_id, _)| lexicon.key_of(word_id).map(|key| key.len()))
            .min();
        for path in paths {
            if path.key_end() != self.composition.keys.len() || !path.spelling.is_exact() {
                continue;
            }
            let key = path.specs.iter().map(|spec| spec.lo).collect::<Vec<_>>();
            for expression in learner
                .personal_expressions(&key)
                .into_iter()
                .chain(self.expression_memory.matching(&key))
            {
                if let Some(existing) = recalled.iter_mut().find(|row| {
                    row.expression.text == expression.text
                        && row.expression.syllables == expression.syllables
                        && usize::from(row.span) == path.key_end()
                }) {
                    existing.exact = true;
                    continue;
                }
                recalled.push(Recalled {
                    expression,
                    span: path.key_end() as u16,
                    exact: true,
                    score: 0.0,
                });
            }
        }
        // A derived alias may outrank and hide its real dictionary twin during assembly.
        // Restore that owner only when its canonical reading also matches this input.
        // The widest alias span describes this input best: a narrower alias for the same text
        // must not replace it with weaker coverage evidence.
        recalled.sort_by(|a, b| b.span.cmp(&a.span).then(b.exact.cmp(&a.exact)));
        let mut restored = std::collections::HashSet::new();
        recalled.retain(|row| {
            let Some(word_id) = lexicon.find(&row.expression.syllables, &row.expression.text)
            else {
                return true;
            };
            if is_user(word_id)
                && lexicon
                    .user
                    .is_some_and(|view| view.is_personal_expression(user_index(word_id)))
            {
                return true;
            }
            if !restored.insert((row.expression.text.clone(), row.expression.syllables.clone())) {
                return false;
            }
            let owner = ranked
                .iter()
                .find(|item| item.word_id == word_id && item.key_span == usize::from(row.span));
            let fallback = self.scorer().prefix_score(self.context(), word_id, &crate::dag::SpellingStats::default());
            let evidence = canonical_owner_evidence(row, word_id, self.composition.keys.len(), owner, fallback);
            // Keep the other score/path facts until canonical merge; only replace derived aliases.
            candidates.retain(|entry| !(entry.canonical_reading == row.expression.syllables
                && entry.stable.text == row.expression.text
                && matches!(entry.candidate.text, TextRef::Static { word_id } if is_user(word_id)
                    && lexicon.user.is_some_and(|view| view.is_personal_expression(user_index(word_id))))));
            candidates.push(evidence);
            false
        });
        if recalled.is_empty() {
            return candidates;
        }
        let context = self
            .last_commit
            .as_ref()
            .map_or(SENTENCE_START, |word| word.text.as_str());
        let context = self
            .composition
            .last_segment()
            .map_or(context, |segment| segment.text.as_str());
        let score = |row: &PersonalExpression| {
            let weight = learner.weight(&row.text);
            let base =
                self.config.user_unigram_floor + if weight.is_finite() { weight } else { 0.0 };
            let score = learner
                .personal_log_prob(&[context], &row.text)
                .map_or(base, |(logp, mu)| mix(base, logp, mu));
            // Keep context learned from explicit component selections. A sentence is
            // evidence only for this exact canonical reading, never a homographic one.
            sentences
                .iter()
                .filter(|sentence| {
                    sentence.all_exact
                        && sentence.text == row.text
                        && sentence
                            .parts
                            .iter()
                            .map(|part| match part {
                                Part::Word(id) => lexicon.key_of(*id),
                                Part::Raw(_) => None,
                            })
                            .collect::<Option<Vec<_>>>()
                            .is_some_and(|keys| {
                                keys.into_iter().flatten().eq(row.syllables.iter().copied())
                            })
                })
                .fold(score, |score, sentence| score.max(sentence.score + weight))
        };
        for row in &mut recalled {
            row.score = score(&row.expression);
        }
        let preferred = learner.selection_preferences(&self.exact_selection_readings(self.keys()));
        let is_preferred = |row: &Recalled| {
            preferred.iter().any(|p| {
                p.target.text == row.expression.text
                    && p.target.syllables == row.expression.syllables
            })
        };
        recalled.sort_by(|a, b| {
            b.span
                .cmp(&a.span)
                .then(b.exact.cmp(&a.exact))
                .then(is_preferred(b).cmp(&is_preferred(a)))
                .then(b.score.total_cmp(&a.score))
                .then(b.expression.uses.cmp(&a.expression.uses))
                .then(b.expression.last_tick.cmp(&a.expression.last_tick))
                .then(a.expression.text.cmp(&b.expression.text))
                .then(a.expression.syllables.cmp(&b.expression.syllables))
        });
        // This deterministic pre-sort is only the bounded recall budget. Final candidate order
        // is decided by `compare_evidence` after each row becomes CandidateEvidence.
        let recall_budget = EXPRESSION_RESULTS_PER_KEY;
        let mut seen = std::collections::HashSet::new();
        let mut counts = std::collections::HashMap::<Vec<u16>, usize>::new();
        recalled.retain(|row| {
            let count = counts.entry(row.expression.syllables.clone()).or_default();
            if *count >= recall_budget
                || !seen.insert((
                    row.expression.text.clone(),
                    row.expression.syllables.clone(),
                    row.span,
                ))
            {
                return false;
            }
            *count += 1;
            true
        });
        candidates.retain(|entry| {
            !matches!(entry.candidate.text, TextRef::Static { word_id } if is_user(word_id)
            && lexicon.user.is_some_and(|view| view.is_personal_expression(user_index(word_id))))
        });
        for row in recalled {
            // Replace only a full mechanical sentence of the same proven reading. Partial
            // alternatives remain separate evidence and cannot overwrite that full identity.
            let full = usize::from(row.span) == self.composition.keys.len();
            let full_exact = row.exact && full;
            let learner_weight = learner.weight(&row.expression.text);
            let personal_score = row.score;
            let uses = row.expression.uses;
            let text = row.expression.text.clone();
            let standard_reading = !full_exact
                || standard_syllables.is_none_or(|count| row.expression.syllables.len() <= count);
            let reading = row.expression.syllables.clone();
            let Some(token_id) = self.register_expression(row.expression, row.span) else {
                continue;
            };
            let candidate = Candidate {
                text: TextRef::Owned(text.clone()),
                key_span: row.span,
                kind: CandidateKind::PersonalExpression { token_id },
            };
            let mut evidence = CandidateEvidence::new(
                candidate,
                CoverageEvidence::new(
                    row.span, full, row.exact, false, !full,
                    // A personal expression is a whole learned word even when it covers only
                    // part of the current input; `partial` carries that truncation.
                    true,
                )
                .with_standard_reading(standard_reading),
                SourceEvidence::new(
                    CandidateKind::PersonalExpression { token_id },
                    SourceTier::Personal,
                    true,
                ),
                ScoreEvidence::new(personal_score, learner_weight, personal_score, uses),
                StableEvidence::new(None, text, token_id as usize),
            )
            .with_reading(reading);
            if full {
                for entry in candidates.iter().filter(|entry| {
                    entry.stable.text == evidence.stable.text
                        && entry.canonical_reading == evidence.canonical_reading
                }) {
                    evidence.score.effective = evidence.score.effective.max(entry.score.effective);
                }
                candidates.retain(|entry| {
                    entry.stable.text != evidence.stable.text
                        || entry.canonical_reading != evidence.canonical_reading
                });
                candidates.push(evidence);
            } else {
                candidates.push(evidence);
            }
        }
        candidates
    }

    fn register_expression(&self, expression: PersonalExpression, span: u16) -> Option<u64> {
        let mut registry = self.personal_expressions.borrow_mut();
        let epoch = self.learner.as_ref()?.user_words_epoch();
        if registry.revision != self.revision || registry.epoch != epoch {
            registry.entries.clear();
            registry.revision = self.revision;
            registry.epoch = epoch;
        }
        if let Some(entry) = registry
            .entries
            .iter()
            .find(|entry| entry.expression == expression && entry.span == span)
        {
            return Some(entry.id);
        }
        registry.next = registry.next.checked_add(1)?;
        let id = registry.next;
        registry.entries.push(Entry {
            id,
            expression,
            span,
        });
        Some(id)
    }

    fn expression_entry(&self, token_id: u64) -> Option<Entry> {
        let registry = self.personal_expressions.borrow();
        if registry.revision != self.revision
            || registry.epoch != self.learner.as_ref()?.user_words_epoch()
        {
            return None;
        }
        registry
            .entries
            .iter()
            .find(|entry| entry.id == token_id)
            .cloned()
    }

    /// A personal candidate can own a canonical path absent from the static lattice.
    pub(super) fn personal_expression_bounds(&self, token_id: u64) -> Option<Vec<Bound>> {
        let entry = self.expression_entry(token_id)?;
        paths_from(
            self.config.scheme.clone(),
            &EdgeOptions {
                abbrev: false,
                ..EdgeOptions::PLAIN
            },
            &self.composition.keys,
            0,
            EXPRESSION_MAX_CHARS,
            self.config.max_paths_per_start,
        )
        .into_iter()
        .find(|path| {
            path.key_end() == usize::from(entry.span)
                && path.spelling.is_exact()
                && path.specs.iter().map(|spec| spec.lo).eq(entry
                    .expression
                    .syllables
                    .iter()
                    .copied())
        })
        .map(|path| {
            path.bounds
                .into_iter()
                .map(|end| Bound { end, raw: false })
                .collect()
        })
    }

    pub(super) fn personal_expression_parts(
        &self,
        token_id: u64,
    ) -> Option<(Vec<CommittedSegment>, Option<LastWord>)> {
        let row = self.expression_entry(token_id)?.expression;
        let last = self
            .lexicon()
            .find(&row.syllables, &row.text)
            .and_then(|id| LastWord::of(id, &self.lexicon()));
        Some((
            vec![CommittedSegment {
                text: row.text,
                syllables: row.syllables,
                source: SegmentSource::Sentence,
                selected: true,
            }],
            last,
        ))
    }

    pub(super) fn select_personal_expression(
        &mut self,
        token_id: u64,
        intent: crate::SelectionIntent,
    ) -> Option<String> {
        let entry = self.expression_entry(token_id)?;
        let (parts, last) = self.personal_expression_parts(token_id)?;
        let active = self.prepare_active_selection(intent, &parts, usize::from(entry.span), false);
        self.advance_revision();
        if usize::from(entry.span) < self.composition.keys.len() {
            self.composition.commit_partial(
                parts.into_iter().next()?,
                last.map(|word| word.id),
                usize::from(entry.span),
                active,
            );
            self.relattice();
            return None;
        }
        let commit = self.composition.committed_text() + &entry.expression.text;
        let mut segments = self.composition.committed_segments();
        segments.extend(parts);
        self.finish_commit(segments, last, active);
        Some(commit)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testkit::{FakeLearner, sample_dictionary};
    use crate::{Base, EngineConfig, InputScheme, KeyEvent};
    use format::ai_contract::digest;
    use format::commit_contract::{CursorAnchor, DocumentAnchor};

    #[test]
    fn canonical_owner_restoration_rebuilds_coherent_evidence() {
        let row = Recalled {
            expression: PersonalExpression {
                text: "甲乙".into(),
                syllables: vec![1, 2],
                uses: 4,
                last_tick: 9,
            },
            span: 2,
            exact: false,
            score: -7.0,
        };
        let evidence = canonical_owner_evidence(&row, 7, 5, None, -9.0);

        assert_eq!(evidence.candidate.key_span, 2);
        assert_eq!(evidence.candidate.kind, CandidateKind::Word);
        assert_eq!(evidence.coverage.key_span, 2);
        assert!(!evidence.coverage.full);
        assert!(!evidence.coverage.exact_reading);
        assert!(!evidence.coverage.prefix);
        assert!(evidence.coverage.partial);
        assert!(evidence.coverage.complete);
        assert_eq!(evidence.source.kind, CandidateKind::Word);
        assert_eq!(evidence.source.tier, SourceTier::Primary);
        assert!(!evidence.source.learned);
        assert_eq!(evidence.score, ScoreEvidence::new(-9.0, 0.0, 0.0, 0));
        assert_eq!(evidence.stable.word_id, Some(7));
        assert_eq!(evidence.stable.text, "甲乙");
        assert_eq!(evidence.stable.generation, 7);
    }
    #[test]
    fn canonical_owner_evidence_prefers_the_owner_ranked_entry() {
        let row = Recalled {
            expression: PersonalExpression {
                text: "甲乙".into(),
                syllables: vec![1, 2],
                uses: 4,
                last_tick: 9,
            },
            span: 2,
            exact: false,
            score: -7.0,
        };
        let owner = Ranked {
            correction: 0,
            word_id: 7,
            key_span: 4,
            syllables: 2,
            added_syllables: 0,
            exact: true,
            complete: true,
            score: -9.5,
        };
        let evidence = canonical_owner_evidence(&row, 7, 4, Some(&owner), -20.0);

        assert_eq!(evidence.candidate.key_span, 4);
        assert_eq!(evidence.coverage.key_span, 4);
        assert!(evidence.coverage.full);
        assert!(evidence.coverage.exact_reading);
        assert!(!evidence.coverage.partial);
        assert!(evidence.coverage.complete);
        assert_eq!(evidence.score, ScoreEvidence::new(-9.5, 0.0, 0.0, 0));
    }
    #[test]
    fn failed_statistics_clear_preserves_spans_pending_fact_and_private_token() {
        let mut engine = Engine::new(
            Base::from_dictionary(sample_dictionary()),
            EngineConfig::default(),
        )
        .with_learner(Box::new(FakeLearner::default()));
        let key = vec![pinyin::syllable_id("hao").unwrap(); 2];
        for id in 1..=3 {
            for byte in b"hao" {
                engine.handle(KeyEvent::Char(*byte));
            }
            assert_eq!(
                engine.handle(KeyEvent::Select(0)).commit.as_deref(),
                Some("好")
            );
            if id < 3 {
                engine.observe_expression_output(id, 9, id * 10);
            }
        }
        let spans = engine.expression_memory.matching(&key);
        assert_eq!(spans.len(), 1);
        let pending = engine.expression_memory.pending.clone().unwrap();
        let token = engine.register_expression(spans[0].clone(), 6).unwrap();
        let parts = engine.personal_expression_parts(token).unwrap();
        let error = engine.clear_learning_statistics().unwrap_err();
        assert!(
            matches!(error, crate::Error::Learning(crate::LearnError::Io(e))
            if e.kind() == std::io::ErrorKind::Unsupported)
        );
        assert_eq!(engine.expression_memory.matching(&key), spans);
        assert_eq!(engine.expression_memory.pending.as_ref(), Some(&pending));
        assert_eq!(engine.personal_expression_parts(token), Some(parts));
    }

    #[test]
    fn unchanged_cleanup_and_absent_learner_discard_ephemeral_learning() {
        for remove_learner in [false, true] {
            let mut engine = Engine::new(
                Base::from_dictionary(sample_dictionary()),
                EngineConfig::default(),
            )
            .with_learner(Box::new(FakeLearner::default()));
            let key = vec![pinyin::syllable_id("hao").unwrap(); 2];
            for id in 1..=3 {
                for byte in b"hao" {
                    engine.handle(KeyEvent::Char(*byte));
                }
                assert_eq!(
                    engine.handle(KeyEvent::Select(0)).commit.as_deref(),
                    Some("好")
                );
                if id < 3 {
                    engine.observe_expression_output(id, 9, id * 10);
                }
            }
            let spans = engine.expression_memory.matching(&key);
            assert_eq!(spans.len(), 1);
            assert!(engine.expression_memory.pending.is_some());
            let token = engine.register_expression(spans[0].clone(), 6).unwrap();
            if remove_learner {
                engine.learner = None;
            }
            assert_eq!(
                engine.clear_personal_expressions().unwrap(),
                crate::MaintainOutcome::Unchanged
            );
            assert!(engine.expression_memory.matching(&key).is_empty());
            assert!(engine.expression_memory.pending.is_none());
            assert!(engine.personal_expression_parts(token).is_none());
            engine.observe_expression_output(3, 9, 30);
            assert!(engine.expression_memory.matching(&key).is_empty());
        }
    }

    #[test]
    fn private_selection_rejects_changed_composition_scheme_epoch_and_field() {
        for change in 0..6 {
            let learner = FakeLearner::default();
            let log = learner.log.clone();
            let mut engine = Engine::new(
                Base::from_dictionary(sample_dictionary()),
                EngineConfig::default(),
            )
            .with_learner(Box::new(learner));
            for byte in b"haohao" {
                engine.handle(KeyEvent::Char(*byte));
            }
            let expression = PersonalExpression {
                text: "好好".into(),
                syllables: vec![pinyin::syllable_id("hao").unwrap(); 2],
                uses: 1,
                last_tick: 1,
            };
            let token = engine.register_expression(expression, 6).unwrap();
            assert!(engine.personal_expression_parts(token).is_some());
            match change {
                0 => {
                    engine.handle(KeyEvent::Char(b'h'));
                }
                1 => {
                    engine.set_scheme(InputScheme::by_name("xiaohe").unwrap());
                }
                2 => {
                    engine.learner = Some(Box::new(FakeLearner {
                        epoch: 1,
                        ..FakeLearner::default()
                    }));
                }
                3 => {
                    engine.set_l2_context_revision(1);
                }
                4 => {
                    engine.handle(KeyEvent::Backspace);
                }
                _ => engine.set_commit_target(
                    DocumentAnchor {
                        document_id: digest(b"new-field"),
                        document_revision: 1,
                        target_prefix_utf8_digest: digest(b""),
                        target_suffix_utf8_digest: digest(b""),
                    },
                    CursorAnchor {
                        document_id: digest(b"new-field"),
                        utf16_offset: 0,
                        selection_empty: true,
                        surrounding_utf8_digest: digest(b""),
                    },
                ),
            }
            let keys = engine.keys().to_vec();
            assert!(
                engine
                    .select_personal_expression(token, crate::SelectionIntent::Passive)
                    .is_none(),
                "change {change}"
            );
            assert_eq!(engine.keys(), keys);
            assert!(log.commits().is_empty());
        }
    }
}
