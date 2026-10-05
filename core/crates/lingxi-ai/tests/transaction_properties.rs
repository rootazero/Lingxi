//! Edit Transaction 的属性测试。
//!
//! Begin 存入精确快照；Apply 将 current/target 与快照逐字段比较。验证：
//! all-match → Applied；generation mismatch → Stale；session/anchor/head mismatch →
//! Rejected；事务至多应用一次，cancel 与任何终态都不可复活。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::collections::{HashMap, HashSet};

use lingxi_ai::{
    AiError, Cursor, EditTransaction, Generation, PendingTransaction, SessionId, TargetSnapshot,
    TransactionId,
};
use proptest::prelude::*;

#[derive(Debug, Clone)]
enum Operation {
    Begin {
        id: u64,
        generation: u64,
        session: u64,
        anchor_line: u32,
        anchor_col: u32,
        head_line: u32,
        head_col: u32,
    },
    Apply {
        id: u64,
        current_generation: u64,
        target_session: u64,
        target_anchor_line: u32,
        target_anchor_col: u32,
        target_head_line: u32,
        target_head_col: u32,
        text: String,
    },
    Cancel {
        id: u64,
    },
}

fn short_text() -> impl Strategy<Value = String> {
    "[a-z]{0,3}"
}

fn session_id() -> impl Strategy<Value = u64> {
    1u64..=2
}

fn transaction_id() -> impl Strategy<Value = u64> {
    1u64..=8
}

fn generation() -> impl Strategy<Value = u64> {
    1u64..=32
}

fn small_u32() -> impl Strategy<Value = u32> {
    0u32..=4
}

fn operation() -> impl Strategy<Value = Operation> {
    prop_oneof![
        3 => (
            transaction_id(),
            generation(),
            session_id(),
            small_u32(),
            small_u32(),
            small_u32(),
            small_u32(),
        ).prop_map(
            |(id, generation, session, anchor_line, anchor_col, head_line, head_col)| {
                Operation::Begin {
                    id,
                    generation,
                    session,
                    anchor_line,
                    anchor_col,
                    head_line,
                    head_col,
                }
            },
        ),
        4 => (
            transaction_id(),
            generation(),
            session_id(),
            small_u32(),
            small_u32(),
            small_u32(),
            small_u32(),
            short_text(),
        ).prop_map(
            |(
                id,
                current_generation,
                target_session,
                target_anchor_line,
                target_anchor_col,
                target_head_line,
                target_head_col,
                text,
            )| {
                Operation::Apply {
                    id,
                    current_generation,
                    target_session,
                    target_anchor_line,
                    target_anchor_col,
                    target_head_line,
                    target_head_col,
                    text,
                }
            },
        ),
        2 => transaction_id().prop_map(|id| Operation::Cancel { id }),
    ]
}

fn operations() -> impl Strategy<Value = Vec<Operation>> {
    prop::collection::vec(operation(), 1..=48)
}

