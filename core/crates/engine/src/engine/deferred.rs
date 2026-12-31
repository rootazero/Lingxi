//! Direct selection already consumes the composition and any L2 token. Keep the proven
//! learning facts separate until the host acknowledges this particular output.
use super::Engine;
use crate::{ActiveSelection, Commit, ConfirmedExpression, LastWord};

#[derive(Default)]
pub(super) enum DeferredSelection {
    #[default]
    Idle,
    Prepared(Box<Output>),
    Pending {
        token: u64,
        generation: u64,
        output: Box<Output>,
    },
}

#[expect(
    clippy::large_enum_variant,
    reason = "Only deferred outputs are boxed. A synchronous phonetic commit should not need a heap allocation for its envelope."
)]
pub(super) enum Output {
    Phonetic {
        last: Option<LastWord>,
        confirmed: Option<ConfirmedExpression>,
        commit: Option<Commit>,
        record_expression: bool,
        active_selection: Option<ActiveSelection>,
    },
    Wubi(Option<(String, String)>),
    Raw(Option<LastWord>),
}

impl Engine {
    /// Capture only the next output. The previous receipt survives failed validation.
    pub fn begin_deferred_selection(&mut self) {
        self.capturing_selection = true;
    }

    /// End capture even on error. A successful partial selection has no output to acknowledge.
    pub fn end_deferred_selection(&mut self, generation: Option<u64>) -> u64 {
        self.capturing_selection = false;
        if generation.is_none()
            && matches!(self.deferred_selection, DeferredSelection::Pending { .. })
        {
            return 0;
        }
        let prepared = std::mem::take(&mut self.deferred_selection);
        let (DeferredSelection::Prepared(output), Some(generation)) = (prepared, generation) else {
            return 0;
        };
        if !self.learning {
            return 0;
        }
        let Some(token) = crate::l2_token::issue_id() else {
            return 0;
        };
        self.deferred_selection = DeferredSelection::Pending {
            token,
            generation,
            output,
        };
        token
    }

    /// Revoke a published receipt without interrupting an in-progress key transaction.
    pub fn cancel_pending_selection(&mut self) {
        if matches!(self.deferred_selection, DeferredSelection::Pending { .. }) {
            self.deferred_selection = DeferredSelection::Idle;
        }
    }

    /// Consume the matching receipt once. Return whether expression observation is now valid.
    pub fn finish_deferred_selection(
        &mut self,
        token: u64,
        generation: u64,
        accepted: bool,
    ) -> Result<bool, crate::CommitError> {
        let DeferredSelection::Pending {
            token: expected, ..
        } = &self.deferred_selection
        else {
            return Err(crate::CommitError::Stale);
        };
        if *expected != token {
            return Err(crate::CommitError::Stale);
        }
        let DeferredSelection::Pending {
            generation: expected,
            output,
            ..
        } = std::mem::take(&mut self.deferred_selection)
        else {
            return Err(crate::CommitError::Stale);
        };
        if generation != expected {
            return Err(crate::CommitError::Stale);
        }
        if !accepted {
            return Ok(false);
        }
        let confirmed = self.apply_output(*output);
        self.settle();
        Ok(confirmed.is_some())
    }

    pub(super) fn complete_output(&mut self, output: Output) -> Option<ConfirmedExpression> {
        self.composition.clear();
        if self.capturing_selection {
            self.deferred_selection = DeferredSelection::Prepared(Box::new(output));
            self.relattice();
            return None;
        }
        let confirmed = self.apply_output(output);
        self.settle();
        confirmed
    }

    fn apply_output(&mut self, output: Output) -> Option<ConfirmedExpression> {
        match output {
            Output::Raw(last) => self.last_commit = last,
            Output::Wubi(selection) => {
                if let Some((code, text)) = selection
                    && let Some(learner) = self.learner.as_mut()
                    && learner.record_wubi86(&code, &text).is_ok()
                {
                    self.dirty = true;
                }
                self.clear_expression_memory();
                self.last_commit = None;
            }
            Output::Phonetic {
                last,
                confirmed,
                commit,
                record_expression,
                active_selection,
            } => {
                if confirmed.is_none() {
                    self.clear_expression_memory();
                }
                self.expression_memory.pending = confirmed.clone();
                self.last_commit = last;
                if let (Some(commit), Some(learner)) = (commit, self.learner.as_mut()) {
                    if record_expression {
                        learner.on_expression_commit(&commit, &|row| {
                            super::selection::has_static_source(&self.base, &self.config, row)
                        });
                    } else {
                        learner.on_ordinary_commit(&commit);
                    }
                    learner.on_active_selections(active_selection.as_slice());
                    self.dirty = true;
                }
                return confirmed;
            }
        }
        None
    }
}
