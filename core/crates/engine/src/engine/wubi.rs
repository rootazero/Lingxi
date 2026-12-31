use super::Engine;
use crate::{Candidate, CandidateKind, Error, Frame, InputScheme, KeyEvent, TextRef};
use dict::wubi::Wubi86Table;
use std::{collections::HashSet, sync::Arc};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum EngineScheme {
    Phonetic(InputScheme),
    Wubi86,
}

#[derive(Default)]
pub(super) struct State {
    table: Option<Arc<Wubi86Table>>,
    pub(super) candidates: Vec<Hit>,
}

pub(super) struct Hit {
    pub(super) candidate: Candidate,
    code: String,
}

struct Commit {
    text: String,
    typed_code: String,
    matched_code: String,
    learnable: bool,
}

impl Engine {
    pub fn active_scheme(&self) -> &EngineScheme {
        &self.active_scheme
    }

    pub fn wubi86_ready(&self) -> bool {
        self.wubi86.table.is_some()
    }

    pub(crate) fn is_wubi86(&self) -> bool {
        self.active_scheme == EngineScheme::Wubi86
    }

    pub fn set_wubi86(&mut self) -> Result<Frame, Error> {
        if !self.wubi86_ready() {
            return Err(Error::InvalidSidecar("wubi86"));
        }
        if !self.is_wubi86() {
            self.active_scheme = EngineScheme::Wubi86;
            self.clear_wubi_context();
        }
        Ok(self.frame())
    }

    pub fn has_same_wubi86_rows(&self, table: &Wubi86Table) -> bool {
        self.wubi86
            .table
            .as_ref()
            .is_some_and(|current| current.same_rows(table))
    }

    pub fn replace_wubi86_table(&mut self, table: Option<Arc<Wubi86Table>>) -> Frame {
        let same = match (&self.wubi86.table, &table) {
            (Some(old), Some(new)) => Arc::ptr_eq(old, new),
            (None, None) => true,
            _ => false,
        };
        if !same {
            self.wubi86.table = table;
            if self.is_wubi86() {
                if !self.wubi86_ready() {
                    self.active_scheme = EngineScheme::Phonetic(self.config.scheme.clone());
                }
                self.clear_wubi_context();
            }
        }
        self.frame()
    }

    pub(super) fn clear_wubi_context(&mut self) {
        self.reset();
        self.corrections.clear();
        self.pending_confirmed_expression = None;
        self.pending_usage = None;
    }

    pub(super) fn refresh_wubi86(&mut self) {
        self.wubi86.candidates.clear();
        let code = std::str::from_utf8(self.keys()).unwrap_or_default();
        let Some(table) = self.wubi86.table.as_ref().filter(|_| !code.is_empty()) else {
            return;
        };
        let mut seen = HashSet::new();
        let cap = crate::constants::MAX_CANDIDATES;
        let exact = table.exact(code);
        let mut ranked = Vec::new();
        let exact: Box<dyn Iterator<Item = _>> = if code.len() == 1 {
            Box::new(exact.iter())
        } else {
            let learner = self
                .learner
                .as_deref()
                .filter(|_| self.learning && !self.draft_destination);
            ranked.extend(exact.iter().enumerate().map(|(index, row)| {
                let personal = learner.map_or(0, |learner| learner.wubi86_weight(code, &row.text));
                (index, row, personal)
            }));
            let order = |(index, row, personal): &(usize, &dict::wubi::Wubi86Row, u32)| {
                (
                    std::cmp::Reverse(*personal),
                    std::cmp::Reverse(row.weight),
                    *index,
                )
            };
            if ranked.len() > cap {
                ranked.select_nth_unstable_by_key(cap, order);
                ranked.truncate(cap);
            }
            ranked.sort_unstable_by_key(order);
            Box::new(ranked.into_iter().map(|(_, row, _)| row))
        };
        self.wubi86.candidates = exact
            .chain(table.prefix(code))
            .filter(|row| seen.insert(row.text.as_str()))
            .take(cap)
            .map(|row| Hit {
                candidate: Candidate {
                    kind: CandidateKind::Wubi86,
                    key_span: code.len() as u16,
                    text: TextRef::Owned(row.text.clone()),
                },
                code: row.code.clone(),
            })
            .collect();
    }

