//! Edit Transaction tests：generation、session、cursor/range 任一不匹配均原子拒绝；
//! 每事务最多一次最终应用。

#![allow(clippy::unwrap_used, clippy::expect_used)]

use lingxi_ai::{
    AiError, Cursor, EditTransaction, Generation, PendingTransaction, SessionId, TargetSnapshot,
    TransactionId,
};

fn cursor(line: u32, column: u32) -> Cursor {
    Cursor::new(line, column)
}

fn pending(
    id: u64,
    generation: u64,
    session: u64,
    anchor: Cursor,
    head: Cursor,
) -> EditTransaction {
    let pending = PendingTransaction::begin(
        TransactionId::new(id),
        Generation::new(generation),
        SessionId::new(session),
        anchor,
        head,
    );
    pending.into_pending()
}

#[test]
fn fresh_apply_transitions_to_applied_and_returns_the_recorded_text() {
    let anchor = cursor(3, 10);
    let head = cursor(3, 14);
    let mut tx = pending(1, 7, 42, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(42), anchor, head);

    let applied = tx.apply("新文本", Generation::new(7), &target).unwrap();
    assert_eq!(applied.text(), "新文本");
    assert_eq!(applied.generation(), Generation::new(7));
    assert!(tx.is_applied());
    assert!(!tx.is_pending());
}

#[test]
fn generation_mismatch_is_atomically_rejected_with_stale_error() {
    let anchor = cursor(1, 0);
    let head = cursor(1, 4);
    let mut tx = pending(2, 5, 1, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    let err = tx
        .apply("x", Generation::new(6), &target)
        .expect_err("current generation differs from recorded generation");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert!(matches!(tx, EditTransaction::Rejected { .. }));
    assert!(!tx.is_pending());
}

#[test]
fn session_mismatch_is_atomically_rejected() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 3);
    let mut tx = pending(3, 2, 100, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(101), anchor, head);

    let err = tx
        .apply("y", Generation::new(2), &target)
        .expect_err("target session differs from recorded session");
    assert_eq!(err.code(), "edit_transaction_rejected");
    assert!(matches!(tx, EditTransaction::Rejected { .. }));
}

#[test]
fn anchor_cursor_mismatch_is_atomically_rejected() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 3);
    let mut tx = pending(4, 2, 1, anchor, head);
    let target = TargetSnapshot::new(
        SessionId::new(1),
        cursor(0, 1), // drifted anchor
        head,
    );

    let err = tx
        .apply("z", Generation::new(2), &target)
        .expect_err("anchor drift means the recorded range no longer applies");
    assert_eq!(err.code(), "edit_transaction_rejected");
    assert!(matches!(tx, EditTransaction::Rejected { .. }));
}

#[test]
fn head_cursor_mismatch_is_atomically_rejected() {
    let anchor = cursor(2, 0);
    let head = cursor(2, 4);
    let mut tx = pending(5, 2, 1, anchor, head);
    let target = TargetSnapshot::new(
        SessionId::new(1),
        anchor,
        cursor(2, 5), // user extended the selection
    );

    let err = tx
        .apply("w", Generation::new(2), &target)
        .expect_err("head drift means the recorded range no longer applies");
    assert_eq!(err.code(), "edit_transaction_rejected");
}

#[test]
fn each_transaction_can_apply_at_most_once() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 2);
    let mut tx = pending(6, 1, 1, anchor, head);
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    tx.apply("首次", Generation::new(1), &target).unwrap();
    let err = tx
        .apply("二次", Generation::new(1), &target)
        .expect_err("already-applied transaction must not accept a second result");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert!(matches!(tx, EditTransaction::Applied(_)));
}

#[test]
fn cancelling_a_pending_transaction_blocks_future_application() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 4);
    let mut tx = pending(7, 1, 1, anchor, head);
    assert!(tx.cancel());
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);

    let err = tx
        .apply("text", Generation::new(1), &target)
        .expect_err("cancelled transaction cannot apply");
    assert_eq!(err.code(), "edit_transaction_stale");
    assert!(matches!(tx, EditTransaction::Cancelled { .. }));
}

#[test]
fn cancelled_or_rejected_transitions_are_terminal() {
    let anchor = cursor(0, 0);
    let head = cursor(0, 1);

    let mut cancelled = pending(8, 1, 1, anchor, head);
    cancelled.cancel();
    assert!(!cancelled.cancel());

    let mut rejected = pending(9, 1, 1, anchor, head);
    let wrong_session = TargetSnapshot::new(SessionId::new(2), anchor, head);
    rejected
        .apply("x", Generation::new(1), &wrong_session)
        .expect_err("should be rejected");
    // Second apply on a rejected transaction is also stale.
    let target = TargetSnapshot::new(SessionId::new(1), anchor, head);
    let err = rejected
        .apply("y", Generation::new(1), &target)
        .expect_err("rejected must not become applied");
    assert_eq!(err.code(), "edit_transaction_stale");
}

#[test]
fn ai_error_codes_are_distinct_for_stale_and_rejected() {
    // The state machine maps two structurally different failures to two
    // stable error codes so the host can react accordingly.
    assert_ne!(
        AiError::EditTransactionStale { transaction_id: 1 }.code(),
        AiError::EditTransactionRejected {
            transaction_id: 1,
            reason: "session_mismatch",
        }
        .code()
    );
}