fn cursor_ordered(anchor: Cursor, head: Cursor) -> bool {
    anchor.line() < head.line()
        || (anchor.line() == head.line() && anchor.column() <= head.column())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct BeginSnapshot {
    generation: Generation,
    session: SessionId,
    anchor: Cursor,
    head: Cursor,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum OutcomeState {
    Pending,
    Applied,
    Cancelled,
    Stale,
    Rejected,
}

impl OutcomeState {
    fn from_tx(tx: &EditTransaction) -> Self {
        match tx {
            EditTransaction::Pending(_) => Self::Pending,
            EditTransaction::Applied(_) => Self::Applied,
            EditTransaction::Cancelled { .. } => Self::Cancelled,
            EditTransaction::Stale { .. } => Self::Stale,
            EditTransaction::Rejected { .. } => Self::Rejected,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum OutcomeError {
    Ok,
    Stale,
    Rejected,
}

#[derive(Debug, Clone)]
struct ApplyOutcome {
    id: u64,
    before: OutcomeState,
    after: OutcomeState,
    error: OutcomeError,
    gen_matched: bool,
    session_matched: bool,
    anchor_matched: bool,
    head_matched: bool,
    applied_text: Option<String>,
}

struct Driver {
    transactions: HashMap<u64, EditTransaction>,
    begin_snapshots: HashMap<u64, BeginSnapshot>,
    apply_outcomes: Vec<ApplyOutcome>,
    applied_transaction_count: HashMap<u64, usize>,
    cancelled_transaction_ids: HashSet<u64>,
    terminal_apply_state_mutations: usize,
}

impl Driver {
    fn new() -> Self {
        Self {
            transactions: HashMap::new(),
            begin_snapshots: HashMap::new(),
            apply_outcomes: Vec::new(),
            applied_transaction_count: HashMap::new(),
            cancelled_transaction_ids: HashSet::new(),
            terminal_apply_state_mutations: 0,
        }
    }

    fn run(&mut self, ops: Vec<Operation>) {
        for op in ops {
            match op {
                Operation::Begin { .. } => self.begin(op),
                Operation::Apply { .. } => self.apply(op),
                Operation::Cancel { id } => self.cancel(id),
            }
        }
    }

    fn begin(&mut self, op: Operation) {
        let Operation::Begin {
            id,
            generation,
            session,
            anchor_line,
            anchor_col,
            head_line,
            head_col,
        } = op
        else {
            return;
        };
        if self.begin_snapshots.contains_key(&id) {
            return;
        }
        let anchor = Cursor::new(anchor_line, anchor_col);
        let head = Cursor::new(head_line, head_col);
        if !cursor_ordered(anchor, head) {
            return;
        }
        let snapshot = BeginSnapshot {
            generation: Generation::new(generation),
            session: SessionId::new(session),
            anchor,
            head,
        };
        let pending = PendingTransaction::begin(
            TransactionId::new(id),
            snapshot.generation,
            snapshot.session,
            anchor,
            head,
        );
        self.begin_snapshots.insert(id, snapshot);
        self.transactions
            .insert(id, EditTransaction::Pending(pending));
    }

    fn apply(&mut self, op: Operation) {
        let Operation::Apply {
            id,
            current_generation,
            target_session,
            target_anchor_line,
            target_anchor_col,
            target_head_line,
            target_head_col,
            text,
        } = op
        else {
            return;
        };
        let Some(snapshot) = self.begin_snapshots.get(&id).copied() else {
            return;
        };
        let Some(tx) = self.transactions.get_mut(&id) else {
            return;
        };
        let target = TargetSnapshot::new(
            SessionId::new(target_session),
            Cursor::new(target_anchor_line, target_anchor_col),
            Cursor::new(target_head_line, target_head_col),
        );
        let before = tx.clone();
        let result = tx.apply(text.as_str(), Generation::new(current_generation), &target);
        let after = tx.clone();
        self.record_apply(
            id,
            snapshot,
            current_generation,
            &target,
            &text,
            &before,
            &after,
            result,
        );
    }

    #[allow(clippy::too_many_arguments)]
    fn record_apply(
        &mut self,
        id: u64,
        snapshot: BeginSnapshot,
        current_generation: u64,
        target: &TargetSnapshot,
        text: &str,
        before: &EditTransaction,
        after: &EditTransaction,
        result: Result<lingxi_ai::AppliedEdit, AiError>,
    ) {
        let error = match result {
            Ok(_) => OutcomeError::Ok,
            Err(AiError::EditTransactionStale { .. }) => OutcomeError::Stale,
            Err(AiError::EditTransactionRejected { .. }) => OutcomeError::Rejected,
            Err(_) => OutcomeError::Stale,
        };
        let after_state = OutcomeState::from_tx(after);
        self.apply_outcomes.push(ApplyOutcome {
            id,
            before: OutcomeState::from_tx(before),
            after: after_state,
            error,
            gen_matched: current_generation == snapshot.generation.get(),
            session_matched: target.session() == snapshot.session,
            anchor_matched: target.anchor() == snapshot.anchor,
            head_matched: target.head() == snapshot.head,
            applied_text: (after_state == OutcomeState::Applied && before.is_pending())
                .then(|| text.to_owned()),
        });
        if !before.is_pending() && before != after {
            self.terminal_apply_state_mutations += 1;
        }
        if before.is_pending() && after.is_applied() {
            *self.applied_transaction_count.entry(id).or_insert(0) += 1;
        }
    }

    fn cancel(&mut self, id: u64) {
        if let Some(tx) = self.transactions.get_mut(&id)
            && tx.cancel()
        {
            self.cancelled_transaction_ids.insert(id);
        }
    }
}

proptest! {
    #![proptest_config(ProptestConfig {
        cases: 32,
        .. ProptestConfig::default()
    })]

    /// 每个 EditTransaction 至多成功 Applied 一次（Pending → Applied 转换计数）。
    #[test]
    fn edit_transaction_applied_at_most_once(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for (id, count) in &driver.applied_transaction_count {
            prop_assert!(*count <= 1, "transaction {id} transitioned to Applied {count} times");
        }
    }

    /// 被 cancel 的事务不能再达到 Applied。
    #[test]
    fn edit_transaction_cancel_blocks_applied(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for id in &driver.cancelled_transaction_ids {
            let count = driver.applied_transaction_count.get(id).copied().unwrap_or(0);
            prop_assert!(count == 0, "cancelled transaction {id} reached Applied ({count} times)");
        }
    }

    /// 终态上的 apply 不能修改事务状态。
    #[test]
    fn edit_transaction_terminal_apply_does_not_mutate(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        prop_assert_eq!(
            driver.terminal_apply_state_mutations,
            0,
            "terminal apply mutated EditTransaction state",
        );
    }

    /// 到达 Applied 的 apply 必须所有字段与 Begin 快照完全一致。
    #[test]
    fn edit_transaction_no_mismatch_reaches_applied(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for outcome in &driver.apply_outcomes {
            if outcome.after == OutcomeState::Applied {
                prop_assert!(outcome.gen_matched, "transaction {} applied with generation mismatch", outcome.id);
                prop_assert!(outcome.session_matched, "transaction {} applied with session mismatch", outcome.id);
                prop_assert!(outcome.anchor_matched, "transaction {} applied with anchor mismatch", outcome.id);
                prop_assert!(outcome.head_matched, "transaction {} applied with head mismatch", outcome.id);
                prop_assert_eq!(outcome.error, OutcomeError::Ok);
                prop_assert_eq!(outcome.before, OutcomeState::Pending);
            }
        }
    }

    /// Pending 上的 apply outcome 必须与字段对比预测一致。
    #[test]
    fn edit_transaction_first_apply_outcome_matches_fields(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for outcome in &driver.apply_outcomes {
            if outcome.before != OutcomeState::Pending {
                continue;
            }
            let target_matched = outcome.session_matched
                && outcome.anchor_matched
                && outcome.head_matched;
            if outcome.gen_matched && target_matched {
                prop_assert_eq!(outcome.after, OutcomeState::Applied);
                prop_assert_eq!(outcome.error, OutcomeError::Ok);
            } else if !outcome.gen_matched {
                prop_assert_eq!(outcome.after, OutcomeState::Stale);
                prop_assert_eq!(outcome.error, OutcomeError::Stale);
            } else {
                prop_assert_eq!(outcome.after, OutcomeState::Rejected);
                prop_assert_eq!(outcome.error, OutcomeError::Rejected);
            }
        }
    }

    /// 首次成功 Applied 后的 apply 返回 Stale，且不产生新 AppliedEdit。
    #[test]
    fn edit_transaction_subsequent_apply_does_not_create_new_applied(final_ops in operations()) {
        let mut driver = Driver::new();
        driver.run(final_ops);
        for id in driver.applied_transaction_count.keys() {
            let first = driver.apply_outcomes.iter().position(|outcome| {
                outcome.id == *id && outcome.after == OutcomeState::Applied
            });
            let Some(first) = first else {
                continue;
            };
            for outcome in &driver.apply_outcomes[first + 1..] {
                if outcome.id != *id {
                    continue;
                }
                prop_assert_eq!(outcome.error, OutcomeError::Stale);
                prop_assert_eq!(outcome.after, OutcomeState::Applied);
                prop_assert!(outcome.applied_text.is_none());
            }
        }
    }
}