    pub(super) fn handle_wubi86(&mut self, event: KeyEvent, limit: usize) -> Frame {
        let commit = match event {
            KeyEvent::Char(key) if (b'a'..=b'y').contains(&key) && self.keys().len() < 4 => {
                self.composition.keys.push(key);
                self.advance_revision();
                self.refresh_wubi86();
                None
            }
            KeyEvent::Backspace if !self.keys().is_empty() => {
                self.composition.keys.pop();
                self.advance_revision();
                self.refresh_wubi86();
                None
            }
            KeyEvent::Escape if !self.keys().is_empty() => {
                self.composition.clear();
                self.wubi86.candidates.clear();
                self.advance_revision();
                None
            }
            KeyEvent::Enter => {
                self.wubi86.candidates.clear();
                self.enter()
            }
            // Raw Space/Select/Digit and the legacy `lx_host_select_wubi_checked` FFI entry
            // (which forwards here via `KeyEvent::Select`) never see a privacy decision for
            // the resolved candidate text, so they must always commit without learning.
            // `lx_host_select_wubi_checked_learnable` is the sole ABI path that can set
            // `allow_learning = true`.
            KeyEvent::Space => self.select_wubi86(0, false),
            KeyEvent::Select(index) => self.select_wubi86(index as usize, false),
            KeyEvent::Digit(digit @ b'1'..=b'9') => {
                self.select_wubi86(usize::from(digit - b'1'), false)
            }
            _ => None,
        };
        let mut frame = self.frame_with_candidate_limit(limit);
        frame.commit = commit;
        frame.usage = self.pending_usage.take();
        frame
    }

    /// Host-only entry for a select whose resolved candidate text has already been
    /// identity-bound and privacy-checked (`lx_host_select_wubi_checked_learnable`).
    /// `allow_learning == false` forces this single commit to skip the learner
    /// regardless of the engine's global learning switch; it never mutates
    /// `self.learning` and never reorders `self.wubi86.candidates`, so the index the
    /// caller validated still names the same candidate.
    pub fn select_wubi86_checked(
        &mut self,
        index: usize,
        limit: usize,
        allow_learning: bool,
    ) -> Frame {
        let commit = self.select_wubi86(index, allow_learning);
        let mut frame = self.frame_with_candidate_limit(limit);
        frame.commit = commit;
        frame.usage = self.pending_usage.take();
        frame
    }

    fn select_wubi86(&mut self, index: usize, allow_learning: bool) -> Option<String> {
        let hit = self.wubi86.candidates.get(index)?;
        let typed_code = std::str::from_utf8(self.keys()).ok()?.to_owned();
        let commit = Commit {
            text: self.resolve(&hit.candidate.text).to_owned(),
            learnable: self.learning
                && allow_learning
                && !self.draft_destination
                && typed_code.len() > 1
                && typed_code == hit.code,
            matched_code: hit.code.clone(),
            typed_code,
        };
        Some(self.finish_wubi86_commit(commit))
    }

    fn finish_wubi86_commit(&mut self, commit: Commit) -> String {
        debug_assert!(commit.matched_code.starts_with(&commit.typed_code));
        debug_assert!(!commit.learnable || commit.matched_code == commit.typed_code);
        // Do not create a phonetic segment or feed the phonetic learner.
        if commit.learnable
            && let Some(learner) = self.learner.as_mut()
            && learner
                .record_wubi86(&commit.matched_code, &commit.text)
                .is_ok()
        {
            self.dirty = true;
        }
        self.advance_revision();
        self.wubi86.candidates.clear();
        self.finish_commit_gated(
            Vec::new(),
            None,
            false,
            crate::SelectionIntent::Passive,
            false,
        );
        commit.text
    }
}
