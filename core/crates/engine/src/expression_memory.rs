//! Bounded receipt-confirmed canonical spans. No clock, persistence or host text inference.
use crate::constants::{
    EXPRESSION_MAX_BYTES, EXPRESSION_MAX_CHARS, EXPRESSION_MEMORY_COMMITS, EXPRESSION_MEMORY_SPANS,
    EXPRESSION_MEMORY_TTL_MS, EXPRESSION_MIN_CHARS,
};
use crate::learner::{ConfirmedExpression, PersonalExpression};

#[derive(Default)]
pub(crate) struct ExpressionMemory {
    pub(crate) pending: Option<ConfirmedExpression>,
    commits: Vec<Output>,
    spans: Vec<PersonalExpression>,
    field_scope: u64,
    receipt_floor: u64,
    now_ms: u64,
}
struct Output {
    fact: ConfirmedExpression,
    now_ms: u64,
}
impl ExpressionMemory {
    pub(crate) fn clear(&mut self) -> bool {
        let changed = !self.commits.is_empty() || self.pending.is_some();
        self.pending = None;
        self.commits.clear();
        self.spans.clear();
        self.field_scope = 0;
        // Keep the monotonic receipt floor: clearing must not make a replay new again.
        changed
    }

    pub(crate) fn advance(&mut self, now_ms: u64) -> bool {
        if now_ms < self.now_ms {
            self.now_ms = now_ms;
            return self.clear();
        }
        self.now_ms = now_ms;
        if self
            .commits
            .iter()
            .any(|o| now_ms.saturating_sub(o.now_ms) >= EXPRESSION_MEMORY_TTL_MS)
        {
            return self.clear();
        }
        false
    }

    pub(crate) fn observe(&mut self, receipt_id: u64, field_scope: u64, now_ms: u64) -> bool {
        let Some(fact) = self.pending.take() else {
            return false;
        };
        self.advance(now_ms);
        if receipt_id == 0 || receipt_id <= self.receipt_floor || field_scope == 0 {
            return self.clear();
        }
        self.receipt_floor = receipt_id;
        if self.field_scope != field_scope {
            self.clear();
        }
        self.field_scope = field_scope;
        self.commits.push(Output { fact, now_ms });
        if self.commits.len() > EXPRESSION_MEMORY_COMMITS {
            self.commits.remove(0);
        }
        self.rebuild();
        true
    }

    pub(crate) fn matching(&self, syllables: &[u16]) -> Vec<PersonalExpression> {
        self.spans
            .iter()
            .filter(|s| s.syllables == syllables)
            .cloned()
            .collect()
    }

    fn rebuild(&mut self) {
        self.spans.clear();
        for start in 0..self.commits.len() {
            let mut text = String::new();
            let mut syllables = Vec::new();
            for output in self.commits.iter().skip(start) {
                text.push_str(&output.fact.text);
                syllables.extend_from_slice(&output.fact.syllables);
                if syllables.len() > EXPRESSION_MAX_CHARS || text.len() > EXPRESSION_MAX_BYTES {
                    break;
                }
                if syllables.len() < EXPRESSION_MIN_CHARS {
                    continue;
                }
                if self
                    .spans
                    .iter()
                    .any(|s| s.text == text && s.syllables == syllables)
                {
                    continue;
                }
                if self.spans.len() == EXPRESSION_MEMORY_SPANS {
                    return;
                }
                self.spans.push(PersonalExpression {
                    text: text.clone(),
                    syllables: syllables.clone(),
                    uses: 0,
                    last_tick: 0,
                });
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::ExpressionMemory;
    use crate::constants::{
        EXPRESSION_MAX_BYTES, EXPRESSION_MAX_CHARS, EXPRESSION_MEMORY_COMMITS,
        EXPRESSION_MEMORY_SPANS,
    };
    use crate::learner::{ConfirmedExpression, SegmentSource};

    #[test]
    fn bounded_window_drops_old_commits_and_never_truncates_a_span() {
        let mut memory = ExpressionMemory::default();
        for id in 1..=20 {
            memory.pending = Some(ConfirmedExpression {
                text: format!("{}{}", if id == 1 { '我' } else { '爱' }, "好".repeat(7)),
                syllables: vec![id as u16; 8],
                sources: vec![SegmentSource::Sentence],
            });
            memory.observe(id, 9, id);
            assert!(memory.commits.len() <= EXPRESSION_MEMORY_COMMITS);
            assert!(memory.spans.len() <= EXPRESSION_MEMORY_SPANS);
            assert!(
                memory
                    .spans
                    .iter()
                    .all(|span| span.syllables.len() <= EXPRESSION_MAX_CHARS
                        && span.text.len() <= EXPRESSION_MAX_BYTES)
            );
        }
        assert_eq!(memory.commits.len(), 4);
        assert!(
            memory
                .spans
                .iter()
                .all(|span| !span.text.contains('我') && span.syllables.iter().all(|id| *id >= 17))
        );
        assert!(memory.matching(&[1; 8]).is_empty());
    }
}
