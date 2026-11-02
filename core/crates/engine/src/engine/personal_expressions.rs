//! Bounded canonical-key recall and engine-private selection identities for local expressions.
use std::cell::RefCell;

use super::Engine;
use crate::candidates::prefix::Ranked;
use crate::candidates::sentence::{Bound, Part, Sentence};
use crate::commit::LastWord;
use crate::constants::{EXPRESSION_MAX_CHARS, EXPRESSION_RESULTS_PER_KEY};
use crate::dag::{SpellingStats, paths_from};
use crate::learner::{CommittedSegment, PersonalExpression, SENTENCE_START, SegmentSource};
use crate::lexicon::{is_user, user_index};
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

impl Engine {
    pub(super) fn expression_registry() -> RefCell<Registry> {
        RefCell::default()
    }

    pub(super) fn personal_candidates(
        &self,
        mut candidates: Vec<Candidate>,
        ranked: &[Ranked],
        sentences: &[Sentence],
    ) -> Vec<Candidate> {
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
                    .filter_map(|candidate| match candidate.text {
                        TextRef::Static { word_id } => {
                            Some((word_id, usize::from(candidate.key_span), false))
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
        for path in paths_from(
            self.config.scheme.clone(),
            &EdgeOptions {
                abbrev: false,
                ..EdgeOptions::PLAIN
            },
            &self.composition.keys,
            0,
            EXPRESSION_MAX_CHARS,
            self.config.max_paths_per_start,
        ) {
            if path.key_end() != self.composition.keys.len() || !path.spelling.is_exact() {
                continue;
            }
            let key = path.specs.iter().map(|spec| spec.lo).collect::<Vec<_>>();
            for expression in learner
                .personal_expressions(&key)
                .into_iter()
                .chain(self.expression_memory.matching(&key))
            {
                if candidates.iter().any(|candidate| {
                    let TextRef::Static { word_id } = candidate.text else {
                        return false;
                    };
                    !(is_user(word_id)
                        && lexicon
                            .user
                            .is_some_and(|view| view.is_personal_expression(user_index(word_id))))
                        && usize::from(candidate.key_span) == self.composition.keys.len()
                        && lexicon.text(word_id) == Some(expression.text.as_str())
                        && lexicon.key_of(word_id).as_deref()
                            == Some(expression.syllables.as_slice())
                }) {
                    continue;
                }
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
            let candidate = Candidate {
                text: TextRef::Static { word_id },
                key_span: row.span,
                kind: CandidateKind::Word,
            };
            if let Some(index) = candidates
                .iter()
                .position(|item| self.resolve(&item.text) == row.expression.text)
            {
                candidates[index] = candidate;
            } else {
                candidates.push(candidate);
            }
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
                .fold(score, |score, sentence| score.max(sentence.score))
        };
        for row in &mut recalled {
            row.score = score(&row.expression);
        }
        recalled.sort_by(|a, b| {
            b.span
                .cmp(&a.span)
                .then(b.exact.cmp(&a.exact))
                .then(b.score.total_cmp(&a.score))
                .then(b.expression.uses.cmp(&a.expression.uses))
                .then(b.expression.last_tick.cmp(&a.expression.last_tick))
                .then(a.expression.text.cmp(&b.expression.text))
                .then(a.expression.syllables.cmp(&b.expression.syllables))
        });
        let mut seen = std::collections::HashSet::new();
        let mut counts = std::collections::HashMap::<Vec<u16>, usize>::new();
        recalled.retain(|row| {
            let count = counts.entry(row.expression.syllables.clone()).or_default();
            if *count >= EXPRESSION_RESULTS_PER_KEY || !seen.insert(row.expression.text.clone()) {
                return false;
            }
            *count += 1;
            true
        });
        let mut priority = Vec::new();
        for row in recalled {
            // Replace a mechanical sentence with the proven current reading, never a real word owner.
            let position = candidates
                .iter()
                .position(|candidate| self.resolve(&candidate.text) == row.expression.text);
            let full_exact = row.exact && usize::from(row.span) == self.composition.keys.len();
            let row_score = row.score;
            let text = row.expression.text.clone();
            let Some(token_id) = self.register_expression(row.expression, row.span) else {
                continue;
            };
            let candidate = Candidate {
                text: TextRef::Owned(text),
                key_span: row.span,
                kind: CandidateKind::PersonalExpression { token_id },
            };
            if full_exact {
                candidates.retain(|item| self.resolve(&item.text) != self.resolve(&candidate.text));
                priority.push((candidate, row_score));
            } else if let Some(index) = position {
                candidates[index] = candidate;
            } else {
                candidates.push(candidate);
            }
        }
        // Existing complete exact word owners share the tier; sentence assembly and English follow it.
        let mut other = Vec::new();
        for candidate in candidates {
            let exact = ranked.iter().find(|r| {
                matches!(candidate.text, TextRef::Static { word_id }
                    if word_id == r.word_id || (lexicon.text(word_id) == lexicon.text(r.word_id)
                        && lexicon.key_of(word_id) == lexicon.key_of(r.word_id)))
                    && r.exact
                    && r.complete
                    && r.key_span == self.composition.keys.len()
            });
            if let TextRef::Static { word_id } = candidate.text
                && exact.is_some()
            {
                priority.push((
                    candidate,
                    self.scorer()
                        .prefix_score(self.context(), word_id, &SpellingStats::default()),
                ));
            } else {
                other.push(candidate);
            }
        }
        priority.sort_by(|a, b| b.1.total_cmp(&a.1));
        priority
            .into_iter()
            .map(|(candidate, _)| candidate)
            .chain(other)
            .collect()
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
                && path
                    .specs
                    .iter()
                    .map(|spec| spec.lo)
                    .eq(entry.expression.syllables.iter().copied())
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

    pub(super) fn select_personal_expression(&mut self, token_id: u64) -> Option<String> {
        let entry = self.expression_entry(token_id)?;
        let (parts, last) = self.personal_expression_parts(token_id)?;
        self.advance_revision();
        if usize::from(entry.span) < self.composition.keys.len() {
            self.composition.commit_partial(
                parts.into_iter().next()?,
                last.map(|word| word.id),
                usize::from(entry.span),
            );
            self.relattice();
            return None;
        }
        let commit = self.composition.committed_text() + &entry.expression.text;
        let mut segments = self.composition.committed_segments();
        segments.extend(parts);
        self.finish_commit(segments, last);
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
                engine.select_personal_expression(token).is_none(),
                "change {change}"
            );
            assert_eq!(engine.keys(), keys);
            assert!(log.commits().is_empty());
        }
    }
}
